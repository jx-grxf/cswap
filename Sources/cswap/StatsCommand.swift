import CSwapKit
import Darwin
import Foundation

extension CSwapCLI {
    static func stats(_ args: [String]) async {
        var range = StatsRange.all
        if args.contains("--7d") || args.contains("--week") { range = .week }
        if args.contains("--30d") || args.contains("--month") { range = .month }

        let statsStore = StatsStore(seats: store)
        let interactive = isatty(STDOUT_FILENO) == 1 && isatty(STDIN_FILENO) == 1
            && !args.contains("--plain") && !args.contains("--json")
        if interactive, statsStore.cached() == nil {
            FileHandle.standardError.write(Data("Reading Claude Code transcripts for the first time…\n".utf8))
        }

        async let pricesTask = PriceStore(stats: statsStore).load()
        let snapshot = await Task.detached { statsStore.refresh() }.value
        let prices = await pricesTask

        var selection = StatsSelection.all
        if let name = (option("--account", in: args) ?? args.first { !$0.hasPrefix("-") }) {
            guard let bucket = snapshot.buckets.first(where: { $0.seatSlug == name }) else {
                fail("No account named \u{201C}\(name)\u{201D}. Accounts: \(snapshot.buckets.compactMap(\.seatSlug).joined(separator: ", ")).")
            }
            selection = .bucket(bucket)
        }

        if args.contains("--json") {
            printStatsJSON(snapshot: snapshot, selection: selection, range: range, prices: prices)
        } else if interactive {
            StatsTUI(store: statsStore, snapshot: snapshot, prices: prices, selection: selection, range: range).run()
        } else {
            print(StatsText.plain(snapshot: snapshot, selection: selection, range: range, prices: prices, color: Style.enabled))
        }
    }

