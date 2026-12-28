import Darwin
import Foundation

/// Moves a running Claude Code session to another seat: the running process
/// ends and the same conversation resumes in the target seat.
///
/// No credential is touched. Transcripts are shared between seats, so
/// `claude --resume <id>` in the target seat picks up the conversation.
public struct SessionMover: Sendable {

    public enum MoveError: LocalizedError {
        case notInSession
        case noClaudeProcess
        case sameSeat(String)
        case notLoggedIn(String)
        case sameAccount(String, String)
        case noOtherSeat
        /// The account that has room first, and when.
        case allAtLimit(next: String?, at: Date?)
        case windowDidNotOpen

        public var errorDescription: String? {
            switch self {
            case .notInSession:
                return "Run this inside a Claude Code session: type /swap there (or !cswap move <name>)."
            case .noClaudeProcess:
                return "Couldn't find the Claude Code process of this session."
            case let .sameSeat(slug):
                return "This session already runs with \(slug)."
            case let .sameAccount(slug, email):
                return "\(slug) is logged in to the same account (\(email)), so there's nothing to switch to. Log it in with its own account: cswap login \(slug) --email <address>"
            case let .notLoggedIn(slug):
                return "\(slug) isn't logged in yet. Run: cswap login \(slug)"
            case .noOtherSeat:
                return "There's no other logged-in account to move to. Add one with: cswap add <name>"
            case let .allAtLimit(next, date):
                let first = next.flatMap { name in
                    date.map { " \(name) is the first with room again, \($0.formatted(.relative(presentation: .numeric)))." }
                } ?? ""
                return "Every other account is at its limit too.\(first) To move anyway, name one: /swap \(next ?? "<account>")"
            case .windowDidNotOpen:
                return "No new terminal window opened, so the session was left running where it is."
            }
        }
    }

    /// How the session continues after the old process ends.
    public enum Handoff: Sendable {
        /// The zsh `claude()` wrapper in the same terminal tab restarts it.
        case sameTab
        /// A new terminal window resumes it (sessions started without the wrapper).
        case newWindow
    }

    public let store: SeatStore
    public let environment: [String: String]
    var reader = SeatCredentialReader()
    var openWindow: @Sendable (_ command: String, _ workingDirectory: String?) throws -> Void = {
        try TerminalLauncher.run($0, workingDirectory: $1)
    }
    /// A cold terminal app and a slow shell startup file both fit in here.
    var windowTimeout: TimeInterval = 20

    public init(store: SeatStore = SeatStore(), environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.store = store
        self.environment = environment
    }

    /// The seat the calling session runs in, from its inherited environment.
    public func currentSeat() -> Seat {
        guard let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty else { return store.mainSeat }
        let path = URL(fileURLWithPath: dir).standardizedFileURL.path
        return store.seats().first { $0.configDir.path == path } ?? store.mainSeat
    }

    /// The named seat, or else the default seat while it has room, or else
    /// the one `AccountPicker` finds best — never the current one or one that
    /// shares its login.
    public func target(named slug: String?, usage: [String: UsageSnapshot]) throws -> Seat {
        let current = currentSeat()
        if let slug {
            guard let seat = store.seat(named: slug) else { throw SeatStore.SeatError.notFound(slug) }
            guard seat != current else { throw MoveError.sameSeat(slug) }
            guard reader.credentials(for: seat) != nil else { throw MoveError.notLoggedIn(slug) }
            return seat
        }
        let here = Account(seat: current, email: store.profile(of: current)?.email, isLoggedIn: true)
        let others = store.seats().filter { $0 != current }.compactMap { seat -> Account? in
            guard reader.credentials(for: seat) != nil else { return nil }
            let account = Account(seat: seat, email: store.profile(of: seat)?.email, isLoggedIn: true)
            return here.sharesLogin(with: account) ? nil : account
        }
        guard !others.isEmpty else { throw MoveError.noOtherSeat }

        let policy = SettingsStore(seats: store).load().limits
        let readings = usage.filter { slug, snapshot in
            others.first { $0.id == slug }.map { snapshot.belongs(to: $0.email) } ?? false
        }
        let preferred = store.defaultSeat()
        if others.contains(where: { $0.seat == preferred }), !AccountPicker.isExhausted(readings[preferred.slug], policy: policy) {
            return preferred
        }
        if let best = AccountPicker.best(among: others, usage: readings, policy: policy) { return best.seat }
        // An account that never ran has no reading, and nothing used either.
        guard let unknown = others.first(where: { readings[$0.id] == nil }) else {
            let next = others
                .compactMap { other in AccountPicker.roomReturns(readings[other.id], policy: policy).map { (other.id, $0) } }
                .min { $0.1 < $1.1 }
            throw MoveError.allAtLimit(next: next?.0, at: next?.1)
        }
        return unknown.seat
    }

