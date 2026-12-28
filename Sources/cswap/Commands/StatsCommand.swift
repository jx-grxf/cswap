import CSwapKit
import Foundation

extension CSwapCLI {
    static func stats(_ args: [String]) async {
        var range = StatsRange.all
        if args.contains("--7d") || args.contains("--week") { range = .week }
        if args.contains("--30d") || args.contains("--month") { range = .month }
        let name = option("--account", in: args) ?? args.first { !$0.hasPrefix("-") }

        if Terminal.isInteractive, !args.contains("--plain"), !args.contains("--json") {
            if let name, StatsStore(seats: store).cached()?.buckets.contains(where: { $0.seatSlug == name }) != true,
               store.seat(named: name) == nil {
                fail("No account named \u{201C}\(name)\u{201D}. Accounts: \(accountNames).")
            }
            openDashboard(DashboardStart(tab: .stats, statsAccount: name, statsRange: range))
        }

        let statsStore = StatsStore(seats: store)
        async let pricesTask = PriceStore(stats: statsStore).load()
        let snapshot = await Task.detached { statsStore.refresh() }.value
        let prices = await pricesTask

        var selection = StatsSelection.all
        if let name {
            guard let bucket = snapshot.buckets.first(where: { $0.seatSlug == name }) else {
                fail("No account named \u{201C}\(name)\u{201D}. Accounts: \(snapshot.buckets.compactMap(\.seatSlug).joined(separator: ", ")).")
            }
            selection = .bucket(bucket)
        }
        let figures = StatsFigures(snapshot: snapshot, selection: selection, range: range, prices: prices)
        if args.contains("--json") {
            printJSON(figures, snapshot: snapshot)
        } else if snapshot.isEmpty {
            print("No Claude Code usage found yet.")
        } else {
            let styled = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["TERM"] != "dumb"
            for line in StatsText.plain(figures) { print(line.text(styled: styled, color: Style.enabled)) }
        }
    }

    private static func printJSON(_ figures: StatsFigures, snapshot: StatsSnapshot) {
        struct Tokens: Encodable {
            var input, output, cacheRead, cacheWrite5m, cacheWrite1h, total, fresh, cached: Int
            init(_ t: TokenCounts) {
                (input, output, cacheRead, cacheWrite5m, cacheWrite1h, total) = (t.input, t.output, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.total)
                (fresh, cached) = (t.fresh, t.cached)
            }
        }
        struct Account: Encodable {
            var name: String
            var title: String
            var removed: Bool
            var tokens: Tokens
            var messages, sessions, activeDays: Int
            var costUSD: Double?
            var sources: [String: Int]
        }
        struct Model: Encodable {
            var model: String
            var tokens: Tokens
            var messages: Int
            var costUSD: Double?
        }
        struct Day: Encodable {
            var day: String
            var tokens, freshTokens, messages: Int
        }
        struct Output: Encodable {
            var range: String
            var selection: String
            var updatedAt: Date
            var tokens: Tokens
            var messages, sessions, activeDays, longestStreak, currentStreak: Int
            var costUSD: Double?
            var unpricedModels: [String]
            var accounts: [Account]
            var models: [Model]
            var daily: [Day]
        }
        let report = figures.report
        let selectionName: String
        if case let .bucket(bucket) = report.selection { selectionName = bucket.rawValue } else { selectionName = "all" }
        let output = Output(
            range: report.range.rawValue,
            selection: selectionName,
            updatedAt: snapshot.updatedAt,
            tokens: Tokens(report.tokens),
            messages: report.messages,
            sessions: report.sessions,
            activeDays: report.activeDays,
            longestStreak: report.longestStreak,
            currentStreak: report.currentStreak,
            costUSD: report.cost,
            unpricedModels: report.unpricedModels,
            accounts: report.accounts.map {
                Account(
                    name: $0.bucket.rawValue, title: $0.bucket.title,
                    removed: $0.bucket.seatSlug.map(snapshot.removedSeats.contains) ?? false,
                    tokens: Tokens($0.tokens), messages: $0.messages, sessions: $0.sessions,
                    activeDays: $0.activeDays, costUSD: $0.cost,
                    sources: Dictionary($0.sources.map { ($0.source, $0.tokens) }, uniquingKeysWith: +)
                )
            },
            models: report.models.map { Model(model: $0.model, tokens: Tokens($0.tokens), messages: $0.messages, costUSD: $0.cost) },
            daily: report.daily.filter { $0.messages > 0 }.map { Day(day: $0.day, tokens: $0.tokens, freshTokens: figures.freshByDay[$0.day] ?? 0, messages: $0.messages) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(output) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
}
