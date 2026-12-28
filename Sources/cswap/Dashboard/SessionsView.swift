import CSwapKit
import Foundation

enum SessionsView {
    private static let detailHeight = 6

    static func draw(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        let rows = state.sessionRows
        guard let current = state.currentSession else {
            let text = !state.isLoaded ? "Reading sessions…"
                : state.filter.text.isEmpty ? "No Claude Code session is running. Start one from Accounts."
                : "No session matches the filter."
            canvas.put(text, x: rect.x, y: rect.y + 1, style: .dim)
            return
        }
        let index = rows.firstIndex(of: current) ?? 0
        let window = listWindow(count: rows.count, selected: index, visible: min(rows.count, rect.height - 2 - detailHeight))
        let nameWidth = max(14, min(rect.width / 3, 36))
        let accountWidth = max(9, min(20, (rows.map { TextWidth.of($0.session.seatSlug) }.max() ?? 0) + 2))
        let folderWidth = rect.width - 2 - nameWidth - 2 - accountWidth - 12 - 10

        canvas.put(
            "  " + TextWidth.pad("Session", to: nameWidth + 2) + TextWidth.pad("Account", to: accountWidth)
                + TextWidth.pad("State", to: 12) + TextWidth.pad("Folder", to: folderWidth) + TextWidth.pad("Started", to: 10, right: true),
            x: rect.x, y: rect.y, style: .dim
        )
        for (offset, row) in rows[window].enumerated() {
            let isSelected = row.id == current.id
            let title = TextWidth.truncate(row.title, to: nameWidth)
            let folder = row.session.cwd.map { TextWidth.truncateStart(TextWidth.printable(CSwapCLI.abbreviate($0)), to: folderWidth - 2) } ?? ""
            let started = row.session.startedAt.map { ShortTime.ago(Date(timeIntervalSince1970: $0 / 1000)) } ?? ""
            let line: StyledLine = [
                Span(isSelected ? "› " : "  ", .active),
                Span(title, isSelected ? TextStyle(bold: true, reverse: true) : .plain),
                Span(String(repeating: " ", count: nameWidth + 2 - TextWidth.of(title))),
                Span(TextWidth.pad(TextWidth.truncate(row.session.seatSlug, to: accountWidth - 1), to: accountWidth)),
                stateLabel(row),
                Span(TextWidth.pad(folder, to: folderWidth), .dim),
                Span(TextWidth.pad(started, to: 10, right: true), .dim),
            ]
            canvas.put(line, x: rect.x, y: rect.y + 1 + offset, limit: rect.width)
        }

        let top = rect.y + 1 + window.count + 1
        let position = window.count < rows.count ? "\(index + 1) of \(rows.count)" : nil
        SectionRule.draw(current.title, note: position, on: &canvas, x: rect.x, y: top, width: rect.width)
        for (offset, line) in detail(of: current, state, width: rect.width).prefix(max(0, rect.maxY - top - 1)).enumerated() {
            canvas.put(line, x: rect.x, y: top + 1 + offset, limit: rect.width)
        }
    }

    private static func stateLabel(_ row: SessionRow) -> Span {
        if row.limit != nil { return Span(TextWidth.pad("✗ at limit", to: 12), .failure) }
        if row.session.isBusy { return Span(TextWidth.pad("▶ busy", to: 12), .active) }
        return Span(TextWidth.pad("· " + TextWidth.truncate(TextWidth.printable(row.session.status ?? "open"), to: 9), to: 12), .dim)
    }

    private static func detail(of row: SessionRow, _ state: DashboardState, width: Int) -> [StyledLine] {
        let source = state.account(row.session.seatSlug)
        var lines: [StyledLine] = []
        if let folder = row.session.cwd {
            lines.append([Span("Folder   ", .dim), Span(TextWidth.truncateStart(TextWidth.printable(CSwapCLI.abbreviate(folder)), to: width - 9))])
        }
        lines.append([Span("Process  ", .dim), Span("\(row.session.pid)")])
        if let limit = row.limit {
            let reset = source.flatMap(state.fullLimit).flatMap { ShortTime.remaining(until: $0.resetsAt) }
            lines.append([
                Span("✗ ", .failure),
                Span("Stopped at the limit of \(limit.slug) \(ShortTime.ago(limit.date))." + (reset.map { " Room again in \($0)." } ?? "")),
            ])
            if let best = state.bestAccount(otherThan: source), let room = state.room(of: best) {
                lines.append([Span("  Press "), Span("c", .bold), Span(" to continue it in \(best.id), which has \(Int(room.rounded()))% left.")])
            } else {
                lines.append([Span("! ", .attention), Span("No other account has room right now.")])
            }
        } else if row.session.isBusy {
            lines.append([Span("▶ ", .active), Span("A reply is running. Moving the session stops it.")])
        }
        return lines
    }
}
