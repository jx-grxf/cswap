import CSwapKit
import SwiftUI

enum StatsMetric: String, CaseIterable, Identifiable, Sendable {
    case fresh, cache, replies

    var id: Self { self }

    var title: String {
        switch self {
        case .fresh: return "Fresh tokens"
        case .cache: return "Cache tokens"
        case .replies: return "Replies"
        }
    }

    var unit: String { self == .replies ? "replies" : "tokens" }
}

/// Fresh and cache tokens apart, by day and by app. `StatsReport` has only
/// their sum there.
struct StatsFigures: Sendable {
    struct Amount: Sendable {
        var tokens = TokenCounts()
        var replies = 0

        func value(_ metric: StatsMetric) -> Int {
            switch metric {
            case .fresh: return tokens.fresh
            case .cache: return tokens.cached
            case .replies: return replies
            }
        }

        static func += (lhs: inout Amount, rhs: Amount) {
            lhs.tokens += rhs.tokens
            lhs.replies += rhs.replies
        }
    }

    /// A day, or a week when the range is long.
    struct Bin: Identifiable, Sendable {
        var start: Date
        var parts: [StatsBucket: Amount]
        var id: Date { start }

        func total(_ metric: StatsMetric) -> Int { parts.values.reduce(0) { $0 + $1.value(metric) } }
    }

    var bins: [Bin] = []
    var isWeekly = false
    /// Fresh tokens per day of the last year, whatever the range.
    var heatmap: [String: Int] = [:]
    var sources: [(name: String, tokens: TokenCounts)] = []

    static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    init(snapshot: StatsSnapshot, report: StatsReport, palette: StatsPalette) {
        let selected = snapshot.rows.filter { row in
            if case let .bucket(bucket) = report.selection { return row.bucket == bucket }
            return true
        }
        for row in selected { heatmap[row.day, default: 0] += row.tokens.fresh }

        let days = report.daily.map { (key: $0.day, date: $0.date) }
        guard let first = days.first?.key else { return }
        var bySource: [String: TokenCounts] = [:]
        var byDay: [String: [StatsBucket: Amount]] = [:]
        for row in selected where row.day >= first {
            bySource[UsageSource.title(row.source), default: TokenCounts()] += row.tokens
            let series = report.selection == .all ? palette.series(of: row.bucket) : row.bucket
            byDay[row.day, default: [:]][series, default: Amount()] += Amount(tokens: row.tokens, replies: row.messages)
        }
        sources = bySource.map { (name: $0.key, tokens: $0.value) }
            .filter { $0.tokens.total > 0 }
            .sorted { $0.tokens.fresh > $1.tokens.fresh }

        // Bars of single days get thinner than a point after four months.
        isWeekly = days.count > 120
        let calendar = Calendar.current
        for day in days {
            let start = isWeekly ? calendar.dateInterval(of: .weekOfYear, for: day.date)?.start ?? day.date : day.date
            let parts = byDay[day.key] ?? [:]
            if bins.last?.start == start {
                bins[bins.count - 1].parts.merge(parts) { $0.adding($1) }
            } else {
                bins.append(Bin(start: start, parts: parts))
            }
        }
    }
}

private extension StatsFigures.Amount {
    func adding(_ other: Self) -> Self {
        var sum = self
        sum += other
        return sum
    }
}

/// Which account has which color. With more accounts than hues the most used
/// ones keep one, and the choice does not depend on the range shown.
struct StatsPalette: Sendable, Equatable {
    static let otherAccounts = StatsBucket(rawValue: "~others")
    static let noAccount = StatsBucket(rawValue: "~none")

    private(set) var named: [StatsBucket] = []
    private(set) var hasOthers = false

    init() {}

    init(snapshot: StatsSnapshot) {
        let seats = snapshot.buckets.filter { $0.seatSlug != nil }
        let hues = StatsTint.accounts.count
        guard seats.count > hues else { named = seats; return }
        var fresh: [StatsBucket: Int] = [:]
        for row in snapshot.rows { fresh[row.bucket, default: 0] += row.tokens.fresh }
        let top = Set(seats.sorted { (fresh[$0] ?? 0, $1) > (fresh[$1] ?? 0, $0) }.prefix(hues))
        named = seats.filter(top.contains)
        hasOthers = true
    }

    /// The chart series a bucket belongs to.
    func series(of bucket: StatsBucket) -> StatsBucket {
        guard bucket.seatSlug != nil else { return Self.noAccount }
        return named.contains(bucket) ? bucket : Self.otherAccounts
    }

    var allSeries: [StatsBucket] { named + [Self.otherAccounts, Self.noAccount] }

    func color(_ bucket: StatsBucket) -> Color {
        if let index = named.firstIndex(of: bucket) { return StatsTint.accounts[index] }
        return bucket == Self.otherAccounts || bucket.seatSlug != nil ? StatsTint.otherAccounts : StatsTint.noAccount
    }

    func color(_ selection: StatsSelection) -> Color {
        switch selection {
        case .all: return StatsTint.total
        case let .bucket(bucket): return color(bucket)
        }
    }

    func title(_ bucket: StatsBucket, names: AccountNames) -> String {
        switch bucket {
        case Self.otherAccounts: return "Other accounts"
        case Self.noAccount: return "Not tied to an account"
        default: return names.bucket(bucket)
        }
    }
}
