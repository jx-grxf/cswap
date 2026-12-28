import Darwin
import Foundation

/// The terminal as a full-screen surface: raw mode, alternate screen, signals
/// and waiting for input. Knows nothing about what is drawn.
///
/// Whatever ends the process, `leave` or the signal handlers below put the
/// terminal back.
final class Terminal {
    enum Event {
        case input([UInt8])
        case resized
        /// Back from a pause; the screen has to be drawn in full.
        case resumed
        case woken
        /// A signal asked the process to end, or the terminal is gone.
        case terminated(signal: Int32)
    }

    static let isInteractive = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
        && !["", "dumb"].contains(ProcessInfo.processInfo.environment["TERM"] ?? "")

    /// macOS terminals are UTF-8 unless the locale says otherwise.
    static let supportsUnicode: Bool = {
        let environment = ProcessInfo.processInfo.environment
        if environment["CSWAP_ASCII"].map({ !$0.isEmpty }) == true { return false }
        let locale = ["LC_ALL", "LC_CTYPE", "LANG"].compactMap { environment[$0] }.first { !$0.isEmpty }
        guard let locale = locale?.lowercased() else { return true }
        return locale.contains("utf-8") || locale.contains("utf8")
    }()

    private let wakePipe: (read: Int32, write: Int32)

    init() {
        var ends: [Int32] = [-1, -1]
        pipe(&ends)
        for end in ends {
            _ = fcntl(end, F_SETFL, O_NONBLOCK)
            _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        }
        wakePipe = (ends[0], ends[1])
        TerminalRestore.pipe = ends[1]
    }

    var size: (columns: Int, rows: Int) {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0, size.ws_row > 0 else { return (80, 24) }
        return (Int(size.ws_col), Int(size.ws_row))
    }

    // MARK: - Mode

    func enter() {
        guard !TerminalRestore.active else { return }
        tcgetattr(STDIN_FILENO, &TerminalRestore.original)
        var raw = TerminalRestore.original
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL | INLCR | IGNCR | BRKINT | INPCK | ISTRIP)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        TerminalRestore.active = true
        TerminalRestore.installHandlers()
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        // Alternate screen, no cursor, no wrapping, bracketed paste.
        write("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l\u{1B}[?2004h")
    }

    func leave() {
        guard TerminalRestore.active else { return }
        TerminalRestore.restore()
        TerminalRestore.removeHandlers()
    }

    /// Hands the terminal to `body`, then takes it back.
    func suspended<T>(_ body: () -> T) -> T {
        leave()
        defer { enter() }
        return body()
    }

    /// Ctrl-Z: stops the whole job, as the shell expects, and returns after `fg`.
    func stop() {
        leave()
        kill(0, SIGTSTP)
        enter()
    }

    func write(_ text: String) {
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let count = bytes.withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
            if count > 0 {
                bytes = bytes.dropFirst(count)
            } else if errno == EAGAIN {
                var descriptor = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
                poll(&descriptor, 1, 1000)
            } else if errno != EINTR {
                return
            }
        }
    }

    // MARK: - Waiting

    /// Safe from any thread.
    func wake() {
        var byte: UInt8 = 0
        _ = Darwin.write(wakePipe.write, &byte, 1)
    }

    /// Sleeps until something happens; empty after `timeout`.
    func wait(timeout: TimeInterval) -> [Event] {
        var descriptors = [
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakePipe.read, events: Int16(POLLIN), revents: 0),
        ]
        guard poll(&descriptors, 2, Int32(max(0, timeout * 1000).rounded(.up))) > 0 else { return [] }

        var events: [Event] = []
        if descriptors[1].revents != 0 {
            for value in Set(readBytes(wakePipe.read).bytes).sorted() {
                switch Int32(value) {
                case 0: events.append(.woken)
                case SIGWINCH: events.append(.resized)
                case SIGCONT:
                    // After an outside SIGSTOP the shell has reset the modes.
                    TerminalRestore.restore()
                    enter()
                    events.append(.resumed)
                case SIGTSTP:
                    stop()
                    events.append(.resumed)
                default: events.append(.terminated(signal: Int32(value)))
                }
            }
        }
        if descriptors[0].revents != 0 {
            let (bytes, error) = readBytes(STDIN_FILENO)
            if !bytes.isEmpty {
                events.append(.input(bytes))
            } else if error != EINTR, error != EAGAIN {
                events.append(.terminated(signal: SIGHUP))
            }
        }
        return events
    }

    private func readBytes(_ descriptor: Int32) -> (bytes: [UInt8], error: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(descriptor, &buffer, buffer.count)
        let error = count < 0 ? errno : 0
        return (count > 0 ? Array(buffer[..<count]) : [], error)
    }
}

/// State the signal handlers need. A handler may only make calls that are
/// safe there: `write`, `tcsetattr`, `signal` and `kill`.
private enum TerminalRestore {
    nonisolated(unsafe) static var original = termios()
    nonisolated(unsafe) static var active = false
    nonisolated(unsafe) static var pipe: Int32 = -1

    private static let reset = Array("\u{1B}[?2004l\u{1B}[?7h\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l".utf8)
    nonisolated(unsafe) private static let resetBytes: UnsafeMutableBufferPointer<UInt8> = {
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: reset.count)
        _ = buffer.initialize(from: reset)
        return buffer
    }()

    private static let forwarded = [SIGWINCH, SIGCONT, SIGTSTP, SIGINT, SIGQUIT, SIGTERM, SIGHUP]
    private static let crashes = [SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGBUS, SIGSEGV]

    static func restore() {
        guard active else { return }
        active = false
        _ = Darwin.write(STDOUT_FILENO, resetBytes.baseAddress, resetBytes.count)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    }

    static func installHandlers() {
        _ = resetBytes
        _ = atExit
        for number in forwarded {
            signal(number) { number in
                var byte = UInt8(truncatingIfNeeded: number)
                _ = Darwin.write(TerminalRestore.pipe, &byte, 1)
            }
        }
        for number in crashes {
            signal(number) { number in
                TerminalRestore.restore()
                signal(number, SIG_DFL)
                kill(getpid(), number)
            }
        }
    }

    static func removeHandlers() {
        for number in forwarded + crashes { signal(number, SIG_DFL) }
    }

    private static let atExit: Void = {
        atexit { TerminalRestore.restore() }
    }()
}
