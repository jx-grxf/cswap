import CSwapKit
import Foundation

/// Draws a whole frame: header, the open tab, footer and the dialog on top.
enum DashboardFrame {
    static let minimum = (columns: 80, rows: 24)

    static func draw(_ state: DashboardState, columns: Int, rows: Int) -> Canvas {
        var canvas = Canvas(width: columns, height: rows)
        guard columns >= minimum.columns, rows >= minimum.rows else {
            drawTooSmall(on: &canvas)
            return canvas
        }
        let (header, rest) = canvas.bounds.split(top: 2)
        let (body, footer) = rest.split(top: rest.height - 2)
        drawHeader(state, on: &canvas, in: header)
        let content = Rect(x: 1, y: body.y, width: body.width - 2, height: body.height)
        switch state.tab {
        case .accounts: AccountsView.draw(state, on: &canvas, in: content)
        case .sessions: SessionsView.draw(state, on: &canvas, in: content)
        case .stats: StatsView.draw(state, on: &canvas, in: content)
        case .settings: SettingsView.draw(state, on: &canvas, in: content)
        }
        drawFooter(state, on: &canvas, in: footer)
        if let dialog = state.dialog { DialogView.draw(dialog, on: &canvas) }
        return canvas
    }

    private static func drawTooSmall(on canvas: inout Canvas) {
        let text = "CSwap needs a window of at least \(minimum.columns)x\(minimum.rows). This one is \(canvas.width)x\(canvas.height). Make it larger, or press q to quit."
        let lines = wrapped(text, width: max(1, canvas.width - 2))
        let top = max(0, (canvas.height - lines.count) / 2)
        for (index, line) in lines.enumerated() {
            canvas.put(line, x: max(0, (canvas.width - TextWidth.of(line)) / 2), y: top + index)
        }
    }

    private static func drawHeader(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        var x = canvas.put("CSwap", x: 1, y: rect.y, style: .bold) + 2
        for tab in DashboardState.Tab.allCases {
            let label = " \(tab.rawValue + 1) \(tab.title) "
            x = canvas.put(label, x: x, y: rect.y, style: tab == state.tab ? TextStyle(bold: true, reverse: true) : .plain) + 1
        }
        let stopped = state.sessionRows.filter { $0.limit != nil }.count
        let status: Span
        if stopped > 0 {
            status = Span("✗ \(stopped) at a limit", .failure)
        } else if state.isCheckingLimits {
            status = Span("checking limits…", .dim)
        } else if let newest = state.usage.values.map(\.fetchedAt).max() {
            status = Span("limits from \(ShortTime.ago(newest))", .dim)
        } else {
            status = Span("")
        }
        let width = TextWidth.of(status.text)
        if rect.maxX - width - 1 > x { canvas.put([status], x: rect.maxX - width - 1, y: rect.y) }
        canvas.fill(Rect(x: 0, y: rect.y + 1, width: rect.width, height: 1), with: "─", style: .dim)
    }

    private static func drawFooter(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        if state.isFiltering {
            let end = canvas.put([Span("/", .figure), Span(state.filter.text)], x: 1, y: rect.y, limit: rect.width - 3)
            canvas.put(" ", x: end, y: rect.y, style: .reverse)
        } else if let activity = state.activity {
            canvas.put([Span(activity + "…", .dim)], x: 1, y: rect.y)
        } else if let message = state.message {
            canvas.put([Span(message.symbol + " ", message.style), Span(message.text)], x: 1, y: rect.y, limit: rect.width - 2)
        } else if !state.filter.text.isEmpty, state.tab == .accounts || state.tab == .sessions {
            canvas.put([Span("Filter: ", .dim), Span(state.filter.text), Span("  Esc clears it", .dim)], x: 1, y: rect.y, limit: rect.width - 2)
        }

        let end = state.isFiltering ? [("Enter", "keep"), ("Esc", "clear")] : [("?", "help"), ("q", "quit")]
        let endLine = hints(end)
        let endX = rect.maxX - 1 - endLine.width
        canvas.put(endLine, x: endX, y: rect.y + 1)
        guard !state.isFiltering else { return }
        var x = 1
        for hint in keys(for: state) {
            let line = hints([hint])
            guard x + line.width + 2 <= endX else { break }
            x = canvas.put(line, x: x, y: rect.y + 1) + 2
        }
    }

    private static func hints(_ hints: [(String, String)]) -> StyledLine {
        hints.enumerated().flatMap { index, hint in
            [Span((index > 0 ? "  " : "") + hint.0, .bold), Span(" " + hint.1, .dim)]
        }
    }

    /// Most useful first; what doesn't fit is only in the help.
    private static func keys(for state: DashboardState) -> [(String, String)] {
        switch state.tab {
        case .accounts:
            let filter = state.accounts.count >= 8 ? [("/", "filter")] : []
            guard let account = state.currentAccount else { return [("a", "add")] + filter }
            let first = account.isLoggedIn ? [("Enter", "start"), ("d", "default")] : [("Enter", "log in")]
            return first + [("b", "best")] + filter + [("a", "add"), ("i", "log in"), ("o", "Desktop"), ("x", "remove"), ("r", "refresh")]
        case .sessions:
            guard let row = state.currentSession else { return [("Tab", "next tab")] }
            let first = row.limit == nil ? [("Enter", "move to another account")]
                : [("c", "continue in the best account"), ("Enter", "choose"), ("x", "dismiss")]
            return first + [("/", "filter"), ("r", "refresh")]
        case .stats:
            return [("←→", "account"), ("p", "page"), ("t", "range"), ("↑↓", "scroll"), ("r", "refresh")]
        case .settings:
            switch state.selectedSetting {
            case .switchAtLimit, .limitHook: return [("Space", "turn on or off")]
            case .threshold: return [("←→", "change"), ("Enter", "type a value")]
            case .model: return [("←→", "choose")]
            case .folder: return [("Enter", "change account"), ("x", "remove")]
            case .addFolder: return [("Enter", "bind a folder")]
            case .check: return [("Enter", "run setup")]
            }
        }
    }
}

/// Which part of a list is on screen, with the selection near the middle.
func listWindow(count: Int, selected: Int, visible: Int) -> Range<Int> {
    guard count > visible, visible > 0 else { return 0..<min(count, max(0, visible)) }
    let start = max(0, min(selected - visible / 2, count - visible))
    return start..<(start + visible)
}

enum LimitBar {
    static func style(_ window: UsageWindow) -> TextStyle {
        window.currentUtilization >= 90 ? .failure : window.currentUtilization >= 70 ? .attention : .figure
    }

    static func line(_ window: UsageWindow, width: Int) -> StyledLine {
        let used = window.currentUtilization
        let filled = max(used >= 1 ? 1 : 0, Int((window.fraction * Double(width)).rounded(.down)))
        return [
            Span(String(repeating: "━", count: filled), style(window)),
            Span(String(repeating: "─", count: width - filled), .dim),
            Span(TextWidth.pad("\(Int(used.rounded()))%", to: 5, right: true), used >= 90 ? .failure : .plain),
        ]
    }
}
