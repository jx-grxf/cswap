import Foundation

public enum StatsSelection: Hashable, Sendable {
    case all
    case bucket(StatsBucket)

    public var title: String {
        switch self {
        case .all: return "All accounts"
        case let .bucket(bucket): return bucket.title
        }
    }
}

/// Figures for one selection and range, ready to display.
public struct StatsReport: Sendable {
    public struct ModelLine: Identifiable, Sendable {
        public var model: String
        public var tokens: TokenCounts
        public var messages: Int
        public var cost: Double?
        public var share: Double
        public var id: String { model }
        public var displayName: String { ModelName.display(model) }
    }

    public struct AccountLine: Identifiable, Sendable {
        public var bucket: StatsBucket
        public var tokens: TokenCounts
        public var messages: Int
        public var sessions: Int
        public var activeDays: Int
        public var cost: Double?
        public var share: Double
        public var sources: [(source: String, tokens: Int)]
        public var id: StatsBucket { bucket }
    }

    public struct DayPoint: Identifiable, Sendable {
        public var day: String
        public var date: Date
        public var tokens: Int
        public var messages: Int
        public var tokensByBucket: [StatsBucket: Int]
        public var id: String { day }
    }

    public let selection: StatsSelection
    public let range: StatsRange
    public let tokens: TokenCounts
    public let messages: Int
    public let sessions: Int
    public let activeDays: Int
    /// Days the range covers; for all time, since the first day with usage.
    public let rangeDays: Int
    public let longestStreak: Int
    public let currentStreak: Int
    public let mostActiveDay: Date?
    public let longestSession: TimeInterval?
    public let favoriteModel: String?
    public let models: [ModelLine]
    /// Every bucket, independent of the selection, for the range.
    public let accounts: [AccountLine]
    public let daily: [DayPoint]
    /// Tokens per day over the last year, for the heatmap; ignores the range.
    public let heatmap: [String: Int]
    /// Nil when no prices are known at all.
    public let cost: Double?
    /// Models with usage but no known price; their tokens are not in `cost`.
    public let unpricedModels: [String]
    /// Tokens per app (CLI, T3 Code, Claude Desktop, …) for the selection.
    public let sources: [(source: String, tokens: Int)]
    /// Unassigned tokens per app, largest first.
    public let unassignedSources: [(source: String, tokens: Int)]

