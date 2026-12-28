import Foundation

/// The shell side of cswap: a script that makes plain `claude` start the
/// default account and lets `/swap` restart a session in the same tab, plus
/// the one line in the shell's startup file that loads it.
///
/// The script is plain POSIX-ish shell that zsh and bash (including the
/// bash 3.2 macOS ships) both run.
public struct ShellIntegration: Sendable {

    public enum Shell: String, CaseIterable, Sendable {
        case zsh, bash
    }

    public struct Report: Sendable {
        public var changedFiles: [String] = []
        public var unchangedFiles: [String] = []
        /// Copies of startup files made before CSwap changed them for the
        /// first time.
        public var backups: [String] = []
        /// The login shell isn't zsh or bash (fish, for example).
        public var unsupportedShell: String?
    }

    public let store: SeatStore
    public let environment: [String: String]

    public init(store: SeatStore = SeatStore(), environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.store = store
        self.environment = environment
    }

    public var scriptURL: URL { store.root.appendingPathComponent("shell.sh") }
    /// zsh-only script written before the rename; still sourced by old lines.
    var legacyScriptURL: URL { store.root.appendingPathComponent("shell.zsh") }

    static let marker = "# cswap: plain `claude` starts the default account"
    static let legacyLines = [
        "# Claude Swap Bar: plain `claude` starts the default account",
        "[[ -r ~/.claude-seats/shell.zsh ]] && source ~/.claude-seats/shell.zsh",
    ]

    /// The line added to a startup file. `$HOME`-relative so a synced
    /// dotfile works on another Mac.
    var sourceLine: String {
        let path = scriptURL.path
        let home = store.home.path
        let shown = path.hasPrefix(home + "/") ? "$HOME" + path.dropFirst(home.count) : path
        return "[ -r \"\(shown)\" ] && . \"\(shown)\""
    }

    // MARK: - Detection

    /// The user's login shell, when cswap supports it.
    public var loginShell: Shell? {
        let name = (environment["SHELL"].map { ($0 as NSString).lastPathComponent }) ?? "zsh"
        return Shell(rawValue: name)
    }

    public var loginShellName: String {
        environment["SHELL"].map { ($0 as NSString).lastPathComponent } ?? "zsh"
    }

    /// Startup files for `shell`, in the order they're written.
    func startupFiles(for shell: Shell) -> [URL] {
        let home = store.home
        switch shell {
        case .zsh:
            let dir = zshConfigDirectory.map { URL(fileURLWithPath: $0) } ?? home
            return [dir.appendingPathComponent(".zshrc")]
        case .bash:
            // Terminal windows on macOS start login shells, which skip
            // ~/.bashrc and read the first of these that exists.
            let login = [".bash_profile", ".bash_login", ".profile"].map { home.appendingPathComponent($0) }
            let loginFile = login.first { FileManager.default.fileExists(atPath: $0.path) } ?? login[0]
            return [home.appendingPathComponent(".bashrc"), loginFile]
        }
    }

    /// `ZDOTDIR` usually comes from `~/.zshenv`, which apps started from
    /// Finder never read. Ask zsh itself when the variable is missing, so
    /// setup from the menu bar writes the same `.zshrc` a terminal reads.
    var zshConfigDirectory: String? {
        if let dir = environment["ZDOTDIR"], !dir.isEmpty { return dir }
        // Tests relocate HOME through CSWAP_HOME; never read the real ~/.zshenv there.
        guard environment["CSWAP_HOME"].map({ $0.isEmpty }) ?? true,
              FileManager.default.isExecutableFile(atPath: "/bin/zsh") else { return nil }
        var env = environment
        env.removeValue(forKey: "ZDOTDIR")
        // A `~/.zshenv` that waits for something must not hang the app.
        let output = Subprocess.run("/bin/zsh", ["-c", "print -r -- \"$ZDOTDIR\""], environment: env, timeout: 5)
        guard output.succeeded else { return nil }
        let dir = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return dir.isEmpty || dir == store.home.path ? nil : dir
    }

    /// Shells to set up: the login shell, plus any other supported shell
    /// the user already has its own startup file for. `~/.profile` doesn't
    /// count: other tools create it, and `sh` reads it too.
    var targetShells: [Shell] {
        let home = store.home
        let ownFiles: [Shell: [String]] = [.zsh: [".zshrc"], .bash: [".bashrc", ".bash_profile"]]
        return Shell.allCases.filter { shell in
            if shell == loginShell { return true }
            let files = shell == .zsh ? startupFiles(for: .zsh).map(\.path) : (ownFiles[shell] ?? []).map { home.appendingPathComponent($0).path }
            return files.contains { FileManager.default.fileExists(atPath: $0) }
        }
    }

    /// False as well when the command the script starts is gone, such as a
    /// link into an app that was moved: `claude` then ignores the accounts.
    public var isInstalled: Bool {
        guard FileManager.default.isExecutableFile(atPath: commandURL.path),
              FileManager.default.fileExists(atPath: scriptURL.path)
                || FileManager.default.fileExists(atPath: legacyScriptURL.path) else { return false }
        let lines = [sourceLine, Self.legacyLines[1]].map { Data($0.utf8) }
        return Shell.allCases.flatMap(startupFiles(for:)).contains { url in
            guard let text = try? SafeFile.read(url) else { return false }
            return lines.contains { text.range(of: $0) != nil }
        }
    }

    /// The stable path `cswap setup` links to the current binary.
    public var commandURL: URL { store.home.appendingPathComponent(".local/bin/cswap") }

    // MARK: - Install

