import CSwapKit
import Foundation

enum AccountsView {
    private static let detailHeight = 10

    static func draw(_ state: DashboardState, on canvas: inout Canvas, in rect: Rect) {
        let accounts = state.visibleAccounts
        guard let current = state.currentAccount else {
            canvas.put(state.isLoaded ? "No account matches the filter." : "Reading accounts…", x: rect.x, y: rect.y + 1, style: .dim)
            return
        }
        let detail = self.detail(of: current, state, width: rect.width)
        let room = rect.height - 1 - (accounts.count + detail.count + 2 <= rect.height - 1 ? detail.count + 1 : detailHeight + 1)
        let index = accounts.firstIndex(of: current) ?? 0
        let window = listWindow(count: accounts.count, selected: index, visible: min(accounts.count, room))
        let columns = Columns(accounts: accounts, state, width: rect.width)

        canvas.put(columns.header, x: rect.x, y: rect.y)
        for (offset, account) in accounts[window].enumerated() {
            canvas.put(columns.row(account, state, isSelected: account.id == current.id), x: rect.x, y: rect.y + 1 + offset, limit: rect.width)
        }

        let top = rect.y + 1 + window.count + 1
        let position = window.count < accounts.count ? "\(index + 1) of \(accounts.count)" : nil
        SectionRule.draw(current.id, note: position, on: &canvas, x: rect.x, y: top, width: rect.width)
        for (offset, line) in detail.prefix(max(0, rect.maxY - top - 1)).enumerated() {
            canvas.put(line, x: rect.x, y: top + 1 + offset, limit: rect.width)
        }
        if state.accounts.count == 1, state.isLoaded, top + detail.count + 2 < rect.maxY {
            canvas.put("Only the main account so far. Press a to add another one.", x: rect.x, y: top + detail.count + 2, style: .dim)
        }
    }

    private struct Columns {
        let name: Int
        private(set) var bar: Int

        /// Accounts logged in to a claude.ai account another one uses too.
        let shared: Set<String>

        init(accounts: [Account], _ state: DashboardState, width: Int) {
            shared = state.accountsSharingLogin
            let longest = accounts.map { TextWidth.of($0.id) }.max() ?? 0
            name = max(10, min(width >= 110 ? 32 : 16, longest))
            bar = 0
            let status = accounts.map { self.status($0, state).width }.max() ?? 0
            bar = max(4, min(18, (width - 2 - name - 2 - max(8, status)) / 2 - 14))
        }

        /// Bar, percentage, time until the reset and a gap.
        private var limit: Int { bar + 5 + 9 }

        var header: StyledLine {
            [Span("  " + TextWidth.pad("Account", to: name + 2) + TextWidth.pad("5 hours", to: limit) + TextWidth.pad("7 days", to: limit) + "Status", .dim)]
        }

        func row(_ account: Account, _ state: DashboardState, isSelected: Bool) -> StyledLine {
            var line: StyledLine = [Span(isSelected ? "› " : "  ", .active)]
            let shown = TextWidth.truncate(account.id, to: name)
            line.append(Span(shown, isSelected ? TextStyle(bold: true, reverse: true) : .plain))
            line.append(Span(String(repeating: " ", count: name + 2 - TextWidth.of(shown))))
            let usage = account.isLoggedIn ? state.usage[account.id] : nil
            for window in [usage?.fiveHour, usage?.sevenDay] {
                guard let window else {
                    line.append(Span(TextWidth.pad("–", to: limit), .dim))
                    continue
                }
                let reset = ShortTime.remaining(until: window.resetsAt).map { $0 == "now" ? "" : $0 } ?? ""
                line += LimitBar.line(window, width: bar) + [Span(TextWidth.pad(" " + reset, to: 9), .dim)]
            }
            return line + status(account, state)
        }

        private func status(_ account: Account, _ state: DashboardState) -> StyledLine {
            var parts: [Span] = []
            let isActive = account.id == state.activeSlug
            if account.id == state.preferredSlug {
                parts.append(Span((isActive ? "●" : "○") + " default", isActive ? .active : .plain))
            } else if isActive {
                parts.append(Span("● for now", .active))
            }
            if !account.isLoggedIn {
                parts.append(Span("! no login", .attention))
            } else if state.problems[account.id] == .unauthorized {
                parts.append(Span("! expired", .attention))
            } else if state.fullLimit(of: account) != nil {
                parts.append(Span("✗ full", .failure))
            } else if shared.contains(account.id) {
                parts.append(Span("! same login", .attention))
            }
            if !account.sessions.isEmpty { parts.append(Span("▶ \(account.sessions.count)")) }
            return Array(parts.map { [$0] }.joined(separator: [Span(" ")]))
        }
    }

