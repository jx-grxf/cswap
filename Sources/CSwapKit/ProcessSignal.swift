import Darwin

enum ProcessSignal {
    /// Signals one process. 0 and negative numbers would reach whole process
    /// groups or everything the user runs, and 1 is launchd.
    @discardableResult
    static func send(_ signal: Int32, to pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        return kill(pid, signal) == 0
    }

    static func isRunning(_ pid: pid_t) -> Bool { send(0, to: pid) }
}
