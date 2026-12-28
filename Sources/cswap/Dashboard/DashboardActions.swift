import CSwapKit
import Foundation

/// What the dashboard changes. Quick writes happen at once; anything that may
/// wait on a lock, another process or the disk runs in the background.
extension Dashboard {
    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { warn(CSwapCLI.describe(error)) }
    }

    /// One change at a time; keys stay responsive meanwhile.
    private func perform<T: Sendable>(_ activity: String, _ work: @escaping @Sendable () throws -> T, then finish: @escaping @Sendable (Dashboard, T) -> Void) {
        guard state.activity == nil else { return warn("Wait for this to finish: \(state.activity ?? "")") }
        state.activity = activity
        background({ Result { try work() } }) { dashboard, result in
            dashboard.state.activity = nil
            switch result {
            case let .success(value): finish(dashboard, value)
            case let .failure(error): dashboard.warn(CSwapCLI.describe(error))
            }
        }
    }

    /// Leaves the full-screen view for something that talks to the user itself.
    private func onNormalScreen(_ body: () -> Void) {
        terminal.suspended {
            body()
            print(Style.dim("\nPress Return to go back to the dashboard."), terminator: "")
            fflush(stdout)
            _ = readLine()
        }
        redraw()
        loadAccounts()
        loadChecks()
    }

    // MARK: - Accounts

    func start(_ account: Account) {
        guard account.isLoggedIn else { return askForLogin(account) }
        outcome = .start(account.seat)
    }

    func makeDefault(_ account: Account) {
        guard account.isLoggedIn else { return warn("\(account.id) has no login yet. Press i to log it in.") }
        attempt {
            try store.setDefault(account.seat)
            (state.activeSlug, state.preferredSlug) = (account.id, account.id)
            say("New sessions use \(account.id). Running ones keep their account.")
        }
    }

    func makeBestDefault() {
        guard let best = state.bestAccount() else {
            return warn(state.usage.isEmpty ? "No account has usage data yet." : "Every account is at its limit, so the default stays.")
        }
        state.selectedAccount = best.id
        makeDefault(best)
    }

    func openDesktop(_ account: Account) {
        let store = store
        perform("Opening Claude Desktop for \(account.id)", { () throws -> (DesktopProfileStore.OpenResult, Bool) in
            let desktop = DesktopProfileStore(seats: store)
            let hadLogin = desktop.profile(for: account.seat)?.isLoggedIn == true
            return (try desktop.open(seat: account.seat), hadLogin)
        }) { dashboard, result in
            switch result.0 {
            case .activated: dashboard.say("Claude Desktop for \(account.id) is in front.")
            case .launched where result.1: dashboard.say("Opened Claude Desktop for \(account.id).")
            case .launched: dashboard.say("Opened Claude Desktop. Log in there as \(account.email ?? account.id).")
            }
            dashboard.loadAccounts()
        }
    }

    func askForLogin(_ account: Account) {
        var lines = ["Opens Claude Code's login screen for \(account.id) in this tab. The browser signs in whichever claude.ai account it has open."]
        if let email = account.email { lines.append("Logged in now as \(email).") }
        state.dialog = .confirm(.init(title: "Log in \(account.id)", lines: lines, action: "log in", purpose: .login(account.id)))
    }

    private func login(_ slug: String, email: String?) {
        guard let seat = store.seat(named: slug) else { return warn("No account named \(slug).") }
        onNormalScreen {
            if !CSwapCLI.loginFlow(seat, email: email) { print(Style.yellow("! ") + "The login didn't finish. \(slug) is still there; log it in later.") }
        }
        state.selectedAccount = slug
    }

    func askForRemoval(_ account: Account) {
        guard !account.seat.isMain else { return warn("The main account is your normal ~/.claude and can't be removed.") }
        let seat = account.seat
        perform("Checking \(seat.slug)", { CSwapCLI.removalWarnings(for: seat) }) { dashboard, warnings in
            let title = "Remove \(seat.slug)"
            let login = account.email.map { " and its login (\($0))" } ?? ""
            let lines = ["Deletes this account\(login). Shared memory, settings and transcripts stay."]
            dashboard.state.dialog = warnings.isEmpty
                ? .confirm(.init(title: title, lines: lines, action: "remove", purpose: .remove(seat.slug)))
                : .input(.init(
                    title: title, lines: lines, warnings: warnings, label: "Type \(seat.slug) to remove it",
                    action: "remove", purpose: .confirmRemoval(seat.slug)
                ))
        }
    }

    private func remove(_ slug: String) {
        let store = store
        perform("Removing \(slug)", {
            guard let seat = store.seat(named: slug) else { throw SeatStore.SeatError.notFound(slug) }
            try store.remove(seat)
            UsageCache.update(slug, nil)
        }) { dashboard, _ in
            let ids = dashboard.state.visibleAccounts.map(\.id)
            if let index = ids.firstIndex(of: slug) { dashboard.state.selectedAccount = index + 1 < ids.count ? ids[index + 1] : ids.dropLast().last }
            dashboard.state.accounts.removeAll { $0.id == slug }
            dashboard.say("Removed \(slug).")
            dashboard.loadAccounts()
        }
    }

    // MARK: - Sessions

    func askForTarget(_ row: SessionRow) {
        let source = state.account(row.session.seatSlug)
        let targets = state.moveTargets(from: source)
        guard !targets.isEmpty else { return warn("There is no other logged-in account to move it to.") }
        let best = state.bestAccount(otherThan: source)
        let nameWidth = min(28, (targets.map { TextWidth.of($0.id) }.max() ?? 0) + 2)
        let items = targets.map { account -> Dialog.Picker.Item in
            var line = [Span(TextWidth.pad(TextWidth.truncate(account.id, to: nameWidth - 1), to: nameWidth))]
            if state.fullLimit(of: account) != nil {
                line.append(Span("✗ full", .failure))
            } else if let room = state.room(of: account) {
                line.append(Span("\(Int(room.rounded()))% left", .figure))
            } else {
                line.append(Span("no limits read yet", .dim))
            }
            if account.id == best?.id { line.append(Span("  most room", .dim)) }
            return .init(id: account.id, line: line)
        }
        let busy = row.session.isBusy ? " The running reply stops." : ""
        state.dialog = .pick(.init(
            title: "Move \(TextWidth.truncate(row.title, to: 30))",
            note: "Ends the session and continues the same conversation with the other account, in its own tab where possible.\(busy)",
            items: items, action: "move", purpose: .move(sessionID: row.id)
        ))
    }

    func continueInBest(_ row: SessionRow) {
        guard let best = state.bestAccount(otherThan: state.account(row.session.seatSlug)) else {
            return warn("No other account has room right now.")
        }
        move(row, to: best.seat)
    }

    func dismiss(_ row: SessionRow) {
        attempt {
            try LimitEventStore(seats: store).dismiss(row.session.sessionId)
            state.limitEvents.removeAll { $0.sessionID == row.session.sessionId }
        }
    }

    private func move(_ row: SessionRow, to seat: Seat) {
        let store = store
        perform("Moving \(row.title) to \(seat.slug)", { () throws -> SessionMover.Handoff in
            let handoff = try SessionMover(store: store).move(row.session, to: seat, cliPath: CSwapCLI.stableCLIPath())
            if row.limit != nil { try? LimitEventStore(seats: store).dismiss(row.session.sessionId) }
            return handoff
        }) { dashboard, handoff in
            switch handoff {
            case .sameTab: dashboard.say("\(row.title) continues with \(seat.slug) in its own tab.")
            case .newWindow: dashboard.say("\(row.title) continues with \(seat.slug) in a new window.")
            }
        }
    }

    // MARK: - Settings

    func updateSettings(_ change: (inout CSwapSettings) -> Void) {
        attempt {
            try SettingsStore(seats: store).update(change)
            change(&state.settings)
        }
    }

    func chooseModel(_ step: Int) {
        let known = CSwapCLI.knownModels(state.usage)
        guard !known.isEmpty || state.policy.model != nil else { return warn("No account reports a limit for a single model yet.") }
        var options: [String?] = [nil] + known
        if let model = state.policy.model, !known.contains(model) { options.append(model) }
        let index = options.firstIndex(of: state.policy.model) ?? 0
        updateSettings { $0.limits.model = options[(index + step + options.count) % options.count] }
    }

    func toggleLimitHook() {
        let isOn = !state.isLimitHookInstalled
        perform("Changing Claude Code's settings", { try CSwapCLI.setLimitHook(isOn) }) { dashboard, _ in
            dashboard.state.isLimitHookInstalled = isOn
            dashboard.say(isOn ? "The hook is in place. Sessions started from now on use it." : "The hook is removed.")
        }
    }

    func askForFolderAccount(_ path: String) {
        let current = state.bindings.first { $0.path == path }?.slug
        let items = state.accounts.map { Dialog.Picker.Item(id: $0.id, line: [Span($0.id), Span($0.email.map { "  \($0)" } ?? "  not logged in", .dim)]) }
        guard !items.isEmpty else { return }
        state.dialog = .pick(.init(
            title: "Account for this folder", note: TextWidth.printable(CSwapCLI.abbreviate(path)), items: items,
            index: items.firstIndex { $0.id == current } ?? 0, action: "bind", purpose: .bind(path: path)
        ))
    }

    func unbind(_ path: String) {
        attempt {
            let bindings = FolderBindingStore(seats: store)
            try bindings.unbind(URL(fileURLWithPath: path))
            state.bindings = bindings.all()
            state.selectedSetting = state.bindings.first.map { .folder($0.path) } ?? .addFolder
            say("\(CSwapCLI.abbreviate(path)) uses the default again.")
        }
    }

    // MARK: - Answers

    func confirmed(_ purpose: Dialog.Confirmation.Purpose) {
        switch purpose {
        case let .login(slug): login(slug, email: nil)
        case let .remove(slug): remove(slug)
        case .setup:
            onNormalScreen {
                do { try CSwapCLI.setup(interactive: false) } catch { print(Style.yellow("! ") + CSwapCLI.describe(error)) }
            }
        }
    }

    func picked(_ id: String, for purpose: Dialog.Picker.Purpose) {
        switch purpose {
        case let .move(sessionID):
            guard let row = state.sessionRows.first(where: { $0.id == sessionID }), let account = state.account(id) else {
                return warn("The session has ended meanwhile.")
            }
            move(row, to: account.seat)
        case let .bind(path):
            attempt {
                let bindings = FolderBindingStore(seats: store)
                try bindings.bind(URL(fileURLWithPath: path), to: id)
                state.bindings = bindings.all()
                if let bound = bindings.binding(for: URL(fileURLWithPath: path)) { state.selectedSetting = .folder(bound.path) }
                say("`claude` in \(CSwapCLI.abbreviate(path)) starts \(id).")
            }
        }
    }

    /// Returns what is wrong with the answer; nil closes the dialog or opens
    /// the next one.
    func entered(_ text: String, for purpose: Dialog.Input.Purpose) -> String? {
        switch purpose {
        case .accountName:
            if let problem = store.nameProblem(text) { return problem }
            state.dialog = .input(.init(
                title: "Add \(text)", lines: ["Which address will you log in with? CSwap then warns when the browser used another one. Leave it empty to skip this."],
                label: "Email", action: "create and log in", purpose: .accountEmail(name: text)
            ))
        case let .accountEmail(name):
            state.dialog = nil
            let store = store
            perform("Creating \(name)", { try store.create(slug: name) }) { dashboard, _ in
                dashboard.login(name, email: text.isEmpty ? nil : text)
            }
        case let .confirmRemoval(slug):
            guard text == slug else { return "Type \(slug) exactly, or press Esc to keep it." }
            state.dialog = nil
            remove(slug)
        case .folder:
            var isDirectory: ObjCBool = false
            let url = CSwapCLI.folderURL(text)
            guard !text.isEmpty, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return "There is no such folder."
            }
            state.dialog = nil
            askForFolderAccount(url.path)
        case .threshold:
            guard let number = Double(text.replacingOccurrences(of: "%", with: "")), CSwapCLI.thresholds.contains(number) else {
                return "Enter a percentage from 50 to 100."
            }
            state.dialog = nil
            updateSettings { $0.limits.threshold = number }
        }
        return nil
    }
}