    /// Writes the script and makes every target shell load it. Lines from
    /// before the rename are replaced in place. Safe to run repeatedly.
    @discardableResult
    public func install(cliPath: String) throws -> Report {
        try writeScript(cliPath: cliPath)
        var report = Report()
        if loginShell == nil { report.unsupportedShell = loginShellName }

        for shell in targetShells {
            for file in startupFiles(for: shell) {
                if try addSourceLine(to: file, backups: &report.backups) {
                    report.changedFiles.append(file.path)
                } else {
                    report.unchangedFiles.append(file.path)
                }
            }
        }
        return report
    }

    /// Returns whether `file` changed. Works on bytes, so a file in another
    /// encoding keeps its contents, and writes through a symlink, so a
    /// startup file kept in a dotfiles repo stays a link.
    private func addSourceLine(to file: URL, backups: inout [String]) throws -> Bool {
        let newline = UInt8(ascii: "\n")
        let current = try SafeFile.read(file) ?? Data()
        var lines = current.split(separator: newline, omittingEmptySubsequences: false).map { Data($0) }
        let wanted = Data(sourceLine.utf8)
        let legacy = Self.legacyLines.map { Data($0.utf8) }
        if lines.contains(wanted), !lines.contains(where: legacy.contains) { return false }

        if let copy = try SafeFile.backUp(file, in: store.root.appendingPathComponent(".backups")) { backups.append(copy.path) }
        let marker = Data(Self.marker.utf8)
        lines.removeAll { legacy.contains($0) || $0 == marker || $0 == wanted }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let updated = (lines.isEmpty ? [] : lines + [Data()]) + [marker, wanted, Data()]
        try SafeFile.write(Data(updated.joined(separator: [newline])), to: file)
        return true
    }

    /// (Re)writes the script only. The app does this on every launch so an
    /// update also updates the script.
    public func writeScript(cliPath: String) throws {
        try store.ensureRoot()
        let script = Data(Self.script(cliPath: cliPath, handoffDirectory: store.handoffDirectory.path, legacyAlias: store.usesLegacyRoot).utf8)
        try writeIfChanged(script, to: scriptURL)
        // Startup files from before the rename source shell.zsh.
        if FileManager.default.fileExists(atPath: legacyScriptURL.path) {
            try writeIfChanged(script, to: legacyScriptURL)
        }
    }

    /// The app's own watcher sees every write under the root, so an
    /// unchanged script is left alone.
    private func writeIfChanged(_ data: Data, to url: URL) throws {
        guard (try? Data(contentsOf: url)) != data else { return }
        try data.write(to: url, options: .atomic)
    }

    static func script(cliPath: String, handoffDirectory: String, legacyAlias: Bool) -> String {
        let cli = TerminalLauncher.shellQuoted(cliPath)
        let handoff = TerminalLauncher.shellQuoted(handoffDirectory) + "/$$"
        let leaked = (ClaudeLauncher.sessionMarkers + ["CLAUDE_CONFIG_DIR", "CSWAP_SHELL_PID", "CSEAT_SHELL_PID"])
            .joined(separator: " ")
        let subcommands = CLICommands.names.joined(separator: "|")
        // `rc`, not `status`: zsh reserves `status` as a read-only variable.
        var script = """
        # Generated by cswap; rewritten on every update, don't edit.
        # Makes `claude` start the default account, and lets /swap restart a
        # session with another account in the same terminal tab.

        case ":$PATH:" in
          *":$HOME/.local/bin:"*) ;;
          *) export PATH="$HOME/.local/bin:$PATH" ;;
        esac

        # A terminal opened from inside Claude Code can inherit its session
        # variables. In an interactive shell they are always leftovers, and
        # CLAUDE_CODE_CHILD_SESSION would switch transcript saving off.
        case $- in
          *i*) if [ -n "$CLAUDECODE" ]; then unset \(leaked); fi ;;
        esac

        # An alias of the same name would turn `claude() {` into a parse error
        # in zsh and bash, and the whole file would stop loading.
        unalias claude cswap cseat 2>/dev/null

        _cswap_session() {
          local handoff=\(handoff) rc line
          local -a next
          # Left by a shell that had the same PID; it names someone else's session.
          command rm -f "$handoff"
          CSWAP_SHELL_PID=$$ \(cli) run "$@"
          rc=$?
          while [ -f "$handoff" ]; do
            next=()
            while IFS= read -r line || [ -n "$line" ]; do next+=("$line"); done < "$handoff"
            command rm -f "$handoff"
            CSWAP_SHELL_PID=$$ \(cli) run "${next[@]}"
            rc=$?
          done
          return $rc
        }

        function claude {
          if [ -n "$CLAUDE_CONFIG_DIR" ] || [ ! -x \(cli) ]; then
            command claude "$@"
            return
          fi
          _cswap_session --default -- "$@"
        }

        # `cswap <account>` starts through the same wrapper, so /swap and the
        # menu bar's Move restart those sessions in their own tab too.
        function cswap {
          if [ ! -x \(cli) ]; then
            command cswap "$@"
            return
          fi
          case "$1" in
            ""|-*|\(subcommands))
              \(cli) "$@" ;;
            *)
              local name=$1
              shift
              _cswap_session "$name" -- "$@" ;;
          esac
        }

        """
        if legacyAlias {
            script += """

            # The command used to be called cseat.
            function cseat { cswap "$@"; }

            """
        }
        return script
    }
}

/// Subcommands of `cswap`; anything else is an account name.
public enum CLICommands {
    public static let names = [
        "list", "ls", "status", "use", "default", "best", "move", "swap", "sessions", "add", "login",
        "remove", "rm", "sync", "setup", "doctor", "run", "help", "version", "desktop", "stats",
        "folder", "config", "hook",
        "--help", "-h", "--version", "-v",
    ]
}