    /// Refuses a move between two seats logged in to the same claude.ai
    /// account — it would restart the session on the same quota.
    public func checkDifferentAccount(_ target: Seat, from source: Seat? = nil) throws {
        let current = source ?? currentSeat()
        guard let mine = store.profile(of: current)?.email,
              let theirs = store.profile(of: target)?.email,
              mine.caseInsensitiveCompare(theirs) == .orderedSame else { return }
        throw MoveError.sameAccount(target.slug, theirs)
    }

    /// Ends this session's Claude Code process and resumes the conversation
    /// in `target`. `cliPath` is used for the new-window fallback, which
    /// waits until the window has opened.
    public func move(to target: Seat, cliPath: String) throws -> Handoff {
        try checkDifferentAccount(target)
        guard let claude = ProcessTable.current().claudeAncestor(of: getpid()) else {
            throw MoveError.noClaudeProcess
        }
        // After /clear or /resume the process continues another conversation
        // than the one its environment was started with; its record is current.
        let recorded = store.runningSessions(of: currentSeat()).first { $0.pid == claude.pid }?.sessionId
        guard let sessionID = recorded ?? environment["CLAUDE_CODE_SESSION_ID"], !sessionID.isEmpty else {
            throw MoveError.notInSession
        }
        return try handOff(
            claude: claude, sessionID: sessionID,
            shellPID: Self.shellPID(in: environment),
            workingDirectory: ProcessTable.workingDirectory(of: claude.pid),
            to: target, cliPath: cliPath
        )
    }

    /// Moves a session from outside it, as the menu bar app does. The
    /// handoff is the same as `/swap`: the tab's `claude()` wrapper restarts
    /// it when the wrapper started it, otherwise a new window resumes it.
    public func move(_ session: RunningSession, to target: Seat, cliPath: String) throws -> Handoff {
        guard let source = store.seat(named: session.seatSlug) else {
            throw SeatStore.SeatError.notFound(session.seatSlug)
        }
        guard source != target else { throw MoveError.sameSeat(target.slug) }
        guard reader.credentials(for: target) != nil else { throw MoveError.notLoggedIn(target.slug) }
        try checkDifferentAccount(target, from: source)
        // The record can outlive its process and the PID can be reused;
        // only ever signal a Claude Code process.
        guard let claude = ProcessTable.current().entries[session.pid], claude.isClaude else {
            throw MoveError.noClaudeProcess
        }
        return try handOff(
            claude: claude, sessionID: session.sessionId,
            shellPID: Self.shellPID(in: ProcessTable.environment(of: claude.pid)),
            workingDirectory: session.cwd ?? ProcessTable.workingDirectory(of: claude.pid),
            to: target, cliPath: cliPath
        )
    }

    /// PID of the shell whose wrapper started a session; sessions from
    /// before the rename carry the old variable name.
    static func shellPID(in environment: [String: String]) -> Int32? {
        (environment["CSWAP_SHELL_PID"] ?? environment["CSEAT_SHELL_PID"]).flatMap(Int32.init)
    }

    /// How `move(_:to:cliPath:)` would continue `session`.
    public func handoffKind(for session: RunningSession) -> Handoff {
        guard let claude = ProcessTable.current().entries[session.pid],
              let shellPID = Self.shellPID(in: ProcessTable.environment(of: session.pid)),
              claude.ppid == shellPID else { return .newWindow }
        return .sameTab
    }

    func handOff(
        claude: ProcessTable.Entry, sessionID: String, shellPID: Int32?,
        workingDirectory: String?, to target: Seat, cliPath: String
    ) throws -> Handoff {
        guard claude.pid > 1 else { throw MoveError.noClaudeProcess }
        let words = [target.slug, "--", "--resume", sessionID]
        try store.noteMove(of: sessionID, to: target)

        if let shellPID, claude.ppid == shellPID {
            try store.writeHandoff(shellPID: shellPID, arguments: words)
            Self.end(claude)
            return .sameTab
        }

        // Whoever deletes the ticket decides: the new window by starting, or
        // this process by giving up. Only then does the old session end.
        let ticket = store.handoffDirectory.appendingPathComponent("window-\(UUID().uuidString)")
        try Data().write(to: ticket)
        do {
            try openWindow(Self.windowCommand(words: words, ticket: ticket.path, oldPID: claude.pid, cliPath: cliPath), workingDirectory)
        } catch {
            try? FileManager.default.removeItem(at: ticket)
            throw error
        }
        guard TerminalLauncher.dryRunPath != nil || wasTaken(ticket) else { throw MoveError.windowDidNotOpen }
        Self.end(claude)
        return .newWindow
    }

