import CSwapKit
import Foundation

enum SettingsView {
    private struct Entry {
        var row: SettingRow?
        var line: StyledLine
    }

    static func draw(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        let entries = self.entries(state, width: rect.width)
        let selected = entries.firstIndex { $0.row == state.selectedSetting } ?? 0
        let window = listWindow(count: entries.count, selected: selected, visible: rect.height - 3)
        for (offset, entry) in entries[window].enumerated() {
            let isSelected = entry.row != nil && entry.row == state.selectedSetting
            if isSelected { canvas.put("›", x: rect.x, y: rect.y + offset, style: .active) }
            canvas.put(entry.line, x: rect.x + (entry.row == nil ? 0 : 2), y: rect.y + offset, limit: rect.width - 2)
        }
        for (offset, line) in wrapped(note(state), width: rect.width).prefix(2).enumerated() {
            canvas.put(line, x: rect.x, y: rect.maxY - 2 + offset, style: .dim)
        }
    }

    private static func entries(_ state: DashboardState, width: Int) -> [Entry] {
        func title(_ text: String) -> Entry { Entry(row: nil, line: [Span(text, .bold)]) }
        let gap = Entry(row: nil, line: [])
        func setting(_ row: SettingRow, _ name: String, _ value: Span) -> Entry {
            Entry(row: row, line: [Span(TextWidth.pad(name, to: 34)), value])
        }
        func toggle(_ isOn: Bool) -> Span { isOn ? Span("● on", .active) : Span("○ off") }

        var entries = [
            title("Limits"),
            setting(.switchAtLimit, "Switch at the limit", toggle(state.settings.switchesAtLimit)),
            setting(.threshold, "Full from", Span(CSwapCLI.percent(state.policy.threshold))),
            setting(.model, "Model that matters", Span(state.policy.model.map(TextWidth.printable) ?? "none")),
            setting(.limitHook, "Notice sessions that stop", toggle(state.isLimitHookInstalled)),
            gap,
            title("Folders"),
        ]
        let nameWidth = max(10, (state.bindings.map { TextWidth.of($0.slug) }.max() ?? 0) + 2)
        for binding in state.bindings {
            let isKnown = !state.isLoaded || state.account(binding.slug) != nil
            let path = TextWidth.truncateStart(TextWidth.printable(CSwapCLI.abbreviate(binding.path)), to: width - nameWidth - 22)
            entries.append(Entry(row: .folder(binding.path), line: [
                Span(TextWidth.pad(binding.slug, to: nameWidth)), Span(path),
                isKnown ? Span("") : Span("  ! no such account", .attention),
            ]))
        }
        entries.append(Entry(row: .addFolder, line: [Span("+ Bind a folder", .figure)]))
        entries += [gap, title("Setup")]
        entries += state.checks.map { check in
            Entry(row: .check(check.name), line: [
                check.passed ? Span("✓ ", .active) : Span("! ", .attention),
                Span(TextWidth.pad(check.name, to: 14)), Span(check.detail, check.passed ? .dim : .plain),
            ])
        }
        return entries
    }

    private static func note(_ state: DashboardState) -> String {
        switch state.selectedSetting {
        case .switchAtLimit:
            return "New sessions move to the account with the most room while your default is full, and come back afterwards. The menu bar app does this while it runs."
        case .threshold:
            return "An account counts as full once a limit reaches this percentage."
        case .model:
            return "The 5-hour and weekly limits always count. Pick a model to count its own weekly limit as well."
        case .limitHook:
            return "Adds a hook to Claude Code's settings. A session that stops at a limit then appears first under Sessions. Nothing moves on its own."
        case let .folder(path):
            return "Plain `claude` in \(TextWidth.printable(CSwapCLI.abbreviate(path))) and below starts this account. `cswap <account>` still starts any other."
        case .addFolder:
            return "Give a folder its own account. The closest folder counts; everything else uses the default."
        case let .check(name):
            guard let check = state.checks.first(where: { $0.name == name }) else { return "" }
            return check.fix.map { $0 + "." } ?? "In order. Enter runs setup again, which is safe to repeat."
        }
    }
}
