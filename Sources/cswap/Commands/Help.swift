extension CSwapCLI {
    static var usage: String {
        func section(_ title: String, _ rows: [(String, String)]) -> String {
            let lines = rows.map { command, text in
                "  " + Style.bold(command.padding(toLength: 34, withPad: " ", startingAt: 0)) + text
            }
            return Style.dim(title) + "\n" + lines.joined(separator: "\n")
        }
        return [
            "\(Style.bold("cswap")): run several Claude Code accounts side by side",
            section("START", [
                ("cswap", "Open the dashboard; prints the list when piped"),
                ("cswap <account> [args…]", "Start Claude Code with that account"),
                ("cswap <account> --bp", "… with --dangerously-skip-permissions"),
                ("claude [args…]", "Start the folder's account or the default (after setup)"),
            ]),
            section("ACCOUNTS", [
                ("cswap list [--refresh]", "Print every account with its limits"),
                ("cswap add <name> [--email a]", "Create an account and log it in"),
                ("cswap login <name> [--email a]", "Log an account in again"),
                ("cswap default [name]", "Show or set the account plain `claude` starts"),
                ("cswap use <name>", "Same as cswap default <name>"),
                ("cswap best", "Make the account with the most room the default"),
                ("cswap remove <name> [--yes]", "Delete an account and its login"),
            ]),
            section("FOLDERS", [
                ("cswap folder", "List folders with an account of their own"),
                ("cswap folder set <account> [path]", "`claude` in this folder starts that account"),
                ("cswap folder unset [path]", "Back to the default"),
            ]),
            section("SESSIONS", [
                ("/swap [account]", "Inside a session: continue with another account"),
                ("cswap sessions", "List running sessions per account"),
                ("cswap move <name> --pid <pid>", "Move a running session to another account"),
            ]),
            section("STATS", [
                ("cswap stats [name]", "Open the dashboard on Stats; prints when piped"),
                ("cswap stats --7d | --30d", "… for the last 7 or 30 days"),
                ("cswap stats --plain | --json", "Print once"),
            ]),
            section("CLAUDE DESKTOP", [
                ("cswap desktop", "Show each account's Desktop profile"),
                ("cswap desktop <name> [--quit]", "Open or quit Claude Desktop with that account"),
            ]),
            section("SETUP", [
                ("cswap setup [--yes]", "One-time guided setup"),
                ("cswap config [key] [value]", "Show or change the settings shared with the app"),
                ("cswap doctor", "Check the setup and every account"),
                ("cswap sync", "Link shared settings, skills and memory again"),
                ("cswap version", "Print the version"),
            ]),
            Style.dim("""
            The main account is your normal ~/.claude. Every other account lives in
            \(abbreviate(store.root.path))/<name>, keeps its own login and shares settings,
            skills, plugins, hooks, memory and transcripts with main.
            """),
        ].joined(separator: "\n\n")
    }
}
