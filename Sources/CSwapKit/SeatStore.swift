import Foundation

/// Creates, lists and maintains seats on disk.
///
/// Invariant: nothing in here writes, refreshes or copies an OAuth credential.
/// Each seat's login is created by `claude` itself and only ever touched by
/// Claude Code processes running in that seat. Swapping one shared credential
/// slot is what made every earlier switcher log people out.
public struct SeatStore: Sendable {

    public enum SeatError: LocalizedError {
        case invalidSlug(String)
        case alreadyExists(String)
        case notFound(String)
        case cannotRemoveMain

        public var errorDescription: String? {
            switch self {
            case let .invalidSlug(slug):
                return "\u{201C}\(slug)\u{201D} is not a valid account name. Use 1–32 lowercase letters, digits or dashes, starting with a letter."
            case let .alreadyExists(slug):
                return "An account named \u{201C}\(slug)\u{201D} already exists."
            case let .notFound(slug):
                return "No account named \u{201C}\(slug)\u{201D}."
            case .cannotRemoveMain:
                return "The main account is your normal ~/.claude setup and can't be removed."
            }
        }
    }

    /// Items in `~/.claude` that every seat shares through a symlink: memory,
    /// transcripts, settings, skills, plugins, hooks. Everything else — login,
    /// `.claude.json`, prompt history, live session records — stays per seat.
    public static let sharedDirectories = [
        "agent-memory", "agents", "chrome", "commands", "file-history", "hooks", "output-styles", "plans",
        "plugins", "projects", "rules", "security-skills", "skills", "tasks", "themes", "todos", "workflows",
    ]
    public static let sharedFiles = ["settings.json", "keybindings.json", "statusline.sh"]

    /// `.claude.json` keys copied from the main account into each seat, so
    /// user-scoped MCP servers and the Chrome extension pairing follow every
    /// account. Without the pairing a seat starts without the claude-in-chrome tools.
    public static let sharedTopLevelKeys = [
        "mcpServers", "chromeExtension", "hasCompletedClaudeInChromeOnboarding", "claudeInChromeDefaultEnabled",
    ]
    /// Per-project keys copied the same way: trust, permissions and
    /// project-scoped MCP servers.
    public static let sharedProjectKeys = [
        "allowedTools", "disabledMcpjsonServers", "enabledMcpjsonServers",
        "hasCompletedProjectOnboarding", "hasTrustDialogAccepted", "mcpContextUris", "mcpServers",
    ]

    public let home: URL

