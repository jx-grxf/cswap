import CSwapKit
import Foundation

/// A session waiting at its limit, worded for the menu and a notification.
struct LimitOffer {
    var title: String
    var detail: String
    /// Account to continue with; nil while none has room.
    var target: Account?
    var targetName: String?
}

extension AppModel {
    /// `cswap` where terminals find it, or the copy inside the app.
    func cliPath() async -> String? {
        let linked = seats.home.appendingPathComponent(".local/bin/cswap").path
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/cswap").path
        return await offMain {
            [linked, bundled].first(where: FileManager.default.isExecutableFile(atPath:))
        }
    }

    nonisolated static let missingCLI = "The cswap tool is missing from the app. Download CSwap again."

    func openSession(_ account: Account) async {
        guard let cli = await cliPath() else { return notices.fail(Self.missingCLI) }
        let slug = TerminalLauncher.shellQuoted(account.id)
        // Through the shell integration when it is loaded, so /swap in that
        // window restarts in the same tab.
        let command = "if typeset -f _cswap_session >/dev/null; then _cswap_session \(slug) --; "
            + "else \(TerminalLauncher.shellQuoted(cli)) \(slug); fi"
        do {
            try await offMain { try TerminalLauncher.run(command) }
            notices.confirm("Started a session with \(names.name(account)) in a new terminal window.")
        } catch {
            fail(error)
        }
    }

    /// Accounts a session can move to: logged in, with another login.
    func moveTargets(from account: Account) -> [Account] {
        accounts.accounts.filter { $0.id != account.id && $0.isLoggedIn && !account.sharesLogin(with: $0) }
    }

    func bestTarget(from account: Account) -> Account? {
        AccountPicker.best(among: accounts.accounts, usage: accounts.usage, otherThan: account, policy: limits.policy)
    }

    /// The same as `/swap` in the session. Returns whether it moved.
    @discardableResult
    func move(_ session: RunningSession, to target: Account) async -> Bool {
        guard moving.insert(session.sessionId).inserted else { return false }
        defer { moving.remove(session.sessionId) }
        guard let cli = await cliPath() else {
            notices.fail(Self.missingCLI)
            return false
        }
        do {
            let handoff = try await offMain { [seats] in
                try SessionMover(store: seats).move(session, to: target.seat, cliPath: cli)
            }
            let place = handoff == .sameTab ? "in its tab" : "in a new terminal window"
            notices.confirm("\(names.session(session)) continues with \(names.name(target)) \(place).")
            await accounts.load(AccountLoadRequest(sessions: true))
            return true
        } catch {
            fail(error)
            return false
        }
    }

    // MARK: - Sessions at their limit

    private func session(of event: LimitEvent) -> RunningSession? {
        accounts.item(event.slug)?.account.sessions.first { $0.sessionId == event.sessionID }
    }

    func limitOffer(for event: LimitEvent) -> LimitOffer {
        let source = accounts.item(event.slug)
        let name = session(of: event).map(names.session)
            ?? (names.hidesPrivateData ? nil : event.cwd.map { ($0 as NSString).lastPathComponent })
            ?? "A session"
        let target = source.flatMap { bestTarget(from: $0.account) }
        var detail = "Stopped at the limit of \(names.name(slug: event.slug))"
        if let source, case let .full(limit, until) = status(of: source) {
            detail = "Stopped at the \(limit) of \(names.name(slug: event.slug))"
            if let remaining = Remaining.text(until: until) { detail += ", resets in \(remaining)" }
        }
        if target == nil { detail += ". No other account has room." }
        return LimitOffer(title: name, detail: detail, target: target, targetName: target.map(names.name))
    }

    func continueSession(id: String) async {
        guard let event = limits.pending.first(where: { $0.id == id }) else { return }
        await continueSession(event)
    }

    func continueSession(_ event: LimitEvent) async {
        guard let session = session(of: event) else {
            notices.fail("This session has ended. Continue it with claude --resume.")
            try? await limits.dismiss(event)
            return
        }
        guard let target = limitOffer(for: event).target else {
            notices.fail("No other account has room right now.")
            return
        }
        if await move(session, to: target) { await dismiss(event) }
    }

    func dismiss(_ event: LimitEvent) async {
        do {
            try await limits.dismiss(event)
            notifier.withdraw(event.id)
        } catch {
            fail(error)
        }
    }

    func status(of item: AccountItem) -> AccountStatus {
        AccountStatus(account: item.account, usage: item.usage, problem: item.problem, policy: limits.policy)
    }
}