    private static func printStatsJSON(snapshot: StatsSnapshot, selection: StatsSelection, range: StatsRange, prices: PriceBook) {
        struct Tokens: Encodable {
            var input, output, cacheRead, cacheWrite5m, cacheWrite1h, total: Int
            init(_ t: TokenCounts) {
                (input, output, cacheRead, cacheWrite5m, cacheWrite1h, total) = (t.input, t.output, t.cacheRead, t.cacheWrite5m, t.cacheWrite1h, t.total)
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
            var tokens, messages: Int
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
        let report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices)
        let selectionName: String
        if case let .bucket(bucket) = selection { selectionName = bucket.rawValue } else { selectionName = "all" }
        let output = Output(
            range: range.rawValue,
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
            daily: report.daily.filter { $0.messages > 0 }.map { Day(day: $0.day, tokens: $0.tokens, messages: $0.messages) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(output) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
}

// MARK: - Rendering

/// ANSI helpers for the stats screens. Colors are 256-color codes so they
/// read the same in Terminal, iTerm and Ghostty.
struct Paint {
    var enabled: Bool

    func code(_ code: String, _ text: String) -> String {
        enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    func bold(_ text: String) -> String { code("1", text) }
    func dim(_ text: String) -> String { code("2", text) }
    func fg(_ color: Int, _ text: String) -> String { code("38;5;\(color)", text) }
    func reverse(_ text: String) -> String { code("7", text) }

    /// Claude Code's own orange, so numbers look like /stats.
    static let accent = 173
    /// Empty heatmap cell, then four levels from dim to full accent.
    static let heat = [238, 94, 130, 166, 173]
    static let accounts = [75, 114, 179, 176, 80, 210, 147]
    static let neutral = 245

    static func color(for bucket: StatsBucket, in buckets: [StatsBucket]) -> Int {
        guard bucket.seatSlug != nil else { return neutral }
        let seats = buckets.filter { $0.seatSlug != nil }
        let index = seats.firstIndex(of: bucket) ?? 0
        return accounts[index % accounts.count]
    }
}

/// Length on screen, ignoring ANSI escape sequences.
func visibleWidth(_ text: String) -> Int {
    var width = 0
    var inEscape = false
    for scalar in text.unicodeScalars {
        if inEscape {
            if scalar == "m" { inEscape = false }
        } else if scalar == "\u{1B}" {
            inEscape = true
        } else {
            width += 1
        }
    }
    return width
}

func pad(_ text: String, _ width: Int, right: Bool = false) -> String {
    let gap = String(repeating: " ", count: max(0, width - visibleWidth(text)))
    return right ? gap + text : text + gap
}

enum StatsText {
    static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM"
        return formatter
    }()

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// GitHub-style year grid: one column per week, Monday on top.
    static func heatmap(_ counts: [String: Int], width: Int, paint: Paint, now: Date = Date()) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = .current
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        let labelWidth = 5
        let cell = width >= labelWidth + 53 * 2 ? 2 : 1
        let weeks = max(4, min(53, (width - labelWidth) / cell))
        let today = calendar.startOfDay(for: now)
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
              let firstWeek = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek)
        else { return [] }

        let scale = HeatmapScale(counts)

        var header = Array(repeating: Character(" "), count: weeks * cell)
        var lastMonth = -1
        for column in 0..<weeks {
            guard let date = calendar.date(byAdding: .weekOfYear, value: column, to: firstWeek) else { continue }
            let month = calendar.component(.month, from: date)
            if month != lastMonth {
                let label = Array(monthFormatter.string(from: date))
                let at = column * cell
                if lastMonth != -1 || column == 0, at + label.count <= header.count,
                   header[max(0, at - 1)..<min(header.count, at + label.count)].allSatisfy({ $0 == " " }) {
                    for (offset, char) in label.enumerated() { header[at + offset] = char }
                }
                lastMonth = month
            }
        }

        var lines = [String(repeating: " ", count: labelWidth) + paint.dim(String(header))]
        let dayLabels = ["Mon", "", "Wed", "", "Fri", "", ""]
        for row in 0..<7 {
            var line = pad(paint.dim(dayLabels[row]), labelWidth)
            for column in 0..<weeks {
                guard let weekStart = calendar.date(byAdding: .weekOfYear, value: column, to: firstWeek),
                      let date = calendar.date(byAdding: .day, value: row, to: weekStart)
                else { continue }
                if date > today {
                    line += String(repeating: " ", count: cell)
                    continue
                }
                let value = counts[formatter.string(from: date)] ?? 0
                let lvl = scale.level(value)
                if lvl == 0 {
                    line += paint.fg(Paint.heat[0], cell == 2 ? "· " : "·")
                } else {
                    line += paint.fg(Paint.heat[lvl], String(repeating: "█", count: cell))
                }
            }
            lines.append(line)
        }
        let legend = (1...4).map { paint.fg(Paint.heat[$0], String(repeating: "█", count: cell)) }.joined()
        lines.append("")
        lines.append(String(repeating: " ", count: labelWidth) + paint.dim("Less ") + legend + paint.dim(" More"))
        return lines
    }

    static func number(_ value: Int, _ paint: Paint) -> String {
        paint.fg(Paint.accent, TokenFormat.compact(value))
    }

    static func costLine(_ report: StatsReport, _ paint: Paint) -> String? {
        guard let cost = report.cost else { return nil }
        var text = "≈ " + paint.fg(Paint.accent, TokenFormat.cost(cost)) + paint.dim(" at API prices")
        if !report.unpricedModels.isEmpty {
            text += paint.dim(" (no price for \(report.unpricedModels.map(ModelName.display).joined(separator: ", ")))")
        }
        return text
    }

    /// Key figures in two columns, like /stats.
    static func overview(_ report: StatsReport, paint: Paint) -> [String] {
        let n = { (value: Int) in number(value, paint) }
        let mostActive = report.mostActiveDay.map { paint.fg(Paint.accent, dayFormatter.string(from: $0)) } ?? paint.dim("–")
        let favorite = report.favoriteModel.map { paint.fg(Paint.accent, ModelName.display($0)) } ?? paint.dim("–")
        let longest = report.longestSession.map { paint.fg(Paint.accent, TokenFormat.duration($0)) } ?? paint.dim("–")
        let streak = { (days: Int) in paint.fg(Paint.accent, "\(days)") + (days == 1 ? " day" : " days") }
        let left = [
            "Favorite model: " + favorite,
            "",
            "Sessions: " + n(report.sessions),
            "Active days: " + paint.fg(Paint.accent, "\(report.activeDays)") + paint.dim("/\(report.rangeDays)"),
            "Most active day: " + mostActive,
        ]
        let right = [
            "Total tokens: " + n(report.tokens.total),
            "",
            "Longest session: " + longest,
            "Longest streak: " + streak(report.longestStreak),
            "Current streak: " + streak(report.currentStreak),
        ]
        var lines = zip(left, right).map { pad($0, 32) + $1 }
        let t = report.tokens
        lines.append(paint.dim("Input \(TokenFormat.compact(t.input)) · Output \(TokenFormat.compact(t.output)) · Cache read \(TokenFormat.compact(t.cacheRead)) · Cache write \(TokenFormat.compact(t.cacheWrite))"))
        if report.sources.count > 1 {
            let parts = report.sources.map { "\($0.source) \(TokenFormat.compact($0.tokens))" }
            lines.append(paint.dim("Via " + parts.joined(separator: " · ")))
        }
        if let cost = costLine(report, paint) {
            lines.append("")
            lines.append(cost)
        }
        return lines
    }

    static func bar(_ fraction: Double, width: Int, color: Int, paint: Paint) -> String {
        let eighths = Int((max(0, min(1, fraction)) * Double(width * 8)).rounded())
        let blocks = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
        let text = String(repeating: "█", count: eighths / 8) + blocks[eighths % 8]
        return paint.fg(color, text) + String(repeating: " ", count: max(0, width - visibleWidth(text)))
    }

    static func models(_ report: StatsReport, paint: Paint, width: Int) -> [String] {
        guard !report.models.isEmpty else { return [paint.dim("No usage in this range.")] }
        let barWidth = max(8, min(24, width - 70))
        var lines = [paint.dim(pad("Model", 16) + pad("Tokens", 10, right: true) + "  " + pad("", barWidth) + pad("Share", 7, right: true)
            + pad("Output", 10, right: true) + pad("Replies", 10, right: true) + pad("Cost", 11, right: true))]
        for line in report.models {
            lines.append(
                pad(line.displayName, 16)
                    + pad(number(line.tokens.total, paint), 10, right: true) + "  "
                    + bar(line.share, width: barWidth, color: Paint.accent, paint: paint)
                    + pad(TokenFormat.percent(line.share), 7, right: true)
                    + pad(TokenFormat.compact(line.tokens.output), 10, right: true)
                    + pad(line.messages > 0 ? TokenFormat.compact(line.messages) : paint.dim("–"), 10, right: true)
                    + pad(line.cost.map(TokenFormat.cost) ?? paint.dim("–"), 11, right: true)
            )
        }
        return lines
    }

    static func accounts(_ report: StatsReport, buckets: [StatsBucket], removed: Set<String>, paint: Paint, width: Int) -> [String] {
        let barWidth = max(8, min(24, width - 76))
        let nameWidth = max(18, (buckets.map { $0.title.count }.max() ?? 0) + 4)
        var lines = [paint.dim(pad("Account", nameWidth) + pad("Tokens", 10, right: true) + "  " + pad("", barWidth) + pad("Share", 7, right: true)
            + pad("Sessions", 10, right: true) + pad("Days", 6, right: true) + pad("Cost", 11, right: true))]
        for line in report.accounts where line.tokens.total > 0 || line.bucket.seatSlug != nil {
            let color = Paint.color(for: line.bucket, in: buckets)
            var name = paint.fg(color, "●") + " " + line.bucket.title
            if let slug = line.bucket.seatSlug, removed.contains(slug) { name += paint.dim(" (removed)") }
            lines.append(
                pad(name, nameWidth)
                    + pad(number(line.tokens.total, paint), 10, right: true) + "  "
                    + bar(line.share, width: barWidth, color: color, paint: paint)
                    + pad(TokenFormat.percent(line.share), 7, right: true)
                    + pad(line.sessions > 0 ? TokenFormat.compact(line.sessions) : paint.dim("–"), 10, right: true)
                    + pad("\(line.activeDays)", 6, right: true)
                    + pad(line.cost.map(TokenFormat.cost) ?? paint.dim("–"), 11, right: true)
            )
        }
        var notes = report.accounts.filter { $0.tokens.total > 0 }.compactMap { line in
            line.bucket.explanation.map { paint.dim("\(line.bucket.title): \($0)") }
        }
        if !report.unassignedSources.isEmpty {
            let parts = report.unassignedSources.map { "\($0.source) \(TokenFormat.compact($0.tokens))" }
            notes.append(paint.dim("Unassigned by source: " + parts.joined(separator: " · ")))
        }
        if !notes.isEmpty {
            lines.append("")
            lines += notes
        }
        return lines
    }

    /// Tokens per day as vertical bars, stacked by account when all are
    /// shown. Days are grouped into weeks when they don't fit the width.
    static func daily(_ report: StatsReport, buckets: [StatsBucket], width: Int, height: Int, paint: Paint) -> [String] {
        let axisWidth = 8
        let available = max(10, width - axisWidth)
        var points = report.daily.map { (date: $0.date, total: $0.tokens, parts: $0.tokensByBucket) }
        var unit = "day"
        if points.count > available {
            unit = "week"
            var grouped: [(date: Date, total: Int, parts: [StatsBucket: Int])] = []
            for chunk in stride(from: 0, to: points.count, by: 7) {
                let slice = points[chunk..<min(chunk + 7, points.count)]
                var parts: [StatsBucket: Int] = [:]
                for point in slice { parts.merge(point.parts, uniquingKeysWith: +) }
                grouped.append((slice.first!.date, slice.reduce(0) { $0 + $1.total }, parts))
            }
            points = Array(grouped.suffix(available))
        }
        guard let peak = points.map(\.total).max(), peak > 0 else { return [paint.dim("No usage in this range.")] }

        let stacked = report.selection == .all
        let order = buckets
        let single: Int
        if case let .bucket(bucket) = report.selection { single = Paint.color(for: bucket, in: buckets) } else { single = Paint.accent }
        let column = max(1, min(4, available / points.count))
        let bar = column >= 3 ? column - 1 : column
        let eighths = ["", "▁", "▂", "▃", "▄", "▅", "▆", "▇"]

        var rows: [String] = []
        for row in stride(from: height - 1, through: 0, by: -1) {
            let label: String
            switch row {
            case height - 1: label = TokenFormat.compact(peak)
            case height / 2: label = TokenFormat.compact(peak / 2)
            case 0: label = "0"
            default: label = ""
            }
            var line = paint.dim(pad(label, axisWidth - 2, right: true)) + paint.dim(" ┤")
            for point in points {
                let scale = Double(height * 8) / Double(peak)
                let segments: [(Int, Int)]
                if stacked {
                    var cumulative = 0
                    segments = order.compactMap { bucket in
                        guard let value = point.parts[bucket], value > 0 else { return nil }
                        cumulative += value
                        return (Paint.color(for: bucket, in: buckets), Int((Double(cumulative) * scale).rounded()))
                    }
                } else {
                    segments = [(single, Int((Double(point.total) * scale).rounded()))]
                }
                let top = segments.last?.1 ?? 0
                let bottom = row * 8
                var cell = String(repeating: " ", count: bar)
                if top > bottom {
                    let middle = bottom + 4
                    let color = segments.first { $0.1 > middle }?.0 ?? segments.last?.0 ?? single
                    if top >= bottom + 8 {
                        cell = paint.fg(color, String(repeating: "█", count: bar))
                    } else {
                        let topColor = segments.last?.0 ?? single
                        cell = paint.fg(topColor, String(repeating: eighths[max(1, top - bottom)], count: bar))
                    }
                }
                line += cell + String(repeating: " ", count: column - bar)
            }
            rows.append(line)
        }

        let formatter = dayFormatter
        let span = points.count * column
        let first = formatter.string(from: points.first!.date)
        let last = formatter.string(from: points.last!.date)
        let gap = max(1, span - first.count - last.count)
        rows.append(String(repeating: " ", count: axisWidth) + paint.dim(first + String(repeating: " ", count: gap) + last))
        rows.append("")
        var legend = paint.dim("Tokens per \(unit)")
        if stacked {
            let present = order.filter { bucket in points.contains { ($0.parts[bucket] ?? 0) > 0 } }
            legend += "   " + present.map { paint.fg(Paint.color(for: $0, in: buckets), "●") + " " + $0.title }.joined(separator: "  ")
        }
        rows.append(legend)
        return rows
    }

    static let dedupeNote = "Each reply counted once. Claude Code's /stats counts one per content block, and each seat there sees the shared transcripts of every account."

    static func plain(snapshot: StatsSnapshot, selection: StatsSelection, range: StatsRange, prices: PriceBook, color: Bool) -> String {
        let paint = Paint(enabled: color)
        guard !snapshot.isEmpty else { return "No Claude Code usage found yet." }
        let report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices)
        let width = 100
        var lines = [paint.bold("CSwap stats") + paint.dim(" · \(selection.title) · \(range.title)"), ""]
        lines += heatmap(report.heatmap, width: width, paint: paint)
        lines.append("")
        lines += overview(report, paint: paint)
        if selection == .all {
            lines.append("")
            lines.append(paint.bold("Accounts"))
            lines += accounts(report, buckets: snapshot.buckets, removed: snapshot.removedSeats, paint: paint, width: width)
        }
        lines.append("")
        lines.append(paint.bold("Models"))
        lines += models(report, paint: paint, width: width)
        lines.append("")
        lines.append(paint.dim(dedupeNote))
        return lines.joined(separator: "\n")
    }
}

// MARK: - Interactive screen

/// Full-screen view like Claude Code's /stats: ←/→ picks the account, Tab
/// the page, 1/2/3 the range.
final class StatsTUI {
    enum Page: Int, CaseIterable {
        case overview, daily, models, accounts
        var title: String {
            switch self {
            case .overview: return "Overview"
            case .daily: return "Daily"
            case .models: return "Models"
            case .accounts: return "Accounts"
            }
        }
    }

