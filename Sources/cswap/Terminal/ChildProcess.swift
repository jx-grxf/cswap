import Darwin

/// Runs a program in this terminal and waits for it, like a shell does for a
/// foreground job.
enum ChildProcess {
    /// Its process id while it runs, for the SIGTERM handler.
    /// A signal handler can take no lock; it only reads this one word.
    nonisolated(unsafe) private static var running: pid_t = 0

    /// Returns the exit status, 128 plus the signal when one ended it.
    static func run(_ executable: String, arguments: [String], environment: [String: String]) throws -> Int32 {
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))

        // Ctrl-C and Ctrl-\ belong to the program in front; SIGTERM is passed on.
        signal(SIGINT, SIG_IGN)
        signal(SIGQUIT, SIG_IGN)
        signal(SIGTERM) { _ in if ChildProcess.running > 0 { kill(ChildProcess.running, SIGTERM) } }
        defer { for number in [SIGINT, SIGQUIT, SIGTERM] { signal(number, SIG_DFL) } }

        var pid = pid_t()
        let failure = posix_spawn(&pid, executable, nil, &attributes, argv, envp)
        guard failure == 0 else { throw POSIXFailure(code: failure) }
        running = pid
        defer { running = 0 }

        var status: Int32 = 0
        while true {
            guard waitpid(pid, &status, WUNTRACED) != -1 else {
                if errno == EINTR { continue }
                throw POSIXFailure(code: errno)
            }
            let low = status & 0x7F
            if low == 0x7F {
                // The program suspended itself. Stop as well, or the shell
                // would wait for a job that does nothing.
                kill(getpid(), SIGSTOP)
                kill(pid, SIGCONT)
                continue
            }
            return low == 0 ? (status >> 8) & 0xFF : 128 + low
        }
    }
}

struct POSIXFailure: Error, CustomStringConvertible {
    let code: Int32
    var description: String { String(cString: strerror(code)) }
}
