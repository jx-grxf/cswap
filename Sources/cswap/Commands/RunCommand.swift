import CSwapKit
import Foundation

extension CSwapCLI {
    /// Entry point for the shell integration: `cswap run --default -- args`
    /// or `cswap run <name> -- args`. The dashboard uses `cswap run --tab
    /// <name>`, which also restarts the session after /swap.
    static func run(_ args: [String]) throws {
        if args.first == "--tab" {
            exit(try TabSession(store: store).run(LaunchRequest(Array(args.dropFirst()))))
        }
        let request = try LaunchRequest(args)
        try launch(request.seat, arguments: request.arguments)
    }

    static func launch(_ seat: Seat, arguments: [String]) throws -> Never {
        syncBeforeLaunch(seat)
        try ClaudeLauncher.exec(seat: seat, arguments: arguments.map(expandShorthand))
    }

    static func syncBeforeLaunch(_ seat: Seat) {
        guard !seat.isMain else { return }
        do {
            _ = try store.sync(seat)
        } catch {
            FileHandle.standardError.write(Data("cswap: couldn't sync \(seat.slug): \(describe(error))\n".utf8))
        }
    }

    /// `--bp` is short for Claude Code's bypass-permissions flag.
    static func expandShorthand(_ argument: String) -> String {
        argument == "--bp" ? "--dangerously-skip-permissions" : argument
    }
}

/// What to start, parsed from `<name>|--default [-- claude args…]`. A handoff
/// file holds the same words, one per line.
struct LaunchRequest {
    let seat: Seat
    let arguments: [String]

    init(_ words: [String]) throws {
        guard let selector = words.first else { throw Failure("Usage: cswap run --default|<name> [-- claude args…]") }
        var rest = Array(words.dropFirst())
        if rest.first == "--" { rest.removeFirst() }
        seat = selector == "--default" ? CSwapCLI.store.seat(startingIn: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).seat : try CSwapCLI.requireSeat(selector)
        arguments = rest
    }
}

/// Does what the `claude()` shell wrapper does, for a session the dashboard
/// starts: this process stays behind as the parent of Claude Code, and when
/// /swap or Move ends the session it starts the next one in the same tab.
///
/// `SessionMover` looks for exactly that: a Claude Code process whose parent
/// is named in `CSWAP_SHELL_PID`, and leaves the next command in
/// `.handoff/<pid>`. So it works without the shell integration, too.
struct TabSession {
    let store: SeatStore

    func run(_ first: LaunchRequest) throws -> Int32 {
        let handoff = store.handoffDirectory.appendingPathComponent(String(getpid()))
        // Left over from another process with the same id.
        try? FileManager.default.removeItem(at: handoff)
        var modes = termios()
        let hasTerminal = tcgetattr(STDIN_FILENO, &modes) == 0

        var request = first
        var isContinuation = false
        while true {
            guard let claude = ClaudeLauncher.claudeExecutable() else { throw ClaudeLauncher.NotFound() }
            CSwapCLI.syncBeforeLaunch(request.seat)
            var environment = ClaudeLauncher.environment(for: request.seat)
            environment["CSWAP_SHELL_PID"] = String(getpid())
            // The moved conversation belongs to the other account on purpose.
            if isContinuation { environment["CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG"] = "1" }
            let status = try ChildProcess.run(
                claude, arguments: request.arguments.map(CSwapCLI.expandShorthand), environment: environment
            )
            guard let next = try? String(contentsOf: handoff, encoding: .utf8) else { return status }
            try FileManager.default.removeItem(at: handoff)
            if hasTerminal { tcsetattr(STDIN_FILENO, TCSADRAIN, &modes) }
            request = try LaunchRequest(next.split(separator: "\n").map(String.init))
            isContinuation = true
        }
    }

    /// Replaces this process, so nothing of the dashboard stays in memory
    /// while the session runs.
    static func exec(_ seat: Seat, store: SeatStore) throws -> Never {
        let words = [CSwapCLI.ownPath, "run", "--tab", seat.slug]
        execv(words[0], words.map { strdup($0) } + [nil])
        // The binary can be gone while an update replaces the app.
        exit(try TabSession(store: store).run(LaunchRequest([seat.slug])))
    }
}
