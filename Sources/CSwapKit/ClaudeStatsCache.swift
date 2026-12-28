import Foundation

/// Claude Code's own `/stats` cache (`<seat>/stats-cache.json`). It keeps
/// daily totals after Claude Code deletes old transcripts, which makes it the
/// only record of that usage. Totals only: no account and no token types.
///
/// Until 2.1.354 it counted every transcript line, roughly twice the real
/// number. Since then each reply counts once, and days whose transcripts
/// still existed were corrected; the others kept the old number.
enum ClaudeStatsCache {
    static let source = "~stats-cache"
    /// Day 2.1.354 came out.
    private static let countsOnceSince = "2026-12-21"

    private struct File: Decodable {
        struct Day: Decodable {
            var date: String
            var tokensByModel: [String: Int]
        }
        var lastComputedDate: String?
        var dailyModelTokens: [Day]?
    }

    static func merge(seats: [Seat], into cache: inout StatsCache, days: DayNames) {
        let files = seats.compactMap { seat -> File? in
            guard let data = try? Data(contentsOf: seat.configDir.appendingPathComponent("stats-cache.json")) else { return nil }
            return try? JSONDecoder().decode(File.self, from: data)
        }
        guard !files.isEmpty else { return }
        let raw = rawTokens(cache)
        var once: [String: Int] = [:]
        for row in cache.files.values.lazy.flatMap(\.rows) {
            once["\(days.day(of: row.time))|\(row.model)", default: 0] += row.tokens.total
        }
        for file in files { merge(file, into: &cache, raw: raw, once: once) }
    }

    private static func merge(_ file: File, into cache: inout StatsCache, raw: [String: Int], once: [String: Int]) {
        var values: [String: Int] = [:]
        for day in file.dailyModelTokens ?? [] {
            for (model, tokens) in day.tokensByModel { values["\(day.date)|\(model)"] = tokens }
        }
        // The file doesn't say how it counts. Days with all their transcripts
        // show it: they match one of our two sums.
        var votes = 0
        for (key, value) in values {
            guard let lines = raw[key], let replies = once[key], replies > 0, Double(lines) > Double(replies) * 1.2 else { continue }
            if isClose(value, replies) { votes += 1 } else if isClose(value, lines) { votes -= 1 }
        }
        let countsOnce = votes == 0 ? (file.lastComputedDate ?? "") >= countsOnceSince : votes > 0

        for (key, value) in values {
            let isOld: Bool
            if !countsOnce {
                isOld = true
            } else if let before = cache.claudeDaily[key] {
                isOld = Double(value) > Double(before) * 0.97
            } else {
                isOld = key < countsOnceSince && once[key] == nil
            }
            if isOld {
                cache.claudeDaily[key] = max(cache.claudeDaily[key] ?? 0, value)
            } else {
                cache.claudeDailyOnce[key] = max(cache.claudeDailyOnce[key] ?? 0, value)
            }
        }
    }

    private static func isClose(_ value: Int, _ other: Int) -> Bool {
        abs(Double(value - other)) < Double(other) * 0.03
    }

    private static func rawTokens(_ cache: StatsCache) -> [String: Int] {
        cache.files.values.reduce(into: [:]) { $0.merge($1.rawTokens, uniquingKeysWith: +) }
    }

    /// What /stats knew about beyond the transcripts CSwap has read, as
    /// replies counted once and split like the model's known usage.
    static func deletedUsage(cache: StatsCache, counted: [UsageRow]) -> [UsageRow] {
        guard !cache.claudeDaily.isEmpty || !cache.claudeDailyOnce.isEmpty else { return [] }
        let raw = rawTokens(cache)
        var once: [String: Int] = [:]
        var countedByModel: [String: TokenCounts] = [:]
        for row in counted {
            once["\(row.day)|\(row.model)", default: 0] += row.tokens.total
            countedByModel[row.model, default: TokenCounts()] += row.tokens
        }
        var rawByModel: [String: Int] = [:]
        for (key, tokens) in raw {
            rawByModel[String(key.split(separator: "|", maxSplits: 1).last ?? ""), default: 0] += tokens
        }
        let countedTotal = countedByModel.values.reduce(TokenCounts()) { $0 + $1 }
        let rawTotal = rawByModel.values.reduce(0, +)
        guard rawTotal > 0 else { return [] }

        // Models with little transcript data borrow the overall ratio and mix.
        func profile(for model: String) -> (ratio: Double, mix: TokenCounts) {
            if let tokens = countedByModel[model], let rawTokens = rawByModel[model], rawTokens > 50_000_000 {
                return (Double(tokens.total) / Double(rawTokens), tokens)
            }
            return (Double(countedTotal.total) / Double(rawTotal), countedTotal)
        }
        // Rounding-level differences on days whose transcripts exist are noise.
        func missing(_ total: Int?, _ known: Int?) -> Double {
            guard let total else { return 0 }
            let missing = total - (known ?? 0)
            return missing > max(1_000_000, total / 50) ? Double(missing) : 0
        }

        var rows: [UsageRow] = []
        for key in Set(cache.claudeDaily.keys).union(cache.claudeDailyOnce.keys) {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let (ratio, mix) = profile(for: parts[1])
            let exact = missing(cache.claudeDailyOnce[key], once[key])
            let scaled = missing(cache.claudeDaily[key], raw[key]) * ratio
            // A day corrected after part of its transcripts was deleted lost
            // that part; the old number still has it.
            let estimate = cache.claudeDailyOnce[key] == nil || scaled > exact * 1.5 ? scaled : exact
            guard estimate > 0 else { continue }
            let total = Double(max(mix.total, 1))
            func share(_ value: Int) -> Int { Int(estimate * Double(value) / total) }
            rows.append(UsageRow(
                bucket: .deletedTranscripts,
                day: parts[0],
                model: parts[1],
                tokens: TokenCounts(
                    input: share(mix.input),
                    output: share(mix.output),
                    cacheRead: share(mix.cacheRead),
                    cacheWrite5m: share(mix.cacheWrite5m),
                    cacheWrite1h: share(mix.cacheWrite1h)
                ),
                messages: 0,
                source: source
            ))
        }
        return rows
    }
}
