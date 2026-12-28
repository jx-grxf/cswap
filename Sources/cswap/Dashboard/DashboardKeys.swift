import CSwapKit
import Foundation

/// What each key does.
extension Dashboard {
    func handle(_ key: Key) {
        guard outcome == nil else { return }
        switch key {
        case .control("c"), .control("d"):
            outcome = .quit
            return
        case .control("z"):
            terminal.stop()
            redraw()
            return
        case .control("l"):
            redraw()
            return
        default: break
        }
        let size = terminal.size
        guard size.columns >= DashboardFrame.minimum.columns, size.rows >= DashboardFrame.minimum.rows else {
            // Nothing is visible that a key could act on.
            if key == .character("q") { outcome = .quit }
            return
        }
        if let dialog = state.dialog { return handle(key, in: dialog) }
        if state.isFiltering { return handleFilter(key) }
        if handleGlobal(key) { return }
        switch state.tab {
        case .accounts: handleAccounts(key)
        case .sessions: handleSessions(key)
        case .stats: handleStats(key)
        case .settings: handleSettings(key)
        }
    }

    private func handleGlobal(_ key: Key) -> Bool {
        let tabs = DashboardState.Tab.allCases
        switch key {
        case .character("q"): outcome = .quit
        case .character("?"): state.dialog = .help
        case .tab: open(tabs[(state.tab.rawValue + 1) % tabs.count])
        case .backTab: open(tabs[(state.tab.rawValue + tabs.count - 1) % tabs.count])
        case .character("1"), .character("2"), .character("3"), .character("4"):
            guard case let .character(digit) = key, let number = digit.wholeNumberValue else { return false }
            open(tabs[number - 1])
        case .left, .right, .character("h"), .character("l"):
            // Stats and Settings use these for their values.
            guard state.tab == .accounts || state.tab == .sessions else { return false }
            let step = key == .left || key == .character("h") ? tabs.count - 1 : 1
            open(tabs[(state.tab.rawValue + step) % tabs.count])
        case .character("/"):
            guard state.tab == .accounts || state.tab == .sessions else { return false }
            state.isFiltering = true
        case .escape: state.filter.text = ""
        default: return false
        }
        return true
    }

    private func open(_ tab: DashboardState.Tab) {
        state.tab = tab
        if tab == .stats { openStats() }
        if tab == .settings { loadChecks() }
    }

    private func handleFilter(_ key: Key) {
        switch key {
        case .enter: state.isFiltering = false
        case .escape:
            state.isFiltering = false
            state.filter.text = ""
        case .up, .down:
            state.isFiltering = false
            handle(key)
        default: _ = state.filter.handle(key)
        }
    }

    /// The new position for a movement key, nil for any other key.
    private func moved(_ key: Key, from index: Int, count: Int) -> Int? {
        let page = max(1, terminal.size.rows / 2)
        let target: Int
        switch key {
        case .up, .character("k"): target = index - 1
        case .down, .character("j"): target = index + 1
        case .pageUp, .control("u"): target = index - page
        case .pageDown, .control("f"): target = index + page
        case .home, .character("g"): target = 0
        case .end, .character("G"): target = count - 1
        default: return nil
        }
        return max(0, min(count - 1, target))
    }

    // MARK: - Accounts

    private func handleAccounts(_ key: Key) {
        let visible = state.visibleAccounts
        let current = state.currentAccount
        if let index = moved(key, from: visible.firstIndex { $0.id == current?.id } ?? 0, count: visible.count) {
            if visible.indices.contains(index) { state.selectedAccount = visible[index].id }
            return
        }
        switch key {
        case .character("a"): state.dialog = .input(.init(
            title: "Add an account", lines: ["Pick a short name, for example work. The login screen opens next."],
            label: "Name", action: "continue", purpose: .accountName
        ))
        case .character("b"): makeBestDefault()
        case .character("r"): refreshEverything()
        default: break
        }
        guard let current else { return }
        switch key {
        case .enter: start(current)
        case .character("d"): makeDefault(current)
        case .character("i"): askForLogin(current)
        case .character("o"): openDesktop(current)
        case .character("x"), .delete: askForRemoval(current)
        default: break
        }
    }

    private func refreshEverything() {
        loadAccounts()
        refreshUsage(force: true)
    }

    // MARK: - Sessions

    private func handleSessions(_ key: Key) {
        let rows = state.sessionRows
        if key == .character("r") { return refreshEverything() }
        guard let current = state.currentSession else { return }
        if let index = moved(key, from: rows.firstIndex(of: current) ?? 0, count: rows.count) {
            state.selectedSession = rows[index].id
            return
        }
        switch key {
        case .enter, .character("m"): askForTarget(current)
        case .character("c") where current.limit != nil: continueInBest(current)
        case .character("x") where current.limit != nil: dismiss(current)
        default: break
        }
    }

