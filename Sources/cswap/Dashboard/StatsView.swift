import CSwapKit
import Foundation

enum StatsView {
    static func draw(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        let stats = state.stats
        let selections = stats.selections
        let index = selections.firstIndex(of: stats.selection) ?? 0
        var picker: StyledLine = [Span("‹ ", .dim), Span(stats.selection.title, .bold), Span(" ›", .dim)]
        if selections.count > 1 { picker.append(Span("  \(index + 1) of \(selections.count)", .dim)) }
        canvas.put(picker, x: rect.x, y: rect.y, limit: rect.width / 2)
        let options = tabs(StatsState.Page.allCases.map { ($0.title, $0 == stats.page) })
        canvas.put(options, x: rect.maxX - options.width, y: rect.y)

        let (header, content) = rect.split(top: 2)
        guard let snapshot = stats.snapshot, let figures = stats.figures else {
            let text = "Reading Claude Code's transcripts. The first time takes a while; the other tabs keep working."
            canvas.put(text, x: rect.x, y: content.y, style: .dim, limit: rect.width)
            return
        }
        guard !snapshot.isEmpty else {
            canvas.put("No Claude Code usage found yet.", x: rect.x, y: content.y, style: .dim)
            return
        }
        var status = "\(stats.range.title), read \(ShortTime.ago(snapshot.updatedAt))"
        if stats.isReading { status = "\(stats.range.title), reading new transcripts…" }
        canvas.put(status, x: rect.x, y: header.y + 1, style: .dim)

        let lines = Self.lines(stats.page, figures, width: rect.width, height: content.height)
        let offset = min(stats.scroll, maxScroll(lines: lines.count, height: content.height))
        for (row, line) in lines.dropFirst(offset).prefix(content.height).enumerated() {
            canvas.put(line, x: rect.x, y: content.y + row, limit: rect.width)
        }
        if lines.count > content.height {
            let left = lines.count - content.height - offset
            let hint = left > 0 ? "↓ \(left) more" : "↑ top"
            canvas.put(hint, x: rect.maxX - TextWidth.of(hint), y: header.y + 1, style: .dim)
        }
    }

    static func maxScroll(_ state: DashboardState, columns: Int, rows: Int) -> Int {
        guard let figures = state.stats.figures else { return 0 }
        let height = rows - 6
        return maxScroll(lines: lines(state.stats.page, figures, width: columns - 2, height: height).count, height: height)
    }

    private static func maxScroll(lines: Int, height: Int) -> Int { max(0, lines - height) }

    private static func lines(_ page: StatsState.Page, _ figures: StatsFigures, width: Int, height: Int) -> [StyledLine] {
        switch page {
        case .overview:
            return StatsText.overview(figures) + [[]] + StatsText.heatmap(figures.freshByDay, width: width)
        case .daily:
            return StatsText.daily(figures, width: width, height: max(6, min(20, height - 4)))
        case .models:
            return StatsText.models(figures, width: width) + notes(StatsText.freshNote, width: width)
        case .accounts:
            return StatsText.accounts(figures, width: width) + notes(StatsText.freshNote + " " + StatsText.dedupeNote, width: width)
        }
    }

    private static func notes(_ text: String, width: Int) -> [StyledLine] {
        [[]] + wrapped(text, width: min(width, 100)).map { [Span($0, .dim)] }
    }

    private static func tabs(_ options: [(String, Bool)]) -> StyledLine {
        Array(options.map { [Span($0.0, $0.1 ? TextStyle(bold: true, reverse: true) : .dim)] }.joined(separator: [Span("  ")]))
    }
}