    public init(snapshot: StatsSnapshot, selection: StatsSelection, range: StatsRange, prices: PriceBook, now: Date = Date()) {
        let calendar = Calendar.current
        let formatter = StatsStore.dayFormatter()
        let today = calendar.startOfDay(for: now)

        func matches(_ bucket: StatsBucket) -> Bool {
            if case let .bucket(selected) = selection { return bucket == selected }
            return true
        }

        let allSelected = snapshot.rows.filter { matches($0.bucket) }
        func firstDay(of rows: [UsageRow]) -> Date? {
            rows.map(\.day).min().flatMap(formatter.date(from:)).map(calendar.startOfDay)
        }
        // The filter starts at the first day of any account, so the account
        // list doesn't shrink when one account is selected; days, streaks and
        // the chart start at the selection's own first day.
        let filterStart: Date
        let start: Date
        if let days = range.days {
            filterStart = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
            start = filterStart
        } else {
            filterStart = firstDay(of: snapshot.rows) ?? today
            start = firstDay(of: allSelected) ?? today
        }
        let startKey = formatter.string(from: filterStart)
        let inRange = { (row: UsageRow) in row.day >= startKey }

        let rows = allSelected.filter(inRange)
        self.selection = selection
        self.range = range
        self.tokens = rows.reduce(TokenCounts()) { $0 + $1.tokens }
        self.messages = rows.reduce(0) { $0 + $1.messages }

        let dayTokens = Dictionary(grouping: rows, by: \.day).mapValues { $0.reduce(0) { $0 + $1.tokens.total } }
        self.activeDays = dayTokens.filter { $0.value > 0 }.count
        self.rangeDays = max(1, (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1)
        self.mostActiveDay = dayTokens.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
            .flatMap { formatter.date(from: $0.key) }

        var dayKeys: [String] = []
        var cursor = start
        while cursor <= today {
            dayKeys.append(formatter.string(from: cursor))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        // Streaks span the whole history, like /stats; limiting the longest
        // one to the range would show it shorter than the current one.
        let allActive = Set(allSelected.map(\.day))
        var longest = 0
        var run = 0
        var previousDay: Date?
        for date in allActive.compactMap(formatter.date(from:)).sorted() {
            if let previousDay, calendar.dateComponents([.day], from: previousDay, to: date).day == 1 {
                run += 1
            } else {
                run = 1
            }
            longest = max(longest, run)
            previousDay = date
        }
        self.longestStreak = longest
        var current = 0
        var day = allActive.contains(formatter.string(from: today)) ? today : calendar.date(byAdding: .day, value: -1, to: today) ?? today
        while allActive.contains(formatter.string(from: day)) {
            current += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        self.currentStreak = current

        let spans = snapshot.sessions.filter { matches($0.bucket) && $0.last >= filterStart }
        let merged: [String: (first: Date, last: Date)] = spans.reduce(into: [:]) { result, span in
            let existing = result[span.id]
            result[span.id] = (min(existing?.first ?? span.first, span.first), max(existing?.last ?? span.last, span.last))
        }
        self.sessions = merged.count
        self.longestSession = merged.values.map { $0.last.timeIntervalSince($0.first) }.max()

        var unpriced = Set<String>()
        var anyPrice = false
        let byModel = Dictionary(grouping: rows, by: \.model)
        let total = Double(max(tokens.total, 1))
        self.models = byModel.map { model, rows in
            let tokens = rows.reduce(TokenCounts()) { $0 + $1.tokens }
            let price = prices.price(for: model)
            if price == nil { unpriced.insert(model) } else { anyPrice = true }
            return ModelLine(
                model: model,
                tokens: tokens,
                messages: rows.reduce(0) { $0 + $1.messages },
                cost: price?.cost(of: tokens),
                share: Double(tokens.total) / total
            )
        }
        .sorted { $0.tokens.total > $1.tokens.total }
        self.favoriteModel = models.max { $0.messages < $1.messages }?.model
        self.cost = anyPrice ? models.compactMap(\.cost).reduce(0, +) : nil
        self.unpricedModels = unpriced.sorted()

        let everyRow = snapshot.rows.filter(inRange)
        let everyTotal = Double(max(everyRow.reduce(0) { $0 + $1.tokens.total }, 1))
        let everySpans = snapshot.sessions.filter { $0.last >= filterStart }
        self.accounts = snapshot.buckets.map { bucket in
            let rows = everyRow.filter { $0.bucket == bucket }
            let tokens = rows.reduce(TokenCounts()) { $0 + $1.tokens }
            let costs = Dictionary(grouping: rows, by: \.model).compactMap { model, rows in
                prices.price(for: model)?.cost(of: rows.reduce(TokenCounts()) { $0 + $1.tokens })
            }
            return AccountLine(
                bucket: bucket,
                tokens: tokens,
                messages: rows.reduce(0) { $0 + $1.messages },
                sessions: Set(everySpans.filter { $0.bucket == bucket }.map(\.id)).count,
                activeDays: Set(rows.map(\.day)).count,
                cost: prices.isEmpty ? nil : costs.reduce(0, +),
                share: Double(tokens.total) / everyTotal,
                sources: Self.bySource(rows)
            )
        }

        self.sources = Self.bySource(rows)
        self.unassignedSources = Self.bySource(everyRow.filter { $0.bucket == .unassigned })

        let byDay = Dictionary(grouping: rows, by: \.day)
        self.daily = dayKeys.compactMap { key in
            guard let date = formatter.date(from: key) else { return nil }
            let rows = byDay[key] ?? []
            return DayPoint(
                day: key,
                date: date,
                tokens: rows.reduce(0) { $0 + $1.tokens.total },
                messages: rows.reduce(0) { $0 + $1.messages },
                tokensByBucket: Dictionary(grouping: rows, by: \.bucket).mapValues { $0.reduce(0) { $0 + $1.tokens.total } }
            )
        }

        let yearStart = formatter.string(from: calendar.date(byAdding: .day, value: -370, to: today) ?? today)
        self.heatmap = Dictionary(grouping: allSelected.filter { $0.day >= yearStart }, by: \.day)
            .mapValues { $0.reduce(0) { $0 + $1.tokens.total } }
    }
}

extension StatsReport {
    static func bySource(_ rows: [UsageRow]) -> [(source: String, tokens: Int)] {
        Dictionary(grouping: rows, by: { UsageSource.title($0.source) })
            .map { (source: $0.key, tokens: $0.value.reduce(0) { $0 + $1.tokens.total }) }
            .filter { $0.tokens > 0 }
            .sorted { $0.tokens > $1.tokens }
    }
}

public enum ModelName {
    /// `claude-opus-5-5` → `Opus 5.5`, `claude-sonnet-5-20260101` → `Sonnet 5`.
    public static func display(_ model: String) -> String {
        guard model.hasPrefix("claude-") else { return model }
        var name = model
        name.removeFirst("claude-".count)
        if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
        var parts = name.split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        guard let family = parts.first, !family.isEmpty, Int(family) == nil else { return model }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }
}

/// Four heatmap levels by rank among active days, so one huge day doesn't
/// wash out the rest. Shared by the terminal and the app.
public struct HeatmapScale: Sendable {
    private let sorted: [Int]

    public init(_ counts: [String: Int]) {
        sorted = counts.values.filter { $0 > 0 }.sorted()
    }

    /// 0 for no activity, otherwise 1…4.
    public func level(_ value: Int) -> Int {
        guard value > 0, !sorted.isEmpty else { return 0 }
        var low = 0
        var high = sorted.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < value { low = mid + 1 } else { high = mid }
        }
        let rank = Double(low) / Double(max(sorted.count - 1, 1))
        return min(4, 1 + Int(rank * 3.999))
    }
}
