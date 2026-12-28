/// The box drawn over the open tab.
enum DialogView {
    static func draw(_ dialog: Dialog, on canvas: inout Canvas) {
        switch dialog {
        case .help:
            box("Keys", helpLines, footer: [("Esc", "close")], on: &canvas, width: 76)
        case let .confirm(confirmation):
            let width = 64
            box(
                confirmation.title, paragraphs(confirmation.lines, warnings: confirmation.warnings, width: width - 4),
                footer: [("y", confirmation.action), ("Esc", "cancel")], on: &canvas, width: width
            )
        case let .input(input):
            let width = 64
            let label = input.label + ": "
            let room = width - 4 - TextWidth.of(label) - 1
            let shown = TextWidth.truncateStart(input.field.text, to: room)
            var lines = paragraphs(input.lines, warnings: input.warnings, width: width - 4)
            if !lines.isEmpty { lines.append([]) }
            lines.append([Span(label, .dim), Span(shown), Span(" ", .reverse)])
            let problems = input.problem.map { wrapped($0, width: width - 6) } ?? [""]
            for (index, text) in problems.enumerated() {
                lines.append(input.problem == nil ? [] : [Span(index == 0 ? "! " : "  ", .attention), Span(text)])
            }
            box(input.title, lines, footer: [("Enter", input.action), ("Esc", "cancel")], on: &canvas, width: width)
        case let .pick(picker):
            drawPicker(picker, on: &canvas)
        }
    }

    private static func drawPicker(_ picker: Dialog.Picker, on canvas: inout Canvas) {
        let width = 64
        let note = picker.note.map { wrapped($0, width: width - 4) } ?? []
        let visible = min(picker.items.count, canvas.height - 8 - note.count)
        let window = listWindow(count: picker.items.count, selected: picker.index, visible: visible)
        var lines = note.map { [Span($0, .dim)] }
        if !note.isEmpty { lines.append([]) }
        for index in window {
            let isSelected = index == picker.index
            lines.append([Span(isSelected ? "› " : "  ", .active)] + picker.items[index].line.enumerated().map { offset, span in
                isSelected && offset == 0 ? Span(span.text, TextStyle(bold: true)) : span
            })
        }
        let title = window.count < picker.items.count ? "\(picker.title) (\(picker.index + 1) of \(picker.items.count))" : picker.title
        box(title, lines, footer: [("Enter", picker.action), ("Esc", "cancel")], on: &canvas, width: width)
    }

    private static func paragraphs(_ texts: [String], warnings: [String], width: Int) -> [StyledLine] {
        var lines: [StyledLine] = texts.flatMap { wrapped($0, width: width) }.map { [Span($0)] }
        for warning in warnings {
            if !lines.isEmpty { lines.append([]) }
            for (index, text) in wrapped(warning, width: width - 2).enumerated() {
                lines.append([Span(index == 0 ? "! " : "  ", .attention), Span(text)])
            }
        }
        return lines
    }

    private static func box(_ title: String, _ lines: [StyledLine], footer: [(String, String)], on canvas: inout Canvas, width: Int) {
        let width = min(width, canvas.width)
        let lines = lines.prefix(canvas.height - 4)
        let height = lines.count + 4
        let rect = Rect(x: (canvas.width - width) / 2, y: max(0, (canvas.height - height) / 2), width: width, height: height)
        canvas.fill(rect)
        for y in [rect.y, rect.maxY - 1] { canvas.fill(Rect(x: rect.x, y: y, width: width, height: 1), with: "─", style: .dim) }
        for x in [rect.x, rect.maxX - 1] { canvas.fill(Rect(x: x, y: rect.y, width: 1, height: height), with: "│", style: .dim) }
        for (corner, x, y) in [("┌", rect.x, rect.y), ("┐", rect.maxX - 1, rect.y), ("└", rect.x, rect.maxY - 1), ("┘", rect.maxX - 1, rect.maxY - 1)] {
            canvas.put(corner, x: x, y: y, style: .dim)
        }
        canvas.put(" \(title) ", x: rect.x + 2, y: rect.y, style: .bold, limit: width - 4)
        for (index, line) in lines.enumerated() {
            canvas.put(line, x: rect.x + 2, y: rect.y + 1 + index, limit: width - 4)
        }
        var x = rect.x + 2
        for (key, label) in footer {
            x = canvas.put([Span(key, .bold), Span(" " + label, .dim)], x: x, y: rect.maxY - 2) + 3
        }
    }

    private static let helpLines: [StyledLine] = {
        func row(_ keys: String, _ text: String) -> StyledLine { [Span(TextWidth.pad(keys, to: 18), .bold), Span(text)] }
        return [
            row("1-4, Tab", "Switch tabs; ← → too, except in Stats and Settings"),
            row("↑ ↓ or j k", "Move, or scroll in Stats; g and G jump to the ends"),
            row("/", "Filter accounts and sessions; Esc clears it"),
            row("r", "Read limits, sessions or transcripts again"),
            row("Ctrl-Z, q", "Pause, quit"),
            [Span("Accounts", .dim)],
            row("Enter", "Start Claude Code in this folder and tab"),
            row("d, b", "Make it the default; make the one with most room it"),
            row("a, i, x", "Add an account, log it in, remove it"),
            row("o", "Open Claude Desktop with it"),
            [Span("Sessions", .dim)],
            row("Enter or m", "Move the session to an account you choose"),
            row("c, x", "Continue in the best account; dismiss the limit notice"),
            [Span("Stats", .dim)],
            row("← →, p, t", "Account, page, time range"),
            [Span("Settings", .dim)],
            row("Space, ← →", "Change; Enter types a value or opens a choice"),
        ]
    }()
}
