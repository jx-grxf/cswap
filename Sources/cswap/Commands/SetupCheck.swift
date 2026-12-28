import CSwapKit
import Foundation

/// One part of the setup, as `cswap doctor` and the dashboard show it.
struct SetupCheck: Equatable {
    var name: String
    var passed: Bool
    var detail: String
    var fix: String?

    static func all(store: SeatStore) -> [SetupCheck] {
        let claude = ClaudeLauncher.claudeExecutable()
        let shell = ShellIntegration(store: store)
        let hasSwap = FileManager.default.fileExists(atPath: store.swapCommandURL.path)
        return [
            SetupCheck(
                name: "Claude Code", passed: claude != nil,
                detail: claude.map(CSwapCLI.abbreviate) ?? "not found",
                fix: claude == nil ? "Install it from https://claude.ai/install.sh" : nil
            ),
            command(CSwapCLI.linkedCommandPath),
            SetupCheck(
                name: "Shell", passed: shell.isInstalled,
                detail: shell.isInstalled ? "\(shell.loginShellName) loads \(CSwapCLI.abbreviate(shell.scriptURL.path))" : "not set up",
                fix: shell.isInstalled ? nil : "Run: cswap setup"
            ),
            SetupCheck(
                name: "/swap", passed: hasSwap,
                detail: hasSwap ? CSwapCLI.abbreviate(store.swapCommandURL.path) : "not installed",
                fix: hasSwap ? nil : "Run: cswap setup"
            ),
        ]
    }

    private static func command(_ path: String) -> SetupCheck {
        let shown = CSwapCLI.abbreviate(path)
        if FileManager.default.isExecutableFile(atPath: path) {
            return SetupCheck(name: "Command", passed: true, detail: shown)
        }
        // `fileExists` follows links; a link alone means its target is gone.
        let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        return SetupCheck(
            name: "Command", passed: false,
            detail: target.map { "\(shown) points to \(CSwapCLI.abbreviate($0)), which is gone" } ?? "\(shown) is missing",
            fix: "Run setup again from the app or its cswap binary"
        )
    }
}