    private let store: StatsStore
    private var snapshot: StatsSnapshot
    private let prices: PriceBook
    private var selection: StatsSelection
    private var range: StatsRange
    private var page = Page.overview
    private var status: String?
    private let paint = Paint(enabled: true)
    private var original = termios()

    init(store: StatsStore, snapshot: StatsSnapshot, prices: PriceBook, selection: StatsSelection, range: StatsRange) {
        self.store = store
        self.snapshot = snapshot
        self.prices = prices
        self.selection = selection
        self.range = range
    }

    private var selections: [StatsSelection] {
        [.all] + snapshot.buckets.filter { bucket in
            bucket.seatSlug != nil || snapshot.rows.contains { $0.bucket == bucket }
        }.map(StatsSelection.bucket)
    }

    func run() {
        enterRawMode()
        defer { leaveRawMode() }
        draw()
        while let key = readKey() {
            switch key {
            case .quit: return
            case .left: moveSelection(-1)
            case .right: moveSelection(1)
            case .tab: page = Page(rawValue: (page.rawValue + 1) % Page.allCases.count) ?? .overview
            case .backTab: page = Page(rawValue: (page.rawValue + Page.allCases.count - 1) % Page.allCases.count) ?? .overview
            case let .range(newRange): range = newRange
            case .refresh:
                status = "Refreshing…"
                draw()
                snapshot = store.refresh()
                status = nil
            case .resize, .other: break
            }
            draw()
        }
    }