    // MARK: - Stats

    private func handleStats(_ key: Key) {
        let selections = state.stats.selections
        let index = selections.firstIndex(of: state.stats.selection) ?? 0
        let size = terminal.size
        switch key {
        case .left, .character("h"): state.stats.selection = selections[(index + selections.count - 1) % selections.count]
        case .right, .character("l"): state.stats.selection = selections[(index + 1) % selections.count]
        case .character("t"):
            let ranges = StatsRange.allCases
            state.stats.range = ranges[((ranges.firstIndex(of: state.stats.range) ?? 0) + 1) % ranges.count]
        case .character("p"): turnPage(1)
        case .character("P"): turnPage(StatsState.Page.allCases.count - 1)
        case .character("r"): return readStats()
        default:
            let count = StatsView.maxScroll(state, columns: size.columns, rows: size.rows) + 1
            if let scroll = moved(key, from: min(state.stats.scroll, count - 1), count: count) { state.stats.scroll = scroll }
            return
        }
        state.stats.scroll = 0
        updateFigures()
    }

    private func turnPage(_ step: Int) {
        let pages = StatsState.Page.allCases
        state.stats.page = pages[(state.stats.page.rawValue + step) % pages.count]
    }

    // MARK: - Settings

    private func handleSettings(_ key: Key) {
        let rows = state.settingRows
        let index = rows.firstIndex(of: state.selectedSetting) ?? 0
        if let index = moved(key, from: index, count: rows.count) {
            state.selectedSetting = rows[index]
            return
        }
        let step: Int
        switch key {
        case .left, .character("h"), .character("-"): step = -1
        case .right, .character("l"), .character("+"): step = 1
        case .enter, .character(" "): step = 0
        case .character("x"), .delete:
            if case let .folder(path) = state.selectedSetting { unbind(path) }
            return
        case .character("r"): return loadChecks()
        default: return
        }
        switch state.selectedSetting {
        case .switchAtLimit: updateSettings { $0.switchesAtLimit.toggle() }
        case .threshold where step == 0:
            state.dialog = .input(.init(
                title: "Full from", lines: ["An account counts as full once a limit reaches this percentage, from 50 to 100."],
                label: "Percent", field: TextField(text: String(Int(state.policy.threshold))), action: "save", purpose: .threshold
            ))
        case .threshold:
            let bounds = CSwapCLI.thresholds
            updateSettings { $0.limits.threshold = max(bounds.lowerBound, min(bounds.upperBound, $0.limits.threshold + Double(step))) }
        case .model: chooseModel(step == 0 ? 1 : step)
        case .limitHook: toggleLimitHook()
        case let .folder(path): if step == 0 { askForFolderAccount(path) }
        case .addFolder:
            guard step == 0 else { return }
            state.dialog = .input(.init(
                title: "Bind a folder", lines: ["Plain `claude` in this folder and below starts the account you pick next."],
                label: "Folder", field: TextField(text: state.folder), action: "continue", purpose: .folder
            ))
        case .check:
            guard step == 0 else { return }
            state.dialog = .confirm(.init(
                title: "Run setup",
                lines: ["Links the cswap command, adds one line to your shell's startup file and installs /swap. Safe to repeat."],
                action: "run setup", purpose: .setup
            ))
        }
    }

    // MARK: - Dialogs

    private func handle(_ key: Key, in dialog: Dialog) {
        if key == .escape {
            state.dialog = nil
            return
        }
        switch dialog {
        case .help:
            if [.enter, .character("?"), .character("q"), .character(" ")].contains(key) { state.dialog = nil }
        case let .confirm(confirmation):
            switch key {
            case .character("y"), .character("Y"):
                state.dialog = nil
                confirmed(confirmation.purpose)
            case .character("n"), .character("N"), .character("q"): state.dialog = nil
            default: break
            }
        case var .pick(picker):
            if let index = moved(key, from: picker.index, count: picker.items.count) {
                picker.index = index
                state.dialog = .pick(picker)
            } else if key == .enter, picker.items.indices.contains(picker.index) {
                state.dialog = nil
                picked(picker.items[picker.index].id, for: picker.purpose)
            } else if key == .character("q") {
                state.dialog = nil
            }
        case var .input(input):
            if key == .enter {
                input.problem = entered(input.field.text.trimmingCharacters(in: .whitespaces), for: input.purpose)
                if input.problem != nil { state.dialog = .input(input) }
            } else if input.field.handle(key) {
                input.problem = problem(input.field.text, for: input.purpose)
                state.dialog = .input(input)
            }
        }
    }

    /// Checked while typing; an empty field is not a mistake yet.
    private func problem(_ text: String, for purpose: Dialog.Input.Purpose) -> String? {
        guard case .accountName = purpose, !text.isEmpty else { return nil }
        return store.nameProblem(text)
    }
}
