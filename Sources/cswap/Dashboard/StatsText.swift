import CSwapKit
import Foundation

/// A report plus the split into fresh and cache tokens. Cache reads are most
/// of all tokens and would drown the rest in one number.
struct StatsFigures {
    struct Line {
        var name: String
        var note: String?
        var tokens: TokenCounts
        /// Of all fresh tokens shown.
        var share: Double
        var sessions: Int?
        var messages: Int
        var activeDays: Int?
        var cost: Double?
    }

    let report: StatsReport
    let freshByDay: [String: Int]
    let accounts: [Line]
    let models: [Line]

    init(snapshot: StatsSnapshot, selection: StatsSelection, range: StatsRange, prices: PriceBook, now: Date = Date()) {
        let report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices, now: now)
        self.report = report
        freshByDay = snapshot.rows.reduce(into: [:]) { days, row in
            if case let .bucket(bucket) = selection, row.bucket != bucket { return }
            days[row.day, default: 0] += row.tokens.fresh
        }
        let everyone = Double(max(1, report.accounts.reduce(0) { $0 + $1.tokens.fresh }))
        accounts = report.accounts.filter { $0.tokens.total > 0 || $0.bucket.seatSlug != nil }.map { line in
            Line(
                name: line.bucket.title,
                note: line.bucket.seatSlug.map(snapshot.removedSeats.contains) == true ? "removed" : nil,
                tokens: line.tokens, share: Double(line.tokens.fresh) / everyone, sessions: line.sessions,
                messages: line.messages, activeDays: line.activeDays, cost: line.cost
            )
        }
        let selected = Double(max(1, report.tokens.fresh))
        models = report.models.map { line in
            Line(
                name: line.displayName, tokens: line.tokens, share: Double(line.tokens.fresh) / selected,
                messages: line.messages, cost: line.cost
            )
        }
        .sorted { ($0.tokens.fresh, $0.tokens.total) > ($1.tokens.fresh, $1.tokens.total) }
    }
}

/// The figures as text, for the dashboard and for `cswap stats --plain`.
enum StatsText {
    static let freshNote = "Fresh tokens are input and output. Cache tokens are context Claude Code stores and reads again."
    static let dedupeNote = "Each reply counts once. Claude Code's /stats counts one per content block, and each account there sees the shared transcripts of all."

    static func plain(_ figures: StatsFigures, width: Int = 100) -> [StyledLine] {
        let report = figures.report
        var lines: [StyledLine] = [
            [Span("CSwap stats", .bold), Span(" · \(report.selection.title) · \(report.range.title)", .dim)], [],
        ]
        lines += overview(figures) + [[]] + heatmap(figures.freshByDay, width: width)
        if report.selection == .all {
            lines += [[], [Span("Accounts", .bold)]] + accounts(figures, width: width)
        }
        lines += [[], [Span("Models", .bold)]] + models(figures, width: width)
        return lines + [[], [Span(freshNote, .dim)], [Span(dedupeNote, .dim)]]
    }

    // MARK: - Overview

    static func overview(_ figures: StatsFigures) -> [StyledLine] {
        let report = figures.report
        let tokens = report.tokens
        func row(_ label: String, _ value: String, _ detail: String = "") -> StyledLine {
            [Span(TextWidth.pad(label, to: 17)), Span(TextWidth.pad(value, to: 10), .figure), Span(detail, .dim)]
        }
        func compact(_ value: Int) -> String { TokenFormat.compact(value) }
        func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }

