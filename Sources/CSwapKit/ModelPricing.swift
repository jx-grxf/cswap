import Foundation

/// API list price of one model, in USD per token.
public struct ModelPrice: Codable, Hashable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double

    public func cost(of tokens: TokenCounts) -> Double {
        Double(tokens.input) * input
            + Double(tokens.output) * output
            + Double(tokens.cacheRead) * cacheRead
            + Double(tokens.cacheWrite5m) * cacheWrite5m
            + Double(tokens.cacheWrite1h) * cacheWrite1h
    }
}

/// Claude prices from LiteLLM's public price list, cached for a day in
/// `<root>/.stats/prices.json`. Costs are what the tokens would cost on the
/// API; a subscription doesn't bill them. Long-context surcharges are left
/// out, so the figure is an estimate.
public struct PriceBook: Codable, Sendable {
    public static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    static let maxAge: TimeInterval = 24 * 3600

    public var fetchedAt: Date
    public var prices: [String: ModelPrice]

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
            let price = ModelPrice(
                input: input,
                output: output,
                cacheRead: entry["cache_read_input_token_cost"] as? Double ?? input * 0.1,
                cacheWrite5m: write5m,
                cacheWrite1h: entry["cache_creation_input_token_cost_above_1hr"] as? Double ?? input * 2
            )
            if let current = best[id], current.rank <= rank { continue }
            best[id] = (rank, price)
        }
        guard !best.isEmpty else { return nil }
        return PriceBook(fetchedAt: fetchedAt, prices: best.mapValues(\.price))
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
        guard Date().timeIntervalSince(cached.fetchedAt) > PriceBook.maxAge else { return cached }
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
