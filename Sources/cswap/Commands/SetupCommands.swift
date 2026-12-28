import CSwapKit
import Foundation

extension CSwapCLI {
    /// One-time setup: links the command, loads the shell integration,
    /// installs /swap, then offers to log accounts in. Without a terminal
    /// (the menu bar app runs it) or with --yes it asks nothing.
    static func setup(interactive: Bool) throws {
        print(Style.bold("cswap setup") + "\n")
        func row(_ ok: Bool, _ label: String, _ detail: String) {
            let mark = ok ? Style.green("✓") : Style.yellow("!")
            print("  \(mark) \(label.padding(toLength: 16, withPad: " ", startingAt: 0)) \(detail)")
        }

        // Claude Code itself.
        if let claude = ClaudeLauncher.claudeExecutable() {
            row(true, "Claude Code", abbreviate(claude))
        } else {
            row(false, "Claude Code", "not found. Install it first: curl -fsSL https://claude.ai/install.sh | bash")
        }

        // A stable command path that survives app updates.
        let linkPath = try linkCommand()
        row(true, "Command", "\(abbreviate(linkPath)) → \(abbreviate(ownPath))")

        // Shell integration.
        let shell = ShellIntegration(store: store)
        let report = try shell.install(cliPath: linkPath)
        let startupFiles = (report.changedFiles + report.unchangedFiles).map(abbreviate)
        let files = startupFiles.joined(separator: ", ")
        if let unsupported = report.unsupportedShell {
            row(false, "Shell", "\(unsupported) isn't supported; `cswap <account>` works, plain `claude` stays on main")
        }
        if !files.isEmpty {
            row(true, "Shell", "\(files) \(startupFiles.count == 1 ? "loads" : "load") \(abbreviate(shell.scriptURL.path))")
        }

        // /swap.
        if try store.installSwapCommand() {
            row(true, "/swap", abbreviate(store.swapCommandURL.path))
        } else {
            row(false, "/swap", "left your own \(abbreviate(store.swapCommandURL.path)) alone")
        }

        // Accounts.
        let reader = SeatCredentialReader()
        for seat in store.seats() {
            let email = reader.credentials(for: seat) == nil ? nil : store.profile(of: seat)?.email
            row(email != nil, seat.slug, email ?? "not logged in. Run: cswap login \(seat.slug)")
        }

        if interactive {
            print()
            let main = store.mainSeat
            if reader.credentials(for: main) == nil, ask("Log in your main account now?", default: true) {
                loginFlow(main, email: nil)
            }
            while ask(store.seats().count == 1 ? "Add a second account now?" : "Add another account?", default: store.seats().count == 1) {
                guard let name = prompt("  Short name (e.g. work)"), !name.isEmpty else { break }
                let email = prompt("  Email (optional)")
                do {
                    let seat = try store.create(slug: name.lowercased())
                    loginFlow(seat, email: email?.isEmpty == false ? email : nil)
                } catch {
                    print(Style.yellow("  ! ") + describe(error))
                }
            }
            if let app = appBundlePath {
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = ["-g", app]
                try? open.run()
                open.waitUntilExit()
                print(Style.green("\n✓ ") + "The menu bar app is running.")
            }
        }

        print("""

        \(Style.bold("Done.")) Open a new terminal tab, then:
          \(Style.bold("claude"))            starts the default account (\(store.defaultSeat().slug))
          \(Style.bold("cswap <account>"))   starts a specific one
          \(Style.bold("/swap"))             inside a session continues it with another account
        """)
    }

    /// Links `~/.local/bin/cswap` to this binary. Also points a `cseat` link
    /// from before the rename here, so terminals opened earlier keep working.
    static func linkCommand() throws -> String {
        let binDir = store.home.appendingPathComponent(".local/bin").path
        let linkPath = "\(binDir)/cswap"
        try FileManager.default.createDirectory(atPath: binDir, withIntermediateDirectories: true)
        for path in [linkPath, "\(binDir)/cseat"] {
            let existing = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            let isLegacy = path.hasSuffix("/cseat")
            if isLegacy && existing == nil { continue }
            guard ownPath != path, existing != ownPath else { continue }
            if existing != nil { try FileManager.default.removeItem(atPath: path) }
            if FileManager.default.fileExists(atPath: path) {
                throw Failure("\(path) exists and isn't a link, probably another tool named cswap. Move it away and run cswap setup again.")
            }
            try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: ownPath)
        }
        return linkPath
    }

    static func doctor() {
        var ok = true
        func check(_ passed: Bool, _ text: String) {
            print((passed ? Style.green("✓ ") : Style.yellow("! ")) + text)
            if !passed { ok = false }
        }

        for item in SetupCheck.all(store: store) {
            check(item.passed, "\(item.name): \(item.detail)" + (item.fix.map { ". \($0)" } ?? ""))
        }
        let environment = ProcessInfo.processInfo.environment
        let binDir = store.home.appendingPathComponent(".local/bin").path
        let isOnPath = (environment["PATH"] ?? "").split(separator: ":").contains { $0 == binDir }
        check(isOnPath, "PATH: " + (isOnPath ? "contains ~/.local/bin" : "doesn't contain ~/.local/bin. Open a new terminal after cswap setup"))
        let hasToken = environment["CLAUDE_CODE_OAUTH_TOKEN"] != nil
        check(!hasToken, "CLAUDE_CODE_OAUTH_TOKEN: " + (hasToken ? "is set and overrides every account login. Remove it" : "not set"))
        print("  default: \(store.defaultSeat().slug)")

        let reader = SeatCredentialReader()
        var seatsByEmail: [String: [String]] = [:]
        for seat in store.seats() {
            let profile = store.profile(of: seat)
            let credentials = reader.credentials(for: seat)
            let state: String
            switch (profile, credentials) {
            case let (profile?, credentials?):
                state = "\(profile.email)\(credentials.planLabel.map { " (\($0))" } ?? "")"
                seatsByEmail[profile.email.lowercased(), default: []].append(seat.slug)
            case (_, nil):
                state = "no login in Keychain item \u{201C}\(seat.keychainService)\u{201D}. Run: cswap login \(seat.slug)"
            case (nil, _):
                state = "login present but no profile in \(abbreviate(seat.claudeJSONURL.path))"
            }
            check(profile != nil && credentials != nil, "\(seat.slug): \(state)")

            let unshared = store.unsharedItems(of: seat)
            if !unshared.isEmpty {
                check(false, "\(seat.slug): \(unshared.joined(separator: ", ")) exist only in this account, and removing it deletes them")
            }
            let conflicts = ((try? store.sync(seat))?.conflicts ?? []).filter { !unshared.contains($0) }
            if !conflicts.isEmpty {
                check(false, "\(seat.slug): has its own copy of \(conflicts.joined(separator: ", ")) instead of the shared one")
            }
        }
        for (email, slugs) in seatsByEmail.sorted(by: { $0.key < $1.key }) where slugs.count > 1 {
            check(false, "\(slugs.joined(separator: " and ")) share the login \(email) and its limits. Log one in again: cswap login \(slugs.last ?? "") --email <address>")
        }
        exit(ok ? 0 : 1)
    }
}