    /// `CSWAP_HOME` relocates every seat path for tests. It deliberately
    /// isn't `HOME`: `security` resolves the login Keychain through `HOME`.
    public init(home: URL? = nil) {
        let override = ProcessInfo.processInfo.environment["CSWAP_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        self.home = home ?? URL(fileURLWithPath: override ?? NSHomeDirectory())
    }

    /// `~/.cswap`. Installs from before the rename keep `~/.claude-seats`:
    /// moving a seat folder would change its Keychain item and log it out.
    public var root: URL {
        let current = home.appendingPathComponent(".cswap")
        let legacy = home.appendingPathComponent(".claude-seats")
        if !fileManager.fileExists(atPath: current.path), fileManager.fileExists(atPath: legacy.path) {
            return legacy
        }
        return current
    }

    public var usesLegacyRoot: Bool { root.lastPathComponent == ".claude-seats" }
    public var mainSeat: Seat { Seat(slug: Seat.mainSlug, configDir: home.appendingPathComponent(".claude")) }
    private var defaultFileURL: URL { root.appendingPathComponent(".default") }
    /// Held while one of the small state files in the root changes.
    var lockURL: URL { root.appendingPathComponent(".lock") }
    private var preferredFileURL: URL { root.appendingPathComponent(".preferred") }

    var fileManager: FileManager { .default }

    // MARK: - Listing

    /// `main` first, then the other seats alphabetically.
    public func seats() -> [Seat] {
        let entries = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        let others = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .filter(Seat.isSeatFolderName)
            .sorted()
            .map { Seat(slug: $0, configDir: root.appendingPathComponent($0)) }
        return [mainSeat] + others
    }

    public func seat(named slug: String) -> Seat? {
        seats().first { $0.slug == slug }
    }

    // MARK: - Default seat

    /// The seat plain `claude` starts when the shell integration is active.
    public func defaultSeat() -> Seat {
        readDefaultSlug().flatMap(seat(named:)) ?? mainSeat
    }

    /// The seat plain `claude` starts in `folder`: the account bound to it or
    /// to the closest folder above, else the default. `binding` is nil when
    /// the default decides, also when the bound account no longer exists.
    public func seat(startingIn folder: URL) -> (seat: Seat, binding: FolderBinding?) {
        guard let binding = FolderBindingStore(seats: self).binding(for: folder),
              let bound = seat(named: binding.slug) else { return (defaultSeat(), nil) }
        return (bound, binding)
    }

    private func readDefaultSlug() -> String? {
        readSlug(at: defaultFileURL)
    }

    private func readSlug(at url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The account the user picked as their default. `defaultSeat()` only
    /// differs from it while the app has moved new sessions elsewhere
    /// because this one hit its limit.
    public func preferredSeat() -> Seat {
        readSlug(at: preferredFileURL).flatMap(seat(named:)) ?? defaultSeat()
    }

    public var hasPreferredSeat: Bool {
        readSlug(at: preferredFileURL).flatMap(seat(named:)) != nil
    }

    /// The user's own choice: new sessions use `seat` from now on, and the
    /// app returns to it after a limit switch.
    public func setDefault(_ seat: Seat) throws {
        try writeSlug(seat.slug, to: preferredFileURL)
        try writeSlug(seat.slug, to: defaultFileURL)
    }

    /// Moves new sessions to `seat` for now, keeping the user's choice.
    public func setTemporaryDefault(_ seat: Seat) throws {
        if !hasPreferredSeat { try writeSlug(defaultSeat().slug, to: preferredFileURL) }
        try writeSlug(seat.slug, to: defaultFileURL)
    }

    private func writeSlug(_ slug: String, to url: URL) throws {
        try ensureRoot()
        try Data((slug + "\n").utf8).write(to: url, options: .atomic)
    }

    // MARK: - Create / remove

    @discardableResult
    public func create(slug: String) throws -> Seat {
        try create(slug: slug) { _ = try sync($0) }
    }

    func create(slug: String, prepare: (Seat) throws -> Void) throws -> Seat {
        guard Seat.isValidSlug(slug) else { throw SeatError.invalidSlug(slug) }
        let seat = Seat(slug: slug, configDir: root.appendingPathComponent(slug))
        guard !fileManager.fileExists(atPath: seat.configDir.path) else { throw SeatError.alreadyExists(slug) }
        try ensureRoot()
        try fileManager.createDirectory(
            at: seat.configDir, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        do {
            try prepare(seat)
        } catch {
            // Half a seat would be listed and block its name.
            try? fileManager.removeItem(at: seat.configDir)
            throw error
        }
        return seat
    }

    /// Why `slug` can't be a new account's name, worded for the user; nil
    /// when it can.
    public func nameProblem(_ slug: String) -> String? {
        if slug.isEmpty { return "Enter a name." }
        if CLICommands.names.contains(slug) { return "\u{201C}\(slug)\u{201D} is a cswap command." }
        guard Seat.isValidSlug(slug) else {
            return "Use up to 32 lowercase letters, numbers and dashes, starting with a letter."
        }
        if fileManager.fileExists(atPath: root.appendingPathComponent(slug).path) { return "\u{201C}\(slug)\u{201D} already exists." }
        return nil
    }

    /// Folders and files in the seat that hold the user's data and would be
    /// deleted with it because they are not linked to main, transcripts
    /// first. Prompt history always belongs to the seat and isn't listed.
    public func unsharedItems(of seat: Seat) -> [String] {
        guard !seat.isMain else { return [] }
        let own = ((try? fileManager.contentsOfDirectory(atPath: seat.configDir.path)) ?? []).filter { name in
            guard Self.sharedDirectories.contains(name) || Self.sharedFiles.contains(name) || name.hasSuffix(".md") else { return false }
            let url = seat.configDir.appendingPathComponent(name)
            let isLink = (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
            return !isLink && !isEmptyDirectory(url)
        }
        return own.filter { $0 == "projects" } + own.filter { $0 != "projects" }.sorted()
    }

    /// Deletes the seat directory and the seat's own Keychain item. Data
    /// linked to `~/.claude` is kept; `unsharedItems(of:)` is not, so ask first.
    public func remove(_ seat: Seat) throws {
        guard !seat.isMain else { throw SeatError.cannotRemoveMain }
        guard fileManager.fileExists(atPath: seat.configDir.path) else { throw SeatError.notFound(seat.slug) }
        // The folder first: when it can't be deleted, the login still works.
        try fileManager.removeItem(at: seat.configDir)
        SeatCredentialReader().deleteKeychainItem(for: seat)
        try? FolderBindingStore(seats: self).unbindAll(of: seat.slug)
        if readSlug(at: preferredFileURL) == seat.slug {
            try? fileManager.removeItem(at: preferredFileURL)
        }
        if readDefaultSlug() == seat.slug {
            if hasPreferredSeat {
                try? writeSlug(preferredSeat().slug, to: defaultFileURL)
            } else {
                try? fileManager.removeItem(at: defaultFileURL)
            }
        }
    }

    func ensureRoot() throws {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - Seat state

    public func profile(of seat: Seat) -> SeatProfile? {
        guard let root = readJSON(seat.claudeJSONURL),
              let account = root["oauthAccount"] as? [String: Any],
              let email = account["emailAddress"] as? String else { return nil }
        return SeatProfile(
            email: email,
            organizationName: account["organizationName"] as? String,
            accountUUID: account["accountUuid"] as? String
        )
    }

    /// Number of live Claude Code processes in this seat. Claude Code keeps
    /// per-process files under `<config>/sessions` named `<pid>.json` or
    /// `<pid>.<hash>.key`; the PID prefix is what counts.
    public func runningSessionCount(of seat: Seat) -> Int {
        let dir = seat.configDir.appendingPathComponent("sessions")
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        let pids = Set(names.compactMap { name in
            name.split(separator: ".", maxSplits: 1).first.flatMap { Int32($0) }
        })
        return pids.filter { $0 > 1 && kill($0, 0) == 0 }.count
    }

    /// Live Claude Code sessions in this seat, newest first, from the
    /// `<pid>.json` records Claude Code keeps under `<config>/sessions`.
    public func runningSessions(of seat: Seat) -> [RunningSession] {
        let dir = seat.configDir.appendingPathComponent("sessions")
        let names = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { $0.hasSuffix(".json") }
            .compactMap { name -> RunningSession? in
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                      var session = try? JSONDecoder().decode(RunningSession.self, from: data),
                      session.pid > 1, kill(session.pid, 0) == 0 else { return nil }
                session.seatSlug = seat.slug
                return session
            }
            .sorted { ($0.startedAt ?? 0) > ($1.startedAt ?? 0) }
    }

    // MARK: - Session handoff

    public var handoffDirectory: URL { root.appendingPathComponent(".handoff") }

    /// Leaves the next `cswap run` arguments for the `claude()` wrapper of
    /// the shell `shellPID`, which picks them up once Claude Code exits.
    public func writeHandoff(shellPID: Int32, arguments: [String]) throws {
        try fileManager.createDirectory(at: handoffDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = handoffDirectory.appendingPathComponent(String(shellPID))
        try Data((arguments.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    }

    /// Notes that `sessionID` was moved to `seat`, for its next start there.
    func noteMove(of sessionID: String, to seat: Seat) throws {
        guard let file = moveNote(sessionID) else { return }
        try fileManager.createDirectory(at: handoffDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for old in (try? fileManager.contentsOfDirectory(at: handoffDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let written = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let written, Date().timeIntervalSince(written) > 24 * 3600 { try? fileManager.removeItem(at: old) }
        }
        try Data(seat.slug.utf8).write(to: file, options: .atomic)
    }

    /// Whether `sessionID` was just moved to `seat`; true once per move.
    func takeMove(of sessionID: String, to seat: Seat) -> Bool {
        guard let file = moveNote(sessionID), readSlug(at: file) == seat.slug else { return false }
        let written = (try? fileManager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        try? fileManager.removeItem(at: file)
        return written.map { Date().timeIntervalSince($0) < 600 } ?? false
    }

    private func moveNote(_ sessionID: String) -> URL? {
        guard SessionID.isValid(sessionID) else { return nil }
        return handoffDirectory.appendingPathComponent("moved-\(sessionID)")
    }

    // MARK: - /swap command

    public var swapCommandURL: URL {
        mainSeat.configDir.appendingPathComponent("commands/swap.md")
    }

    private static let swapCommandMarker = "<!-- managed by cswap -->"
    /// Written by versions from before the rename.
    private static let legacySwapCommandMarker = "<!-- managed by cseat -->"

    /// Installs `/swap` as a user command. It runs `cswap move` while the
    /// command expands, before anything is sent to the model, so it works
    /// even when the current account is out of quota. `commands/` is shared,
    /// so every seat gets it. A hand-written swap.md is left alone.
    @discardableResult
    public func installSwapCommand() throws -> Bool {
        let url = swapCommandURL
        // Compared as bytes: a file in another encoding is the user's own.
        if let existing = try SafeFile.read(url),
           ![Self.swapCommandMarker, Self.legacySwapCommandMarker].contains(where: { existing.range(of: Data($0.utf8)) != nil }) {
            return false
        }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let command = """
        ---
        description: Continue this conversation with another account
        argument-hint: "[account]"
        allowed-tools: Bash(cswap move:*)
        disable-model-invocation: true
        ---
        \(Self.swapCommandMarker)
        !`cswap move $ARGUMENTS`

        """
        try SafeFile.write(Data(command.utf8), to: url)
        return true
    }
}
