import CSwapKit
import Foundation

extension CSwapCLI {
    static func list(force: Bool) async {
        let loaded = AccountLoader(store: store).load(AccountLoadRequest(everything: true))
        let accounts = loaded.seats
        let readings = await UsageRefresher().refresh(accounts.map(\.seat), force: force)

        let nameWidth = max(accounts.map(\.id.count).max() ?? 4, 4)
        let indent = String(repeating: " ", count: nameWidth + 4)
        for account in accounts {
            let isDefault = account.id == loaded.preferredSlug
            let isActive = account.id == loaded.defaultSlug
            let marker = isActive ? Style.green("●") : " "
            let name = account.id.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            let email = account.email ?? Style.dim("not logged in")
            let plan = account.planLabel.map { " " + Style.cyan($0) } ?? ""
            let running = account.sessions.isEmpty ? "" : Style.dim("  \(account.sessions.count) running")
            let badge = isDefault
                ? Style.dim(isActive ? "  default" : "  default, at its limit")
                : isActive ? Style.dim("  for now") : ""
            let desktop = account.desktop?.isRunning == true ? Style.dim("  desktop open") : ""
            print("\(marker) \(Style.bold(name))  \(email)\(plan)\(badge)\(running)\(desktop)")

            let reading = readings[account.id]
            if let five = reading?.snapshot?.fiveHour { print(indent + bar("5h", five)) }
            if let seven = reading?.snapshot?.sevenDay { print(indent + bar("7d", seven)) }
            if let problem = reading?.problem { print(indent + Style.dim(problem.shortText)) }
        }
        if accounts.count == 1 {
            print(Style.dim("\nOnly the main account so far. Add one with: cswap add <name>"))
        } else if loaded.isShellIntegrationInstalled == false {
            print(Style.dim("\nTip: run cswap setup once so plain `claude` follows the default and /swap works."))
        }
    }

    private static func bar(_ label: String, _ window: UsageWindow) -> String {
        let width = 20
        let filled = Int((window.fraction * Double(width)).rounded())
        let blocks = String(repeating: "█", count: filled) + String(repeating: "░", count: width - filled)
        let percent = String(format: "%3d%%", Int(window.currentUtilization.rounded()))
        let colored = window.currentUtilization >= 90 ? Style.red(blocks) : window.currentUtilization >= 70 ? Style.yellow(blocks) : Style.green(blocks)
        return "\(Style.dim(label)) \(colored) \(percent)  \(Style.dim(window.resetText ?? ""))"
    }

    static func use(_ seat: Seat) throws {
        try store.setDefault(seat)
        let who = store.profile(of: seat)?.email ?? "not logged in yet"
        print(Style.green("✓ ") + "New sessions use \(Style.bold(seat.slug)) (\(who)).")
        print(Style.dim("  Running sessions keep their account; move one with /swap inside it. Don't use /login there."))
    }

    static func showDefault() {
        let preferred = store.preferredSeat()
        let current = store.defaultSeat()
        let who = store.profile(of: preferred)?.email ?? "not logged in yet"
        print("Default: \(Style.bold(preferred.slug)) (\(who))")
        if current != preferred {
            print(Style.dim("  At its limit; new sessions use \(current.slug) until it has room again."))
        }
        print(Style.dim("  Start another account once with: cswap <name>"))
    }

    static func best() async throws {
        let accounts = AccountLoader(store: store).load(AccountLoadRequest(everything: true)).seats
        let usage = await currentUsage(of: accounts)
        guard let best = AccountPicker.best(among: accounts, usage: usage, policy: SettingsStore(seats: store).load().limits) else {
            fail(usage.isEmpty ? "No account has usage data yet." : "Every account is at its limit. The default stays \(store.preferredSeat().slug).")
        }
        try use(best.seat)
    }

