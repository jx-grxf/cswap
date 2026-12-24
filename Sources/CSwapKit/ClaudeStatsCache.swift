import Foundation

/// Claude Code's own `/stats` cache (`<seat>/stats-cache.json`). It keeps
/// daily totals after Claude Code deletes old transcripts, which makes it the
/// only record of that usage. Totals only: no account, no token types, and
/// every transcript line counted, so roughly twice the real number.
enum ClaudeStatsCache {
    static let source = "~stats-cache"

    /// `day|model` → tokens, the highest value across all seats.
    static func dailyTokens(seats: [Seat]) -> [String: Int] {
        struct File: Decodable {
            struct Day: Decodable {
                var date: String
                var tokensByModel: [String: Int]
            }
            var dailyModelTokens: [Day]?
        }
        var result: [String: Int] = [:]
        for seat in seats {
            guard let data = try? Data(contentsOf: seat.configDir.appendingPathComponent("stats-cache.json")),
                  let file = try? JSONDecoder().decode(File.self, from: data)
            else { continue }
            for day in file.dailyModelTokens ?? [] {
                for (model, tokens) in day.tokensByModel {
                    let key = "\(day.date)|\(model)"
                    result[key] = max(result[key] ?? 0, tokens)
                }
            }
        }
        return result
    }

    /// What /stats knew about beyond the transcripts CSwap has read, scaled
    /// to replies counted once and split like the model's known usage.
    static func deletedUsage(cache: StatsCache, counted: [UsageRow]) -> [UsageRow] {
        guard !cache.claudeDaily.isEmpty else { return [] }
        var raw: [String: Int] = [:]
        for state in cache.files.values {
            raw.merge(state.rawTokens, uniquingKeysWith: +)
        }

        var countedByModel: [String: TokenCounts] = [:]
        for row in counted { countedByModel[row.model, default: TokenCounts()] += row.tokens }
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

        var rows: [UsageRow] = []
        for (key, claudeTokens) in cache.claudeDaily {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let missing = claudeTokens - (raw[key] ?? 0)
            // Ignore rounding-level differences on days whose transcripts exist.
            guard missing > max(1_000_000, claudeTokens / 50) else { continue }
            let (ratio, mix) = profile(for: parts[1])
            let estimate = Double(missing) * ratio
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