    private func moveSelection(_ delta: Int) {
        let all = selections
        let index = all.firstIndex(of: selection) ?? 0
        selection = all[(index + delta + all.count) % all.count]
    }

    // MARK: Drawing

    private func terminalSize() -> (columns: Int, rows: Int) {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 else { return (100, 40) }
        return (Int(size.ws_col), Int(size.ws_row))
    }

    private func draw() {
        let (columns, rows) = terminalSize()
        let width = columns - 4
        let report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices)

        var lines: [String] = [""]
        let tabs = selections.map { item -> String in
            let label: String
            switch item {
            case .all: label = "All"
            case let .bucket(bucket):
                label = paint.fg(Paint.color(for: bucket, in: snapshot.buckets), "●") + " " + bucket.title
            }
            return item == selection ? paint.reverse(" \(label) ") : " \(label) "
        }
        lines.append(paint.bold("CSwap stats") + "   " + tabs.joined(separator: paint.dim("·")))
        lines.append("")
        let pages = Page.allCases.map { $0 == page ? paint.reverse(" \($0.title) ") : " \($0.title) " }.joined(separator: " ")
        let ranges = StatsRange.allCases.map { $0 == range ? paint.fg(Paint.accent, paint.bold($0.shortTitle)) : paint.dim($0.shortTitle) }
            .joined(separator: paint.dim(" · "))
        lines.append(pad(pages, max(0, width - visibleWidth(ranges))) + ranges)
        lines.append("")

