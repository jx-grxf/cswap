import Foundation

/// API list price of one model, in USD per token.
public struct ModelPrice: Codable, Hashable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    /// What a whole request costs once its prompt is longer than `threshold`.
    var longPrompt: LongPromptPrice?

    /// Limits the price list uses for Claude models.
    static let longPromptThresholds = [100_000, 200_000]

    /// Cost of rows of this model, with the higher price for long prompts.
    public func cost(of rows: [UsageRow]) -> Double {
        let all = rows.reduce(TokenCounts()) { $0 + $1.tokens }
        guard let longPrompt else { return cost(of: all) }
        let long = rows.reduce(TokenCounts()) { $0 + ($1.longPrompts[longPrompt.threshold] ?? TokenCounts()) }
        return cost(of: all) - cost(of: long) + longPrompt.price.cost(of: long)
    }

    /// Cost at the price of short prompts.
    public func cost(of tokens: TokenCounts) -> Double {
        Double(tokens.input) * input
            + Double(tokens.output) * output
            + Double(tokens.cacheRead) * cacheRead
            + Double(tokens.cacheWrite5m) * cacheWrite5m
            + Double(tokens.cacheWrite1h) * cacheWrite1h
    }
}

public struct LongPromptPrice: Codable, Hashable, Sendable {
    public var threshold: Int
    var input: Double
    var output: Double
    var cacheRead: Double
    var cacheWrite5m: Double
    var cacheWrite1h: Double

    var price: ModelPrice {
        ModelPrice(input: input, output: output, cacheRead: cacheRead, cacheWrite5m: cacheWrite5m, cacheWrite1h: cacheWrite1h)
    }
}

/// Claude prices from LiteLLM's public price list, cached for a day in
/// `<root>/.stats/prices.json`. Costs are what the tokens would cost on the
/// API; a subscription doesn't bill them. Surcharges for fast mode and US-only
/// inference are left out, so the figure is an estimate.
public struct PriceBook: Codable, Sendable {
    /// Raised when a list saved earlier lacks something this version reads.
    static let currentFormat = 2
    public static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    static let maxAge: TimeInterval = 24 * 3600

    public var fetchedAt: Date
    public var prices: [String: ModelPrice]
    var format: Int? = currentFormat

    init(fetchedAt: Date, prices: [String: ModelPrice]) {
        self.fetchedAt = fetchedAt
        self.prices = prices
    }

    public static let empty = PriceBook(fetchedAt: .distantPast, prices: [:])

    public var isEmpty: Bool { prices.isEmpty }

    public func price(for model: String) -> ModelPrice? {
        var name = model
        if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
        if let price = prices[name] { return price }
        if let range = name.range(of: #"-\d{8}$"#, options: .regularExpression) {
            return prices[String(name[..<range.lowerBound])]
        }
        return nil
    }

    /// Keeps only Claude models, keyed by their plain id. Entries from
    /// Anthropic's own API win over Bedrock/Vertex copies, which can carry
    /// regional markups.
    static func parse(_ data: Data, fetchedAt: Date = Date()) -> PriceBook? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var best: [String: (rank: Int, price: ModelPrice)] = [:]
        for (key, value) in root {
            guard let entry = value as? [String: Any],
                  let claude = key.range(of: "claude-")
            else { continue }
            var id = String(key[claude.lowerBound...])
            if let at = id.firstIndex(of: "@") { id = String(id[..<at]) }
            if let version = id.range(of: #"-v\d+(:\d+)?$"#, options: .regularExpression) {
                id = String(id[..<version.lowerBound])
            }
            let prefix = String(key[..<claude.lowerBound])
            let rank: Int
            switch prefix {
            case "": rank = 0
            case "anthropic/": rank = 1
            case "anthropic.": rank = 2
            case "global.anthropic.": rank = 3
            default: rank = 4
            }
            guard let input = entry["input_cost_per_token"] as? Double,
                  let output = entry["output_cost_per_token"] as? Double
            else { continue }
            let write5m = entry["cache_creation_input_token_cost"] as? Double ?? input * 1.25
            var price = ModelPrice(
                input: input,
                output: output,
                cacheRead: entry["cache_read_input_token_cost"] as? Double ?? input * 0.1,
                cacheWrite5m: write5m,
                cacheWrite1h: entry["cache_creation_input_token_cost_above_1hr"] as? Double ?? input * 2
            )
            price.longPrompt = longPrompt(in: entry, base: price)
            if let current = best[id], current.rank <= rank { continue }
            best[id] = (rank, price)
        }
        guard !best.isEmpty else { return nil }
        return PriceBook(fetchedAt: fetchedAt, prices: best.mapValues(\.price))
    }

    private static func longPrompt(in entry: [String: Any], base: ModelPrice) -> LongPromptPrice? {
        for threshold in ModelPrice.longPromptThresholds {
            func price(_ name: String) -> Double? { entry["\(name)_above_\(threshold / 1000)k_tokens"] as? Double }
            guard let input = price("input_cost_per_token") else { continue }
            let factor = base.input > 0 ? input / base.input : 1
            return LongPromptPrice(
                threshold: threshold, input: input,
                output: price("output_cost_per_token") ?? base.output,
                cacheRead: price("cache_read_input_token_cost") ?? base.cacheRead * factor,
                cacheWrite5m: price("cache_creation_input_token_cost") ?? base.cacheWrite5m * factor,
                cacheWrite1h: price("cache_creation_input_token_cost_above_1hr") ?? base.cacheWrite1h * factor
            )
        }
        return nil
    }
}

public struct PriceStore: Sendable {
    let url: URL

    public init(stats: StatsStore = StatsStore()) {
        url = stats.directory.appendingPathComponent("prices.json")
    }

    public func cached() -> PriceBook {
        guard let data = try? Data(contentsOf: url) else { return .empty }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(PriceBook.self, from: data)) ?? .empty
    }

    /// Cached prices, fetched again when older than a day. A failed fetch
    /// keeps the old list; without any list, costs are left out.
    public func load(timeout: TimeInterval = 6) async -> PriceBook {
        let cached = cached()
        guard cached.format != PriceBook.currentFormat || Date().timeIntervalSince(cached.fetchedAt) > PriceBook.maxAge else { return cached }
        var request = URLRequest(url: PriceBook.sourceURL, timeoutInterval: timeout)
        request.setValue("cswap", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let fresh = PriceBook.parse(data)
        else { return cached }
        save(fresh)
        return fresh
    }

    private func save(_ book: PriceBook) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(book) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
    }
}
