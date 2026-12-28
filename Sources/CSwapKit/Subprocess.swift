import Foundation

/// Runs a tool to its end, with a time limit. Output is read while the tool
/// runs, so one that fills a pipe can't block itself and us.
public struct Subprocess: Sendable {
    public struct Output: Sendable {
        public var stdout: Data
        public var stderr: Data
        /// -1 when the tool couldn't start or ran into the time limit.
        public var exitCode: Int32
        public var timedOut = false

        public var succeeded: Bool { exitCode == 0 }
        public var text: String { String(decoding: stdout, as: UTF8.self) }
        public var errorText: String { String(decoding: stderr, as: UTF8.self) }
    }

    /// Blocks the calling thread; don't call it on the main thread.
    public static func run(
        _ executable: String, _ arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval = 10
    ) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let out = Collector()
        let err = Collector()
        process.standardOutput = out.pipe
        process.standardError = err.pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        out.start()
        err.start()
        do {
            try process.run()
        } catch {
            out.stop()
            err.stop()
            return Output(stdout: Data(), stderr: Data(error.localizedDescription.utf8), exitCode: -1)
        }

        let deadline = DispatchTime.now() + timeout
        let timedOut = exited.wait(timeout: deadline) == .timedOut
        if timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                ProcessSignal.send(SIGKILL, to: process.processIdentifier)
            }
        }
        // A background child of the tool can hold the pipe open after the
        // tool itself is gone; don't wait for that one.
        return Output(
            stdout: out.finish(within: timedOut ? 0 : 1), stderr: err.finish(within: timedOut ? 0 : 1),
            exitCode: timedOut ? -1 : process.terminationStatus, timedOut: timedOut
        )
    }

    private final class Collector: @unchecked Sendable {
        let pipe = Pipe()
        private let lock = NSLock()
        private let ended = DispatchSemaphore(value: 0)
        private var data = Data()

        func start() {
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    ended.signal()
                } else {
                    lock.withLock { data.append(chunk) }
                }
            }
        }

        func stop() { pipe.fileHandleForReading.readabilityHandler = nil }

        func finish(within seconds: TimeInterval) -> Data {
            _ = ended.wait(timeout: .now() + seconds)
            stop()
            return lock.withLock { data }
        }
    }
}
