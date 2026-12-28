import AppKit
import CSwapKit

extension AppModel {
    /// Opens a terminal with the browser login. Claude Code creates and owns
    /// the credential; the app only watches for it to land.
    func startLogin(_ seat: Seat, email: String?) async throws {
        guard let cli = await cliPath() else { throw MissingCLI() }
        var arguments = [cli, "login", seat.slug]
        if let email, !email.isEmpty { arguments += ["--email", email] }
        let command = arguments.map(TerminalLauncher.shellQuoted).joined(separator: " ")
        try await offMain { try TerminalLauncher.run(command) }
    }

    struct MissingCLI: LocalizedError {
        var errorDescription: String? { AppModel.missingCLI }
    }

    /// An alert of its own rather than a dialog on the menu: the menu closes
    /// once focus moves and would take the dialog along.
    @discardableResult
    func confirmRemoval(of account: Account) async -> Bool {
        let unshared = await offMain { [seats] in seats.unsharedItems(of: account.seat) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove \(names.name(account))?"
        alert.informativeText = removalText(account, unshared: unshared)
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        return await remove(account)
    }

    func removalText(_ account: Account, unshared: [String]) -> String {
        var parts = ["Deletes its folder and its login. Settings, skills, memory and transcripts shared with main stay."]
        if !account.sessions.isEmpty {
            let count = account.sessions.count
            let titles = account.sessions.prefix(5).map(names.session)
            let rest = count > titles.count ? " and \(count - titles.count) more" : ""
            parts.append("\(count == 1 ? "One session is" : "\(count) sessions are") still running with it and will lose the login: \(titles.joined(separator: ", "))\(rest).")
        }
        if !unshared.isEmpty {
            let shown = unshared.prefix(8)
            let rest = unshared.count > shown.count ? " and \(unshared.count - shown.count) more" : ""
            parts.append("Only stored in this account and deleted with it: \(shown.joined(separator: ", "))\(rest).")
        }
        let bound = folders.rows.filter { $0.binding.slug == account.id }.count
        if bound > 0 {
            parts.append("\(bound == 1 ? "One folder starts" : "\(bound) folders start") this account and will use the default instead.")
        }
        return parts.joined(separator: "\n\n")
    }

    @discardableResult
    func remove(_ account: Account) async -> Bool {
        let name = names.name(account)
        do {
            try await accounts.remove(account)
            try await folders.unbindAll(of: account.id)
            notices.confirm("Removed \(name).")
            return true
        } catch {
            fail(error)
            return false
        }
    }

    func revealFolder(_ account: Account) {
        NSWorkspace.shared.activateFileViewerSelecting([account.seat.configDir])
    }

    // MARK: - Folders

    /// Asks for a folder and binds it to `account`. Returns whether it did.
    @discardableResult
    func chooseFolder(for account: Account) async -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "claude in this folder and below starts \(names.name(account))."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return await bind(url, to: account.id)
    }

    @discardableResult
    func bind(_ folder: URL, to slug: String) async -> Bool {
        do {
            try await folders.bind(folder, to: slug)
            notices.confirm("claude in \(names.path(folder.path, home: seats.home)) starts \(names.name(slug: slug)).")
            return true
        } catch {
            fail(error)
            return false
        }
    }

    // MARK: - Claude Desktop

    func openDesktop(_ account: Account) async {
        // Matched again, since a sign-in inside Desktop changes no file the
        // app watches, with the account ids the last load read.
        let known = accounts.accounts.map { (slug: $0.id, accountUUID: $0.accountUUID) }
        do {
            let (isNew, result) = try await offMain { [seats] in
                let store = DesktopProfileStore(seats: seats)
                let profile = DesktopProfileStore.preferred(store.assign(store.profiles(), toAccounts: known)[account.id] ?? [])
                return (profile == nil, try store.open(profile?.dataDir ?? store.newDataDir(for: account.seat)))
            }
            if isNew {
                notices.confirm("Claude Desktop opens on its login. Log in there as \(names.email(account) ?? names.name(account)).")
            } else if result == .launched {
                notices.confirm("Opened Claude Desktop for \(names.name(account)).")
            }
            await accounts.load(AccountLoadRequest(desktop: true))
        } catch {
            fail(error)
        }
    }

    func quitDesktop(_ account: Account) async {
        guard let profile = account.desktop else { return }
        await offMain { [seats] in DesktopProfileStore(seats: seats).quit(profile) }
    }

    func revealDesktopFolder(_ account: Account) {
        guard let profile = account.desktop else { return }
        NSWorkspace.shared.activateFileViewerSelecting([profile.dataDir])
    }

    // MARK: - Setup

    /// Links `~/.local/bin/cswap` and loads the shell integration from the
    /// shell's startup file, by running the bundled `cswap setup --yes`.
    func setUp() async {
        guard !isSettingUp else { return }
        isSettingUp = true
        defer { isSettingUp = false }
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/cswap")
        do {
            let message = try await offMain { () throws -> String? in
                guard FileManager.default.isExecutableFile(atPath: cli.path) else { throw MissingCLI() }
                let process = Process()
                process.executableURL = cli
                process.arguments = ["setup", "--yes"]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                let errors = Pipe()
                process.standardError = errors
                try process.run()
                let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                guard process.terminationStatus != 0 else { return nil }
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            await accounts.load()
            if let message {
                notices.fail(message.isEmpty ? "Setup failed. Run cswap setup in a terminal to see why." : message)
            } else if accounts.isSetUp {
                notices.confirm("cswap is set up. Open a new terminal tab to use it.")
            } else {
                // Setup succeeds for a shell it can't change.
                notices.fail("cswap is linked, but your shell isn't zsh or bash, so plain claude still starts main.")
            }
        } catch {
            fail(error)
        }
    }

    /// Rewrites the shell script and `/swap` where they are installed, so an
    /// app update also updates them.
    func refreshShellIntegration() async {
        guard accounts.isSetUp else { return }
        await offMain { [seats] in
            let linked = seats.home.appendingPathComponent(".local/bin/cswap").path
            try? ShellIntegration(store: seats).writeScript(cliPath: linked)
            _ = try? seats.installSwapCommand()
        }
    }

    // MARK: - Limits

    func updateLimits(_ change: @escaping @Sendable (inout CSwapSettings) -> Void) async {
        do {
            try await limits.update(change)
            await leaveFullDefault()
        } catch {
            fail(error)
        }
    }
}
