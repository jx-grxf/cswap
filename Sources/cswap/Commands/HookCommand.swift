import CSwapKit
import Darwin
import Foundation

extension CSwapCLI {
    /// Claude Code waits for its hooks and shows what they print, so this one
    /// says nothing, never fails and gives up on slow input.
    static func hook(_ args: [String]) -> Never {
        if args.first == "limit" {
            // Even a disk that hangs must not hold up the session.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { _exit(0) }
            _ = try? LimitEventStore(seats: store).record(hookInput: readHookInput(), environment: ProcessInfo.processInfo.environment)
        }
        exit(0)
    }

    private static func readHookInput(limit: Int = 1 << 20, timeout: TimeInterval = 1) -> Data {
        guard isatty(STDIN_FILENO) == 0 else { return Data() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let deadline = Date().addingTimeInterval(timeout)
        while data.count < limit {
            var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(max(0, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}
