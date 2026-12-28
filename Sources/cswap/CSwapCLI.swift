import CSwapKit
import Foundation

/// `cswap`: run several Claude Code accounts side by side.
@main
struct CSwapCLI {
    static let store = SeatStore()

    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else {
            if Terminal.isInteractive { openDashboard(DashboardStart()) }
            await list(force: false)
            return
        }
        let command = args.removeFirst()

        do {
            switch command {
            case "list", "ls", "status":
                await list(force: args.contains("--refresh"))
            case "use":
                try use(try requireSeat(args.first))
            case "default":
                if let name = args.first {
                    try use(try requireSeat(name))
                } else {
                    showDefault()
                }
            case "best":
                try await best()
            case "move", "swap":
                let name = args.first.flatMap { $0.hasPrefix("-") ? nil : $0 }
                if let pid = option("--pid", in: args) {
                    try move(pid: pid, to: name)
                } else {
                    try await move(name)
                }
            case "sessions":
                sessions()
            case "stats":
                await stats(args)
            case "desktop":
                try desktop(args)
            case "add":
                try add(args)
            case "login":
                try login(try requireSeat(args.first), email: option("--email", in: args))
            case "remove", "rm":
                try remove(try requireSeat(args.first), confirmed: args.contains("--yes") || args.contains("-y"))
            case "folder":
                try folder(args)
            case "config":
                try await config(args)
            case "hook":
                hook(args)
            case "sync":
                sync()
            case "setup":
                try setup(interactive: !(args.contains("--yes") || args.contains("-y")) && isatty(STDIN_FILENO) == 1)
            case "doctor":
                doctor()
            case "run":
                try run(args)
            case "version", "--version", "-v":
                print("cswap \(version)")
            case "help", "-h", "--help":
                print(usage)
            default:
                guard let seat = store.seat(named: command) else {
                    fail("No account or command named \u{201C}\(command)\u{201D}. Accounts: \(accountNames). See: cswap help")
                }
                try launch(seat, arguments: args)
            }
        } catch {
            fail(describe(error))
        }
    }
}