        if snapshot.isEmpty {
            lines.append(paint.dim("No Claude Code usage found yet."))
        } else {
            switch page {
            case .overview:
                lines += StatsText.heatmap(report.heatmap, width: width, paint: paint)
                lines.append("")
                lines += StatsText.overview(report, paint: paint)
            case .daily:
                lines += StatsText.daily(report, buckets: snapshot.buckets, width: width, height: max(6, min(18, rows - 14)), paint: paint)
            case .models:
                lines += StatsText.models(report, paint: paint, width: width)
            case .accounts:
                lines += StatsText.accounts(report, buckets: snapshot.buckets, removed: snapshot.removedSeats, paint: paint, width: width)
                lines.append("")
                lines.append(paint.dim(StatsText.dedupeNote))
            }
        }

        let hint = status ?? "←/→ account · tab page · 1 2 3 range · r refresh · q quit"
        while lines.count < rows - 2 { lines.append("") }
        if lines.count > rows - 2 { lines = Array(lines.prefix(max(0, rows - 2))) }
        lines.append(paint.dim(hint))

        var frame = "\u{1B}[H"
        for line in lines { frame += "  " + line + "\u{1B}[K\r\n" }
        frame += "\u{1B}[J"
        FileHandle.standardOutput.write(Data(frame.utf8))
    }

