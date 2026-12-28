import AppKit
import Foundation

/// Runs a shell command in a new terminal window: Ghostty when installed,
/// Terminal.app otherwise. The window stays open as a normal shell after the
/// command exits.
public enum TerminalLauncher {

    public struct OpenFailed: LocalizedError {
        let detail: String

        public var errorDescription: String? {
            "Couldn't open a terminal window." + (detail.isEmpty ? "" : " \(detail)")
        }
    }

    /// Tests run the script in place instead of opening a window.
    static var dryRunPath: String? {
        ProcessInfo.processInfo.environment["CSWAP_TERMINAL_SCRIPT"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The user's login shell when it runs our scripts (zsh or bash),
    /// otherwise zsh, which every Mac has.
    static var shell: String {
        let login = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        let name = (login as NSString).lastPathComponent
        guard ["zsh", "bash"].contains(name), FileManager.default.isExecutableFile(atPath: login) else { return "/bin/zsh" }
        return login
    }

    /// Throws when macOS can't open the window. Blocks for a moment, so call
    /// it off the main thread.
    ///
    /// - Parameter workingDirectory: folder the window starts in; Claude
    ///   Code keys project memory and instructions to it.
    public static func run(_ command: String, workingDirectory: String? = nil) throws {
        // The window inherits the caller's environment. When that caller runs
        // inside Claude Code, drop its session markers first.
        var parts = ["unset " + ClaudeLauncher.sessionMarkers.joined(separator: " ")]
        if let workingDirectory { parts.append("cd \(shellQuoted(workingDirectory))") }
        parts.append(command)
        let script = parts.joined(separator: "; ") + "; exec \(shellQuoted(shell)) -il"
        if let dryRun = dryRunPath {
            try Data(script.utf8).write(to: URL(fileURLWithPath: dryRun))
            return
        }
        let ghostty = URL(fileURLWithPath: "/Applications/Ghostty.app")
        if FileManager.default.fileExists(atPath: ghostty.path) {
            // `open` hands its environment to the new Ghostty process, and
            // every later tab in it inherits that. Start it clean.
            let result = Subprocess.run(
                "/usr/bin/open", ["-na", ghostty.path, "--args", "-e", shell, "-ilc", script],
                environment: cleanEnvironment(), timeout: 15
            )
            guard result.succeeded else {
                throw OpenFailed(detail: result.errorText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return
        }

        // Terminal.app runs `.command` files in a new window.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-swap-\(UUID().uuidString).command")
        let contents = "#!\(shell) -il\nrm -f \(shellQuoted(file.path))\n\(script)\n"
        try Data(contents.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        guard NSWorkspace.shared.open(file) else {
            try? FileManager.default.removeItem(at: file)
            throw OpenFailed(detail: "")
        }
    }

    static func cleanEnvironment(_ base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        for key in ClaudeLauncher.sessionMarkers + ["CLAUDE_CONFIG_DIR", "CSWAP_SHELL_PID", "CSEAT_SHELL_PID"] {
            env.removeValue(forKey: key)
        }
        return env
    }

    public static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
