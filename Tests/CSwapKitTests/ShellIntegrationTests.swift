import Foundation
import Testing
@testable import CSwapKit

struct ShellIntegrationTests {
    let home: TestHome
    let store: SeatStore

    init() throws {
        home = try TestHome()
        store = home.store
    }

    private var cli: String { home.url.appendingPathComponent(".local/bin/cswap").path }

    private func integration(shell: String = "/bin/zsh") -> ShellIntegration {
        ShellIntegration(store: store, environment: ["SHELL": shell, "CSWAP_HOME": home.url.path])
    }

    private func writeTool(_ script: String, to path: String) throws {
        let file = try home.write("#!/bin/bash\n" + script, to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    // MARK: Startup files

    @Test func startupFileInAnotherEncodingKeepsItsBytes() throws {
        let original = Data("alias x='gr\u{FC}n'".unicodeScalars.map { UInt8($0.value) }) + Data([0xFF, 0x0A, 0x0A])
        let file = try home.write(original, to: ".zshrc")
        let report = try integration().install(cliPath: cli)

        let updated = try Data(contentsOf: file)
        #expect(updated.starts(with: original.dropLast(2)))
        #expect(updated.range(of: Data("shell.sh".utf8)) != nil)
        #expect(report.backups.count == 1)
        #expect(try Data(contentsOf: URL(fileURLWithPath: report.backups[0])) == original)
    }

    @Test func unreadableStartupFileIsLeftAlone() throws {
        let file = try home.write("secret", to: ".zshrc")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        #expect(throws: SafeFile.Unreadable.self) { try integration().install(cliPath: cli) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try home.text(".zshrc") == "secret")
    }

    @Test func linkedDotfileStaysALinkEvenBeforeItExists() throws {
        try home.folder("dotfiles")
        try home.link(".zshrc", to: home.url.appendingPathComponent("dotfiles/zshrc"))
        try integration().install(cliPath: cli)
        #expect(home.isLink(".zshrc"))
        #expect(try home.text("dotfiles/zshrc").contains("shell.sh"))
    }

    @Test func secondInstallChangesNothing() throws {
        try home.write("export A=1\n", to: ".zshrc")
        try integration().install(cliPath: cli)
        let once = try home.text(".zshrc")
        let report = try integration().install(cliPath: cli)
        #expect(report.changedFiles.isEmpty && report.backups.isEmpty)
        #expect(try home.text(".zshrc") == once)
        #expect(once.hasPrefix("export A=1\n\n# cswap"))
    }

    @Test func linesFromBeforeTheRenameAreReplaced() throws {
        try home.write("a\n" + ShellIntegration.legacyLines.joined(separator: "\n") + "\nb\n", to: ".zshrc")
        try integration().install(cliPath: cli)
        let text = try home.text(".zshrc")
        #expect(text.hasPrefix("a\nb\n\n# cswap"))
        #expect(!text.contains("claude-seats"))
    }

    @Test func danglingCommandIsNotInstalled() throws {
        try integration().install(cliPath: cli)
        #expect(!integration().isInstalled)
        try writeTool("", to: "App/cswap")
        try home.link(".local/bin/cswap", to: home.url.appendingPathComponent("App/cswap"))
        #expect(integration().isInstalled)
        try FileManager.default.removeItem(at: home.url.appendingPathComponent("App/cswap"))
        #expect(!integration().isInstalled)
    }

    // MARK: The script in real shells

    static let shells = [["/bin/zsh", "-f"], ["/bin/bash", "--norc", "--noprofile"]]

    /// `cswap` stand-in: logs its arguments and, on the first call, leaves a
    /// handoff like `/swap` does.
    private func run(_ command: String, in shell: [String], handOff: Bool = false, environment: [String: String] = [:]) throws -> (log: [String], output: Subprocess.Output) {
        try writeTool("""
        { printf '%s' "shell=${CSWAP_SHELL_PID:+set}"; printf ' [%s]' "$@"; echo; } >> "$HOME/log"
        if [ -n "$HAND_OFF" ] && [ ! -f "$HOME/moved" ]; then
          touch "$HOME/moved"
          printf 'client\\n--\\n--resume\\nid with space\\n' > "\(store.handoffDirectory.path)/$CSWAP_SHELL_PID"
        fi
        exit 7
        """, to: ".local/bin/cswap")
        try writeTool("printf 'real [%s]\\n' \"$@\" >> \"$HOME/log\"", to: "bin/claude")
        try home.folder(".cswap/.handoff")
        try integration().writeScript(cliPath: cli)

        var env = ["HOME": home.url.path, "PATH": home.url.appendingPathComponent("bin").path + ":/usr/bin:/bin"]
        if handOff { env["HAND_OFF"] = "1" }
        env.merge(environment) { _, new in new }
        let script = ". '\(integration().scriptURL.path)' || exit 99\n\(command)"
        let output = Subprocess.run(shell[0], Array(shell.dropFirst()) + ["-c", script], environment: env)
        return (((try? home.text("log")) ?? "").split(separator: "\n").map(String.init), output)
    }

    @Test(arguments: shells)
    func claudeStartsTheDefaultAndKeepsArguments(_ shell: [String]) throws {
        let (log, output) = try run("claude -p 'two words' '' '*'", in: shell)
        #expect(log == ["shell=set [run] [--default] [--] [-p] [two words] [] [*]"])
        #expect(output.exitCode == 7)
        #expect(output.errorText.isEmpty)
    }

    @Test(arguments: shells)
    func handoffRestartsInTheSameTab(_ shell: [String]) throws {
        let (log, output) = try run("claude", in: shell, handOff: true)
        #expect(log == ["shell=set [run] [--default] [--]", "shell=set [run] [client] [--] [--resume] [id with space]"])
        #expect(output.exitCode == 7)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.handoffDirectory.path).isEmpty)
    }

    @Test(arguments: shells)
    func leftoverHandoffIsNotResumed(_ shell: [String]) throws {
        let leftover = "printf 'work\\n--\\n--resume\\nforeign\\n' > '\(store.handoffDirectory.path)'/$$"
        let (log, _) = try run("\(leftover)\nclaude", in: shell)
        #expect(log == ["shell=set [run] [--default] [--]"])
    }

    @Test(arguments: shells)
    func explicitConfigDirectoryWins(_ shell: [String]) throws {
        #expect(try run("claude a", in: shell, environment: ["CLAUDE_CONFIG_DIR": "/x"]).log == ["real [a]"])
    }

    @Test(arguments: shells)
    func accountsGoThroughTheWrapperAndCommandsDoNot(_ shell: [String]) throws {
        let (log, _) = try run("cswap work --bp\ncswap stats --json\ncswap hook limit\ncswap", in: shell)
        #expect(log == ["shell=set [run] [work] [--] [--bp]", "shell= [stats] [--json]", "shell= [hook] [limit]", "shell= []"])
    }

    @Test(arguments: shells)
    func claudeWorksWithoutCSwap(_ shell: [String]) throws {
        let (log, _) = try run("rm '\(cli)'\nclaude a", in: shell)
        #expect(log == ["real [a]"])
    }
}