    /// Limits of the logged-in accounts. Values that can't be refreshed in a
    /// few seconds come from the cache, so /swap doesn't hang offline.
    static func currentUsage(of accounts: [Account]) async -> [String: UsageSnapshot] {
        let loggedIn = accounts.filter(\.isLoggedIn)
        let cached = UsageCache.load()
        let known = Dictionary(uniqueKeysWithValues: loggedIn.compactMap { account in
            cached[account.id].flatMap { $0.belongs(to: account.email) ? (account.id, $0) : nil }
        })
        let fresh = await withTaskGroup(of: [String: UsageSnapshot].self) { group in
            group.addTask { await UsageRefresher().refresh(loggedIn.map(\.seat)).compactMapValues(\.snapshot) }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return [:]
            }
            defer { group.cancelAll() }
            return await group.next() ?? [:]
        }
        return known.merging(fresh) { _, new in new }
    }

    static func add(_ args: [String]) throws {
        guard let slug = args.first, !slug.hasPrefix("-") else { fail("Usage: cswap add <name> [--email address]") }
        let seat = try store.create(slug: slug)
        print(Style.green("✓ ") + "Created \(Style.bold(slug)) in \(abbreviate(seat.configDir.path))")
        try login(seat, email: option("--email", in: args))
    }

    static func login(_ seat: Seat, email: String?) throws {
        guard loginFlow(seat, email: email) else {
            fail("Login didn't finish. Try again with: cswap login \(seat.slug)")
        }
        print("  Start it with \(Style.bold("cswap \(seat.slug)")), or make it the default with \(Style.bold("cswap use \(seat.slug)")).")
    }

    /// Opens Claude Code's own login screen in `seat` and checks the result.
    /// Returns whether the seat ended up logged in.
    @discardableResult
    static func loginFlow(_ seat: Seat, email: String?) -> Bool {
        _ = try? store.sync(seat)

        // `claude auth login` waits silently for the browser when a login
        // already exists; the interactive /login screen always shows the link.
        print("Starting Claude Code for \(Style.bold(seat.slug)) on its login screen.")
        print("  1. Choose \u{201C}Claude account with subscription\u{201D}.")
        print("  2. In the browser, sign in as \(Style.bold(email ?? "the account you want")). Wrong account there? Use a private window.")
        print("  3. When it says Login successful, quit with /exit.")
        fflush(stdout)

        do {
            guard let claude = ClaudeLauncher.claudeExecutable() else { throw ClaudeLauncher.NotFound() }
            _ = try ChildProcess.run(claude, arguments: ["/login"], environment: ClaudeLauncher.environment(for: seat))
        } catch {
            print(Style.yellow("! ") + describe(error))
            return false
        }

        let reader = SeatCredentialReader()
        guard let profile = store.profile(of: seat), reader.credentials(for: seat) != nil else {
            return false
        }
        print(Style.green("✓ ") + "\(seat.slug) is logged in as \(profile.email).")

        // The browser authorizes whichever claude.ai account it is signed in
        // to, which is easy to get wrong with several accounts.
        if let email, email.caseInsensitiveCompare(profile.email) != .orderedSame {
            print(Style.yellow("! Expected \(email). Switch the account in your browser (or use a private window), then run: cswap login \(seat.slug)"))
        }
        for other in store.seats() where other != seat && store.profile(of: other)?.email.caseInsensitiveCompare(profile.email) == .orderedSame
            && reader.credentials(for: other) != nil {
            print(Style.yellow("! \(other.slug) uses the same account. Log in with a different account: cswap login \(seat.slug)"))
        }
        return true
    }

    static func remove(_ seat: Seat, confirmed: Bool) throws {
        guard !seat.isMain else { throw SeatStore.SeatError.cannotRemoveMain }
        if !confirmed {
            let who = store.profile(of: seat)?.email ?? "no login"
            for line in removalWarnings(for: seat) { print(Style.yellow("! ") + line) }
            guard ask("Remove \(seat.slug) (\(who)) and its login? Shared memory and settings stay.", default: false) else {
                print("Kept.")
                return
            }
        }
        try store.remove(seat)
        UsageCache.update(seat.slug, nil)
        print(Style.green("✓ ") + "Removed \(seat.slug).")
    }

    /// What removing an account takes with it.
    static func removalWarnings(for seat: Seat) -> [String] {
        var lines: [String] = []
        let sessions = store.runningSessions(of: seat).map { TextWidth.printable($0.title) }
        if !sessions.isEmpty {
            lines.append("\(sessions.count == 1 ? "1 session is" : "\(sessions.count) sessions are") still running: \(sessions.joined(separator: ", ")). Quit or move \(sessions.count == 1 ? "it" : "them") first.")
        }
        let unshared = store.unsharedItems(of: seat)
        if !unshared.isEmpty {
            lines.append("Only this account has: \(unshared.joined(separator: ", ")). This is deleted for good.")
        }
        return lines
    }

    static func sync() {
        for seat in store.seats() where !seat.isMain {
            do {
                let report = try store.sync(seat)
                var parts: [String] = []
                if !report.linked.isEmpty { parts.append("linked \(report.linked.joined(separator: ", "))") }
                if report.updatedConfig { parts.append("updated MCP servers and project trust") }
                if !report.conflicts.isEmpty {
                    parts.append(Style.yellow("kept own copy of \(report.conflicts.joined(separator: ", "))"))
                }
                print("\(seat.slug): \(parts.isEmpty ? "up to date" : parts.joined(separator: "; "))")
            } catch {
                print("\(seat.slug): \(Style.yellow(describe(error)))")
            }
        }
    }
}
