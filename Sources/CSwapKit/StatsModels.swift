import Foundation

/// Who a slice of usage belongs to. Seats are named by slug; two extra
/// buckets hold usage that can't honestly be tied to one account.
public struct StatsBucket: RawRepresentable, Hashable, Codable, Sendable, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static func seat(_ slug: String) -> StatsBucket { StatsBucket(rawValue: slug) }
    /// Before the first extra account existed. `~/.claude` may have been
    /// logged into different accounts back then (CSwap 1 swapped one login).
    public static let beforeSeats = StatsBucket(rawValue: "~before")
    /// Sessions with no typed prompt in any account's history: `claude -p`,
    /// SDK runs, scheduled jobs.
    public static let unassigned = StatsBucket(rawValue: "~unassigned")
    /// Usage only Claude Code's /stats cache still knows about, because the
    /// transcripts have been deleted since.
    public static let deletedTranscripts = StatsBucket(rawValue: "~deleted")

    public var seatSlug: String? { rawValue.hasPrefix("~") ? nil : rawValue }

    public var title: String {
        switch self {
        case .beforeSeats: return "Before accounts"
        case .unassigned: return "Unassigned"
        case .deletedTranscripts: return "Deleted transcripts"
        default: return rawValue
        }
    }

    public var explanation: String? {
        switch self {
        case .beforeSeats:
            return "Usage from before your first extra account. It can't be tied to one account."
        case .deletedTranscripts:
            return "Usage from transcripts Claude Code has since deleted, taken from its /stats cache. Before Claude Code 2.1.354 /stats counted each reply about twice, so older days are scaled by the ratio measured on the transcripts that still exist. All are split by token type like the model's other usage. An estimate, not tied to an account."
        case .unassigned:
            return "Sessions neither the transcript nor an account's prompt history, T3 Code or Claude Desktop ties to an account here, such as claude -p, SDK runs and scheduled jobs."
        default:
            return nil
        }
    }

    /// `main` first, then seats alphabetically, then the two extra buckets.
    public static func < (lhs: StatsBucket, rhs: StatsBucket) -> Bool {
        func rank(_ bucket: StatsBucket) -> Int {
            switch bucket {
            case .seat(Seat.mainSlug): return 0
            case .beforeSeats: return 2
            case .deletedTranscripts: return 3
            case .unassigned: return 4
            default: return 1
            }
        }
        let (l, r) = (rank(lhs), rank(rhs))
        return l == r ? lhs.rawValue < rhs.rawValue : l < r
    }
}

public struct TokenCounts: Codable, Hashable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
    }

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    public var total: Int { input + output + cacheRead + cacheWrite }
    /// What was typed and written, without the context read again from cache.
    public var fresh: Int { input + output }
    public var cached: Int { cacheRead + cacheWrite }
    /// Everything the model read; long-context prices go by this.
    var prompt: Int { input + cacheRead + cacheWrite }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m,
            cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h
        )
    }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) { lhs = lhs + rhs }
}

/// Usage of one bucket on one local calendar day with one model.
public struct UsageRow: Codable, Hashable, Sendable {
    public var bucket: StatsBucket
    /// `yyyy-MM-dd` in the current time zone.
    public var day: String
    public var model: String
    public var tokens: TokenCounts
    /// Model replies, each counted once.
    public var messages: Int
    /// Claude Code's `entrypoint`: cli, claude-desktop, t3-code, sdk-py, …
    public var source: String?
    /// The part of `tokens` in prompts longer than each threshold, for
    /// models that cost more there.
    var longPrompts: [Int: TokenCounts] = [:]

    init(bucket: StatsBucket, day: String, model: String, tokens: TokenCounts, messages: Int, source: String?) {
        self.bucket = bucket
        self.day = day
        self.model = model
        self.tokens = tokens
        self.messages = messages
        self.source = source
    }
}

public enum UsageSource {
    public static func title(_ entrypoint: String?) -> String {
        switch entrypoint {
        case "cli": return "Claude Code CLI"
        case "claude-desktop": return "Claude Desktop"
        case "claude-vscode": return "VS Code"
        case "t3-code": return "T3 Code"
        case ClaudeStatsCache.source: return "Deleted transcripts"
        case let value? where value.hasPrefix("sdk"): return "Agent SDK"
        case let value?: return value
        case nil: return "Unknown"
        }
    }
}

/// The part of one session that ran in one bucket. A session moved with
/// `/swap` has one of these per account.
public struct SessionSpan: Codable, Hashable, Sendable {
    public var id: String
    public var bucket: StatsBucket
    public var first: Date
    public var last: Date
    public var messages: Int
}

public enum StatsRange: String, CaseIterable, Codable, Sendable {
    case week = "7d"
    case month = "30d"
    case all

    public var title: String {
        switch self {
        case .week: return "Last 7 days"
        case .month: return "Last 30 days"
        case .all: return "All time"
        }
    }

    public var shortTitle: String {
        switch self {
        case .week: return "7 days"
        case .month: return "30 days"
        case .all: return "All time"
        }
    }

    var days: Int? {
        switch self {
        case .week: return 7
        case .month: return 30
        case .all: return nil
        }
    }
}

public enum TokenFormat {
    /// Same style as Claude Code's /stats: `850`, `1.2k`, `170.8m`, `49.8b`.
    public static func compact(_ value: Int) -> String {
        let v = Double(value)
        switch abs(v) {
        case 1e12...: return String(format: "%.1ft", v / 1e12)
        case 1e9...: return String(format: "%.1fb", v / 1e9)
        case 1e6...: return String(format: "%.1fm", v / 1e6)
        case 1e3...: return String(format: "%.1fk", v / 1e3)
        default: return "\(value)"
        }
    }

    /// Chart axis labels: `750m`, `1b`, `1.5b`.
    public static func axis(_ value: Int) -> String {
        compact(value).replacingOccurrences(of: ".0", with: "")
    }

    public static func cost(_ usd: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.locale = Locale(identifier: "en_US")
        formatter.maximumFractionDigits = usd >= 100 ? 0 : 2
        formatter.minimumFractionDigits = usd >= 100 ? 0 : 2
        return formatter.string(from: NSNumber(value: usd)) ?? String(format: "$%.2f", usd)
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let (d, h, m) = (minutes / 1440, minutes % 1440 / 60, minutes % 60)
        if d > 0 { return "\(d)d \(h)h \(m)m" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    public static func percent(_ fraction: Double) -> String {
        fraction > 0 && fraction < 0.001 ? "<0.1%" : String(format: "%.1f%%", fraction * 100)
    }
}
