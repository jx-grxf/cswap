import Foundation

/// Starts the real `claude` binary inside a seat.
public enum ClaudeLauncher {

    public struct NotFound: LocalizedError {
        public init() {}

        public var errorDescription: String? {
            "Couldn't find the `claude` command. Install Claude Code or add it to PATH."
        }
    }

    /// First `claude` executable on PATH, plus the native installer's
    /// default location for shells that don't have it on PATH.
    public static func claudeExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        // Tests point this at a stand-in so they never start a real login.
        if let override = environment["CSWAP_CLAUDE"], !override.isEmpty {
            return FileManager.default.isExecutableFile(atPath: override) ? override : nil
        }
        let home = NSHomeDirectory()
        let pathEntries = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        // Apps started from Finder get a minimal PATH; also try where the
        // native installer, Homebrew, npm and bun put `claude`.
        let candidates = pathEntries + [
            "\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.npm-global/bin", "\(home)/.bun/bin",
        ]
        for dir in candidates where !dir.isEmpty {
            let path = (dir as NSString).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// Variables Claude Code sets for the processes it spawns. A session
    /// started from inside another one (as `/swap` does) must not inherit
    /// them: `CLAUDE_CODE_CHILD_SESSION` alone switches transcript saving
    /// off, so `--resume` and `--continue` would lose the conversation.
    public static let sessionMarkers = [
        "AI_AGENT", "CLAUDECODE", "CLAUDE_CODE_BRIDGE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
        "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_MESSAGING_SOCKET",
        "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_SESSION_ID",
        "CLAUDE_CODE_SSE_PORT", "CLAUDE_EFFORT", "CLAUDE_ENV_FILE", "CLAUDE_PID",
        "CLAUDE_PLUGIN_DATA", "CLAUDE_PLUGIN_ROOT", "CLAUDE_PROJECT_DIR",
    ]

    /// Turns off Claude Code's "This session belongs to another account".
    static let accountDialogSwitch = "CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG"

    /// Environment for a process running in `seat`.
    public static func environment(for seat: Seat, base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        for marker in sessionMarkers { env.removeValue(forKey: marker) }
        if let dir = seat.configDirEnvironmentValue {
            env["CLAUDE_CONFIG_DIR"] = dir
        } else {
            env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        }
        return env
    }

    /// Resuming a session that `/swap` or Move just handed to this seat is
    /// the point of the move, so only that start skips Claude Code's
    /// question. Decided here and not in the shell script, because terminals
    /// opened before an update keep the old script.
    static func launchEnvironment(
        seat: Seat, arguments: [String], store: SeatStore = SeatStore(),
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = environment(for: seat, base: base)
        if let index = arguments.firstIndex(of: "--resume"), arguments.indices.contains(index + 1),
           store.takeMove(of: arguments[index + 1], to: seat) {
            env[accountDialogSwitch] = "1"
        }
        return env
    }

    /// Runs `claude` in `seat` as a child that shares this process's
    /// terminal, and waits for it. Foundation's `Process` would start it in
    /// its own process group, where an interactive TUI can't read the
    /// terminal and stalls. Returns the exit status.
    @discardableResult
    public static func run(seat: Seat, arguments: [String]) throws -> Int32 {
        guard let claude = claudeExecutable() else { throw NotFound() }
        let env = launchEnvironment(seat: seat, arguments: arguments).map { "\($0.key)=\($0.value)" }
        let argv = ([claude] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid = pid_t()
        // The caller may ignore SIGINT while it waits; the child must not
        // inherit that, or Ctrl-C can't cancel it.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGINT)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        let spawnStatus = posix_spawn(&pid, claude, nil, &attributes, argv, envp)
        guard spawnStatus == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: spawnStatus) ?? .ENOEXEC)
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return (status >> 8) & 0xff
    }

    /// Replaces the current process with `claude` running in `seat`.
    public static func exec(seat: Seat, arguments: [String]) throws -> Never {
        guard let claude = claudeExecutable() else { throw NotFound() }
        let env = launchEnvironment(seat: seat, arguments: arguments).map { "\($0.key)=\($0.value)" }

        let argv = ([claude] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup($0) } + [nil]
        execve(claude, argv, envp)
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOEXEC)
    }
}