        var lines = [
            row("Fresh tokens", compact(tokens.fresh), "input \(compact(tokens.input)), output \(compact(tokens.output))"),
            row("Cache tokens", compact(tokens.cached), "read \(compact(tokens.cacheRead)), written \(compact(tokens.cacheWrite))"),
        ]
        if let cost = report.cost {
            let missing = report.unpricedModels.map(ModelName.display).joined(separator: ", ")
            lines.append(row("API list price", "≈ " + TokenFormat.cost(cost), "estimate" + (missing.isEmpty ? "" : ", without \(missing)")))
        }
        let pairs = [
            (row("Sessions", compact(report.sessions)), row("Longest session", report.longestSession.map(TokenFormat.duration) ?? "–")),
            (row("Replies", compact(report.messages)), row("Longest streak", days(report.longestStreak))),
            (row("Active days", "\(report.activeDays) of \(report.rangeDays)"), row("Current streak", days(report.currentStreak))),
            (row("Most used model", report.favoriteModel.map(ModelName.display) ?? "–"),
             row("Most active day", report.mostActiveDay.map(dayFormatter.string) ?? "–")),
        ]
        lines += pairs.map { $0.padded(to: 38) + $1 }
        if report.sources.count > 1 {
            let parts = report.sources.prefix(4).map { "\($0.source) \(compact($0.tokens))" }
            lines.append([Span("All tokens by app: " + parts.joined(separator: ", "), .dim)])
        }
        return lines
    }

    // MARK: - Heatmap

    /// GitHub-style year grid: one column per week, Monday on top. Shades
    /// instead of colors, so it reads the same on any background.
    static func heatmap(_ counts: [String: Int], width: Int, now: Date = Date()) -> [StyledLine] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = .current

        let labelWidth = 5
        let cell = width >= labelWidth + 53 * 2 ? 2 : 1
        let weeks = max(4, min(53, (width - labelWidth) / cell))
        let today = calendar.startOfDay(for: now)
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
              let firstWeek = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek)
        else { return [] }

        let firstKey = keyFormatter.string(from: firstWeek)
        let scale = HeatmapScale(counts.filter { $0.key >= firstKey })
        let shades = ["·", "░", "▒", "▓", "█"]

        var months = Array(repeating: Character(" "), count: weeks * cell)
        var lastMonth = -1
        for column in 0..<weeks {
            guard let date = calendar.date(byAdding: .weekOfYear, value: column, to: firstWeek) else { continue }
            let month = calendar.component(.month, from: date)
            guard month != lastMonth else { continue }
            let label = Array(monthFormatter.string(from: date))
            let at = column * cell
            if at + label.count <= months.count,
               months[max(0, at - 1)..<(at + label.count)].allSatisfy({ $0 == " " }) {
                months.replaceSubrange(at..<(at + label.count), with: label)
            }
            lastMonth = month
        }

        var lines: [StyledLine] = [[Span(String(repeating: " ", count: labelWidth) + String(months), .dim)]]
        for (row, label) in ["Mon", "", "Wed", "", "Fri", "", ""].enumerated() {
            var line = [Span(TextWidth.pad(label, to: labelWidth), .dim)]
            for column in 0..<weeks {
                guard let date = calendar.date(byAdding: .day, value: column * 7 + row, to: firstWeek), date <= today else { break }
                let level = scale.level(counts[keyFormatter.string(from: date)] ?? 0)
                let text = level == 0 ? shades[0] + String(repeating: " ", count: cell - 1) : String(repeating: shades[level], count: cell)
                let style: TextStyle = level == 0 ? .dim : .figure
                if line.last?.style == style { line[line.count - 1].text += text } else { line.append(Span(text, style)) }
            }
            lines.append(line)
        }
        lines.append(
            [Span(String(repeating: " ", count: labelWidth) + "Fresh tokens per day, less ", .dim)]
                + [Span(shades.dropFirst().joined(), .figure), Span(" more", .dim)]
        )
        return lines
    }

    // MARK: - Tables

    static func accounts(_ figures: StatsFigures, width: Int) -> [StyledLine] {
        var lines = table(
            figures.accounts, title: "Account", width: width,
            columns: [
                ("Sessions", { $0.sessions.map(TokenFormat.compact) }),
                ("Days", { $0.activeDays.map(String.init) }),
                ("API price", { $0.cost.map(TokenFormat.cost) }),
            ]
        )
        let report = figures.report
        var notes = report.accounts.filter { $0.tokens.total > 0 }.compactMap { line in
            line.bucket.explanation.map { "\(line.bucket.title): \($0)" }
        }
        if !report.unassignedSources.isEmpty {
            let parts = report.unassignedSources.map { "\($0.source) \(TokenFormat.compact($0.tokens))" }
            notes.append("Unassigned by app, all tokens: " + parts.joined(separator: ", "))
        }
        for note in notes {
            lines.append([])
            lines += wrapped(note, width: width).map { [Span($0, .dim)] }
        }
        return lines
    }

    static func models(_ figures: StatsFigures, width: Int) -> [StyledLine] {
        guard !figures.models.isEmpty else { return [[Span("No usage in this range.", .dim)]] }
        return table(
            figures.models, title: "Model", width: width,
            columns: [
                ("Output", { TokenFormat.compact($0.tokens.output) }),
                ("Replies", { $0.messages > 0 ? TokenFormat.compact($0.messages) : nil }),
                ("API price", { $0.cost.map(TokenFormat.cost) }),
            ]
        )
    }

    private static func table(
        _ rows: [StatsFigures.Line], title: String, width: Int, columns: [(title: String, value: (StatsFigures.Line) -> String?)]
    ) -> [StyledLine] {
        func label(_ row: StatsFigures.Line) -> String { row.name + (row.note.map { " (\($0))" } ?? "") }
        let nameWidth = max(12, min(24, (rows.map { TextWidth.of(label($0)) }.max() ?? 0) + 1))
        let numbers = 8 + 8 + 8 + columns.count * 10
        let barWidth = min(24, width - nameWidth - numbers - 2)
        let hasBar = barWidth >= 6
        func number(_ text: String?, _ width: Int, _ style: TextStyle = .plain) -> Span {
            Span(TextWidth.pad(text ?? "–", to: width, right: true), text == nil ? .dim : style)
        }

        var header = TextWidth.pad(title, to: nameWidth) + TextWidth.pad("Fresh", to: 8, right: true)
        if hasBar { header += String(repeating: " ", count: barWidth + 2) }
        header += TextWidth.pad("Share", to: 8, right: true) + TextWidth.pad("Cache", to: 8, right: true)
        header += columns.map { TextWidth.pad($0.title, to: 10, right: true) }.joined()

        return [[Span(header, .dim)]] + rows.map { row in
            var line = [Span(TextWidth.pad(TextWidth.truncate(label(row), to: nameWidth - 1), to: nameWidth))]
            line.append(number(TokenFormat.compact(row.tokens.fresh), 8, .figure))
            if hasBar {
                let filled = max(row.tokens.fresh > 0 ? 1 : 0, Int((row.share * Double(barWidth)).rounded()))
                line.append(Span("  " + String(repeating: "━", count: min(barWidth, filled)), .figure))
                line.append(Span(String(repeating: "─", count: max(0, barWidth - filled)), .dim))
            }
            line.append(number(TokenFormat.percent(row.share), 8))
            line.append(number(TokenFormat.compact(row.tokens.cached), 8))
            return line + columns.map { number($0.value(row), 10) }
        }
    }

    // MARK: - Daily chart

    /// Fresh tokens per day, or per week when the days don't fit.
    static func daily(_ figures: StatsFigures, width: Int, height: Int) -> [StyledLine] {
        let axisWidth = 8
        let available = max(10, width - axisWidth)
        var points = figures.report.daily.map { (date: $0.date, value: figures.freshByDay[$0.day] ?? 0) }
        var unit = "day"
        if points.count > available {
            unit = "week"
            // Counted back from today, so only the oldest week can be short.
            points = stride(from: points.count, to: 0, by: -7).map { end in
                let days = points[max(0, end - 7)..<end]
                return (days.first!.date, days.reduce(0) { $0 + $1.value })
            }.reversed().suffix(available)
        }
        guard let peak = points.map(\.value).max(), peak > 0 else { return [[Span("No usage in this range.", .dim)]] }

        let column = max(1, min(4, available / points.count))
        let bar = column >= 3 ? column - 1 : column
        let eighths = ["", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
        var lines: [StyledLine] = [[Span("Fresh tokens per \(unit)", .bold)], []]
        for row in (0..<height).reversed() {
            let label = row == height - 1 ? TokenFormat.compact(peak) : row == 0 ? "0" : ""
            var text = ""
            for point in points {
                let top = Int((Double(point.value) * Double(height * 8) / Double(peak)).rounded(.up))
                let part = max(0, min(8, top - row * 8))
                text += part == 0 ? String(repeating: " ", count: column)
                    : String(repeating: eighths[part], count: bar) + String(repeating: " ", count: column - bar)
            }
            lines.append([Span(TextWidth.pad(label, to: axisWidth - 2, right: true) + " │", .dim), Span(text, .figure)])
        }
        let first = dayFormatter.string(from: points.first!.date)
        let last = dayFormatter.string(from: points.last!.date)
        let gap = points.count * column - first.count - last.count
        let axis = gap > 0 ? first + String(repeating: " ", count: gap) + last : last
        lines.append([Span(String(repeating: " ", count: axisWidth) + axis, .dim)])
        return lines
    }

    // MARK: - Dates

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private static let monthFormatter = formatter("MMM")
    private static let dayFormatter = formatter("MMM d")
    private static let keyFormatter = formatter("yyyy-MM-dd")
}