    private static func detail(of account: Account, _ state: DashboardState, width: Int) -> [StyledLine] {
        var lines: [StyledLine] = []
        var identity: StyledLine = [Span(account.email.map(TextWidth.printable) ?? "Not logged in")]
        if let plan = account.planLabel { identity.append(Span("  \(plan)")) }
        if let organization = account.organizationName, organization != account.email {
            identity.append(Span("  \(TextWidth.printable(organization))", .dim))
        }
        lines.append(identity)

        let limits = state.limits(of: account)
        let labelWidth = max(9, (limits.map { TextWidth.of($0.label) }.max() ?? 0) + 2)
        for limit in limits.prefix(4) {
            let reset = limit.window.resetText ?? ""
            lines.append(
                [Span(TextWidth.pad(limit.label, to: labelWidth))] + LimitBar.line(limit.window, width: min(48, width - labelWidth - 30))
                    + [Span("  " + (limit.window.hasReset ? "starts again" : reset), .dim)]
            )
        }
        for notice in notices(for: account, state) {
            let text = wrapped(notice.text, width: width - 2)
            for (index, part) in text.enumerated() {
                lines.append([Span(index == 0 ? notice.symbol + " " : "  ", notice.style), Span(part, notice.isQuiet ? .dim : .plain)])
            }
        }
        if !account.sessions.isEmpty {
            let names = account.sessions.map { TextWidth.printable($0.title) + ($0.isBusy ? " (busy)" : "") }
            lines.append([Span("▶ "), Span(TextWidth.truncate("Running: " + names.joined(separator: ", "), to: width - 2))])
        }
        if account.desktop?.isRunning == true { lines.append([Span("  Claude Desktop is open", .dim)]) }
        return lines
    }

    private struct Notice {
        var symbol: String
        var text: String
        var style: TextStyle
        var isQuiet = false
    }

    private static func notices(for account: Account, _ state: DashboardState) -> [Notice] {
        guard state.isLoaded else { return [] }
        var notices: [Notice] = []
        let isActive = account.id == state.activeSlug
        if account.id == state.preferredSlug, !isActive, let active = state.activeSlug {
            notices.append(Notice(symbol: "○", text: "Your default. New sessions use \(active) until it has room again.", style: .plain))
        } else if isActive, account.id != state.preferredSlug, let preferred = state.preferredSlug {
            notices.append(Notice(symbol: "●", text: "New sessions start here for now, because \(preferred) is at its limit.", style: .active))
        } else if isActive {
            notices.append(Notice(symbol: "●", text: "New sessions start here.", style: .active))
        }
        guard account.isLoggedIn else {
            return notices + [Notice(symbol: "!", text: "This account has no login yet. Press i to log it in.", style: .attention)]
        }
        if let full = state.fullLimit(of: account) {
            let reset = ShortTime.remaining(until: full.resetsAt).map { " Room again in \($0)." } ?? ""
            let use = full.percent >= 100 ? "is used up" : "is at \(full.percent)%"
            notices.append(Notice(symbol: "✗", text: "The \(full.name) \(use).\(reset)", style: .failure))
        }
        let shared = state.sharedLogins(of: account)
        if !shared.isEmpty {
            let names = shared.prefix(3).map(\.id).joined(separator: ", ")
            notices.append(Notice(symbol: "!", text: "Same login as \(names), so they use the same limits. Press i to log in with another account.", style: .attention))
        }
        if account.desktopHasForeignLogin {
            notices.append(Notice(symbol: "!", text: "Its Claude Desktop window is logged in to another claude.ai account.", style: .attention))
        }
        let age = state.usage[account.id].map { "Limits from \(ShortTime.ago($0.fetchedAt)). " } ?? "No limits read yet. "
        switch state.problems[account.id] {
        case .unauthorized:
            notices.append(Notice(symbol: "!", text: "The login has expired. Press i to log in again.", style: .attention))
        case .idle:
            notices.append(Notice(symbol: "·", text: age + "They update the next time this account runs.", style: .dim, isQuiet: true))
        case .rateLimited:
            notices.append(Notice(symbol: "·", text: age + "Anthropic limits these checks; the next one follows later.", style: .dim, isQuiet: true))
        case .network:
            notices.append(Notice(symbol: "!", text: age + "Anthropic can't be reached; trying again.", style: .attention))
        case .notLoggedIn, nil:
            if state.usage[account.id] == nil, !state.isCheckingLimits {
                notices.append(Notice(symbol: "·", text: age.trimmingCharacters(in: .whitespaces), style: .dim, isQuiet: true))
            }
        }
        return notices
    }
}

enum SectionRule {
    static func draw(_ title: String, note: String? = nil, on canvas: inout Canvas, x: Int, y: Int, width: Int) {
        let note = note.map { " \($0)" } ?? ""
        let end = canvas.put(TextWidth.truncate(title, to: width - 4 - TextWidth.of(note)) + " ", x: x, y: y, style: .bold)
        let noteStart = x + width - TextWidth.of(note)
        canvas.fill(Rect(x: end, y: y, width: noteStart - end, height: 1), with: "─", style: .dim)
        canvas.put(note, x: noteStart, y: y, style: .dim)
    }
}