    // MARK: Terminal

    private func enterRawMode() {
        tcgetattr(STDIN_FILENO, &original)
        var raw = original
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 0
            cc[Int(VTIME)] = 2
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        FileHandle.standardOutput.write(Data("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l".utf8))
    }

    private func leaveRawMode() {
        FileHandle.standardOutput.write(Data("\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l".utf8))
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    }

    enum Key {
        case left, right, tab, backTab, quit, refresh, resize, other
        case range(StatsRange)
    }

    private func readByte() -> UInt8? {
        var byte: UInt8 = 0
        return read(STDIN_FILENO, &byte, 1) == 1 ? byte : nil
    }

    /// Blocks until a key arrives; returns `.resize` when the window size
    /// changed in the meantime.
    private func readKey() -> Key? {
        let size = terminalSize()
        while true {
            if let byte = readByte() {
                switch byte {
                case UInt8(ascii: "q"), UInt8(ascii: "Q"), 3, 4: return .quit
                case UInt8(ascii: "h"): return .left
                case UInt8(ascii: "l"): return .right
                case 9: return .tab
                case UInt8(ascii: "1"): return .range(.week)
                case UInt8(ascii: "2"): return .range(.month)
                case UInt8(ascii: "3"): return .range(.all)
                case UInt8(ascii: "r"): return .refresh
                case 27:
                    guard let next = readByte() else { return .quit }
                    guard next == UInt8(ascii: "["), let code = readByte() else { return .other }
                    switch code {
                    case UInt8(ascii: "D"): return .left
                    case UInt8(ascii: "C"): return .right
                    case UInt8(ascii: "Z"): return .backTab
                    default: return .other
                    }
                default: return .other
                }
            }
            if terminalSize() != size { return .resize }
        }
    }
}