    /// Looks once more: while the window opened the session can have ended and
    /// its PID can have gone to another process.
    private static func end(_ claude: ProcessTable.Entry) {
        guard let current = ProcessTable.current().entries[claude.pid], current.ppid == claude.ppid, current.isClaude else { return }
        ProcessSignal.send(SIGTERM, to: claude.pid)
    }

    private func wasTaken(_ ticket: URL) -> Bool {
        let deadline = Date().addingTimeInterval(windowTimeout)
        while Date() < deadline {
            if access(ticket.path, F_OK) != 0 { return true }
            usleep(50_000)
        }
        return unlink(ticket.path) != 0
    }

    /// Runs through the shell integration when it is loaded, so a later
    /// /swap in that window stays in the same tab. Waits for the old process,
    /// which still writes to the transcript while it exits.
    static func windowCommand(words: [String], ticket: String, oldPID: Int32, cliPath: String) -> String {
        let next = words.map(TerminalLauncher.shellQuoted).joined(separator: " ")
        return "if command rm \(TerminalLauncher.shellQuoted(ticket)) 2>/dev/null; then "
            + "for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do kill -0 \(oldPID) 2>/dev/null || break; sleep 0.5; done; "
            + "if typeset -f _cswap_session >/dev/null; then _cswap_session \(next); "
            + "else \(TerminalLauncher.shellQuoted(cliPath)) run \(next); fi; "
            + "else echo 'cswap: this window opened too late; the session still runs in its old place.'; fi"
    }
}

/// A snapshot of `ps`, enough to walk up from this process to its Claude Code.
struct ProcessTable {
    struct Entry {
        let pid: Int32
        let ppid: Int32
        let argv0: String

        var isClaude: Bool {
            // `ps` separates arguments by spaces, so a home folder with one
            // cuts the path short; the kernel knows where it ends.
            Self.isClaude(argv0) || DesktopProfileStore.arguments(of: pid)?.first.map(Self.isClaude) == true
        }

        private static func isClaude(_ path: String) -> Bool {
            (path as NSString).lastPathComponent == "claude" || path.contains("/claude/versions/")
        }
    }

    let entries: [Int32: Entry]

    static func current() -> ProcessTable {
        let output = Subprocess.run("/bin/ps", ["-axo", "pid=,ppid=,args="])
        guard output.succeeded else { return ProcessTable(entries: [:]) }

        var entries: [Int32: Entry] = [:]
        for line in output.text.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { continue }
            let argv0 = fields[2].split(separator: " ").first.map(String.init) ?? ""
            entries[pid] = Entry(pid: pid, ppid: ppid, argv0: argv0)
        }
        return ProcessTable(entries: entries)
    }

    /// Current directory of `pid`, or nil when macOS won't say.
    static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// Environment of another process of this user, from `KERN_PROCARGS2`:
    /// argc, the executable path, padding, argv, then the environment.
    static func environment(of pid: Int32) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [:] }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        func skipString() { while index < size, buffer[index] != 0 { index += 1 } }
        func skipNULs() { while index < size, buffer[index] == 0 { index += 1 } }

        skipString()
        skipNULs()
        for _ in 0..<max(argc, 0) {
            skipString()
            index += 1
        }

        var env: [String: String] = [:]
        while index < size, buffer[index] != 0 {
            let start = index
            skipString()
            let entry = String(decoding: buffer[start..<index], as: UTF8.self)
            if let equals = entry.firstIndex(of: "=") {
                env[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
            }
            index += 1
        }
        return env
    }

    /// Nearest ancestor that is a Claude Code CLI process.
    func claudeAncestor(of pid: Int32) -> Entry? {
        var current = entries[pid]?.ppid
        var hops = 0
        while let pid = current, pid > 1, hops < 32 {
            guard let entry = entries[pid] else { return nil }
            if entry.isClaude { return entry }
            current = entry.ppid
            hops += 1
        }
        return nil
    }
}
