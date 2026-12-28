import CSwapKit
import Foundation

extension CSwapCLI {
    /// Ends the calling Claude Code session and resumes the same
    /// conversation in another seat: in the same terminal tab when the
    /// shell integration started it, otherwise in a new window.
    static func move(_ slug: String?) async throws {
        let mover = SessionMover(store: store)
        var name = slug
        if name == nil { name = try await moveTarget(from: mover.currentSeat()) }
        let target = try mover.target(named: name, usage: [:])
        let who = store.profile(of: target)?.email ?? target.slug
        let handoff = try mover.move(to: target, cliPath: stableCLIPath())
        switch handoff {
        case .sameTab:
            print("Continuing this conversation with \(who) (\(target.slug))…")
        case .newWindow:
            print("Continuing this conversation with \(who) (\(target.slug)) in a new terminal window…")
        }
    }

    /// The default account while it has room, else the one with the most room.
    private static func moveTarget(from current: Seat) async throws -> String {
        let accounts = AccountLoader(store: store).load(AccountLoadRequest(everything: true)).seats
        let here = accounts.first { $0.id == current.slug }
        let others = accounts.filter { $0.isLoggedIn && $0.id != here?.id && !(here?.sharesLogin(with: $0) ?? false) }
        guard !others.isEmpty else { throw SessionMover.MoveError.noOtherSeat }
        let usage = await currentUsage(of: others)
        let policy = SettingsStore(seats: store).load().limits
        let preferred = store.defaultSeat().slug
        if others.contains(where: { $0.id == preferred }), !AccountPicker.isExhausted(usage[preferred], policy: policy) { return preferred }
        if let best = AccountPicker.best(among: others, usage: usage, policy: policy) { return best.id }
        // An account that never ran has no numbers, and nothing used either.
        if let unknown = others.first(where: { usage[$0.id] == nil }) { return unknown.id }
        throw Failure("Every other account is at its limit. To move anyway, name one: /swap <account>")
    }

    /// Moves a session from outside it, like the menu bar's Move action.
    static func move(pid: String, to slug: String?) throws {
        guard let slug else { fail("Usage: cswap move <name> --pid <pid>") }
        let target = try requireSeat(slug)
        guard let session = store.seats().lazy.flatMap(store.runningSessions(of:)).first(where: { String($0.pid) == pid }) else {
            fail("No running Claude Code session with PID \(pid). See: cswap sessions")
        }
        let who = store.profile(of: target)?.email ?? target.slug
        let title = TextWidth.printable(session.title)
        switch try SessionMover(store: store).move(session, to: target, cliPath: stableCLIPath()) {
        case .sameTab:
            print(Style.green("✓ ") + "Moved \(title) to \(who) (\(target.slug)); it restarts in its own tab.")
        case .newWindow:
            print(Style.green("✓ ") + "Moved \(title) to \(who) (\(target.slug)) in a new terminal window.")
        }
    }

    static func sessions() {
        let mover = SessionMover(store: store)
        var any = false
        for seat in store.seats() {
            for session in store.runningSessions(of: seat) {
                any = true
                let state = session.isBusy ? Style.yellow("busy") : Style.dim(session.status ?? "")
                let place = mover.handoffKind(for: session) == .sameTab ? "" : Style.dim("  (moves to a new window)")
                print("\(Style.bold(seat.slug))  \(session.pid)  \(TextWidth.printable(session.title))  \(state)\(place)")
                if let cwd = session.cwd { print("  " + Style.dim(TextWidth.printable(abbreviate(cwd)))) }
            }
        }
        if !any { print(Style.dim("No Claude Code sessions running.")) }
    }
}
