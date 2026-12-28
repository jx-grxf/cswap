<div align="center">

<img src="Sources/CSwapBar/Resources/AppLogo.png" alt="CSwap app icon" width="112">

# CSwap

Several Claude accounts on one Mac, all logged in at once. A menu bar app and the `cswap` command for Claude Code and Claude Desktop, with live usage for every account.

[![CI](https://github.com/jx-grxf/cswap/actions/workflows/ci.yml/badge.svg)](https://github.com/jx-grxf/cswap/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/jx-grxf/cswap?label=release)](https://github.com/jx-grxf/cswap/releases/latest)
![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-111111)
![Swift](https://img.shields.io/badge/swift-6-orange)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[Download](https://github.com/jx-grxf/cswap/releases/latest) · [How it works](docs/how-it-works.md) · [Release notes](release-notes/) · [Contributing](CONTRIBUTING.md)

<br>

<img src="docs/screenshot.png" alt="CSwap menu: the active account with its 5-hour and weekly limit and two running sessions, below it the other accounts" width="420">

</div>

> [!TIP]
> Built for the moment the 5-hour limit hits in the middle of a task and you have a second account with quota left. Type `/swap`, and two seconds later the same conversation continues on the other account in the same terminal tab.

## What it does

**Claude Code**

- Every account gets its own configuration folder (`CLAUDE_CONFIG_DIR`), the setup Anthropic [documents for multiple accounts](https://code.claude.com/docs/en/authentication#log-in-with-multiple-accounts). Each one logs in once and stays logged in.
- Settings, skills, plugins, hooks, agents, commands, memory and transcripts are shared with your normal `~/.claude`. User MCP servers and per-project trust follow every account.
- `/swap` inside a running session resumes the same conversation with another account, in the same tab. It works when the current account is already out of quota.
- `cswap use work` or a click in the menu sets the account new `claude` sessions start with. When it hits its 5-hour or weekly limit, new sessions move to the account with the most quota left and come back once the default has room again. `cswap <name>` starts another account once without changing the default.
- `cswap folder set work ~/Work` gives a folder its own account: plain `claude` in it, or anywhere below, starts `work`.
- When a session stops at a limit, the menu and the dashboard can offer to continue it with the account that has the most room. This needs a Claude Code hook and stays off until you turn it on.

**Claude Desktop**

- One Claude Desktop window per account, side by side, each with its own login. The app itself has no account switcher; without this you log out and in again.
- Your existing Desktop login shows up under the account it belongs to. MCP servers from your normal Desktop config carry over to the other windows.
- Open, bring to the front or quit each window from the menu or with `cswap desktop <name>`.

**Statistics**

- Tokens, replies, sessions, active days, streaks and an activity heatmap per account and for all accounts together, in the menu bar app and with `cswap stats`.
- Fresh tokens (input and output) and cache tokens are shown apart.
- Split by model and by app: Claude Code CLI, Claude Desktop, T3 Code, Agent SDK.
- An estimate of what the tokens would cost at API list prices, from the [LiteLLM price list](https://github.com/BerriAI/litellm), fetched at most once a day. Without it, costs are left out.
- Usage is tied to the account it ran on: by the owner Claude Code records in newer transcripts, and for older ones by prompt history, Claude Desktop's login and T3 Code's config folder. [How it works](docs/how-it-works.md#statistics) has the details.
- Read locally from the transcripts and kept in `~/.cswap/.stats`, so history stays after Claude Code deletes old transcripts. Usage whose transcripts were deleted before CSwap saw them is estimated from Claude Code's `/stats` cache and shown separately.

**Menu bar**

- 5-hour, weekly and per-model usage for every account, with reset times and how old cached numbers are.
- Running Claude Code sessions per account, busy or idle, with **Move to …** to continue one on another account.
- Add an account, log one in again, open Claude Code or Claude Desktop with it.
- A warning when two accounts are logged in to the same claude.ai account.
- Starts at login and updates itself through Sparkle, with a Stable and a Beta channel.

CSwap never writes, refreshes or copies a login. It reads the current access token to ask for usage, nothing else. [How it works](docs/how-it-works.md) explains why that matters.

## Install

1. Download `CSwap-<version>.zip` from the [latest release](https://github.com/jx-grxf/cswap/releases/latest), unzip it and move **CSwap.app** to `/Applications`. The app is signed with a Developer ID and notarized.
2. Open it. A gauge icon appears in the menu bar.
3. Click **Set Up** in the popover, or run the guided setup in a terminal:

   ```sh
   /Applications/CSwap.app/Contents/MacOS/cswap setup
   ```

   Setup links `cswap` into `~/.local/bin`, adds one line to your shell startup file, installs the `/swap` command into `~/.claude/commands` and walks you through logging in your accounts.
4. Open a new terminal tab so the shell picks up the change.

**Requirements:** macOS 14 or later on Apple silicon or Intel, [Claude Code](https://code.claude.com) installed, zsh or bash (including the bash 3.2 macOS ships). New windows open in Ghostty when it is installed, Terminal.app otherwise.

### Upgrading from Claude Swap Bar 1.x

Your `~/.claude` login becomes the `main` account. Add other accounts again with `cswap add`; the 1.x account list isn't imported. Run `cswap setup` once and delete the old `ClaudeSwapBar.app`. Setups that used `cseat` keep working: `cswap setup` migrates the shell line and keeps `cseat` as an alias.

## Using the CLI

Your normal `~/.claude` login is the `main` account. Add a second one:

```sh
cswap add work --email you@company.com
```

This creates the account and opens Claude Code's login screen. The browser authorizes whichever claude.ai account it is signed in to, so switch accounts there first or paste the link into a private window. `cswap` warns when the login doesn't match `--email`.

`cswap` without arguments opens a dashboard with your accounts, running sessions, statistics and settings. Press `?` there for the keys. `cswap list` prints the accounts:

```text
$ cswap list
  main     you@example.com Pro
           5h ████░░░░░░░░░░░░░░░░  18%  resets in 3h 54m
           7d █████████████████░░░  83%  resets in 2d 7h
● work     you@company.com Max  default  2 running
           5h ██████████████░░░░░░  71%  resets in 1h 12m
           7d ███████████░░░░░░░░░  57%  resets in 4d 3h
```

The dot marks the account plain `claude` starts. That is the default, or the account marked `for now` while the default is at its limit.

### Commands

| Command | What it does |
|---|---|
| `cswap` | Open the dashboard; prints the list when piped |
| `cswap list` | Print every account with its limits |
| `cswap work [args…]` | Start Claude Code with the `work` account; arguments pass through to `claude` |
| `cswap work --bp` | Same, with `--dangerously-skip-permissions` |
| `claude [args…]` | Start the folder's account, or the default |
| `cswap add <name> [--email a]` | Create an account and log it in |
| `cswap login <name>` | Log an account in again |
| `cswap default [name]` | Show or set the account plain `claude` starts |
| `cswap use <name>` | Same as `cswap default <name>` |
| `cswap best` | Make the account with the most quota left the default |
| `cswap remove <name>` | Delete an account and its login; shared data stays |
| `cswap folder [set <account> [path] \| unset [path]]` | Show, set or remove the account of a folder |
| `/swap [account]` | Inside a session: continue it with another account |
| `cswap sessions` | List running sessions per account |
| `cswap stats [name]` | Open the dashboard on tokens, sessions and cost |
| `cswap stats --7d \| --30d` | Same for the last 7 or 30 days |
| `cswap stats --plain \| --json` | Print once |
| `cswap desktop` | Show each account's Claude Desktop window |
| `cswap desktop <name> [--quit]` | Open, or quit, Claude Desktop with that account |
| `cswap move <name> --pid <pid>` | Move a running session from outside it |
| `cswap setup` | One-time guided setup; safe to run again |
| `cswap config [key] [value]` | Show or change the settings shared with the app |
| `cswap doctor` | Check the setup and every account |
| `cswap sync` | Re-link shared settings, skills and memory |
| `cswap version` | Print the version |

`/swap` without an account continues on the default account while it has room, otherwise on the logged-in account with the most quota left. When all of them are full, it says which one has room first.

> [!IMPORTANT]
> Don't use `/login` inside a session to change accounts. It replaces the login of the account that session belongs to. Use `/swap`.

## Using the menu bar app

Click the gauge icon to open the menu. The account new sessions use is on top with its limits and running sessions. Click one of the others to expand it.

- **Use for New Sessions** makes an account the default. **Best Quota** picks the one with the most room.
- **New Session** opens Claude Code with that account in a terminal, **Claude Desktop** opens its Desktop window. The first time, Desktop opens on its login screen; sign in there with that account.
- **Move** next to a running session continues it on another account.
- The **…** button has the rest: log in again, show the folder, quit the Desktop window, remove the account.
- **+** adds an account in three steps: name, login, and what to do with it first.
- **Statistics** opens usage per account and for all of them together.
- The **eye** hides email addresses and account names, for screenshots.

**Settings** has these pages:

| Page | What you set there |
|---|---|
| General | Switching at the limit, the percentage that counts as full, the model that matters, offers for stopped sessions, launch at login |
| Accounts | Every account with its login, Desktop window and folders |
| Folders | Folders that start an account of their own |
| Menu Bar | What is shown next to the icon |
| Updates | Update channel and automatic checks |

> [!IMPORTANT]
> With more than one Desktop window open, the Claude icon in the Dock only brings an existing window to the front. Open the account you want from CSwap.

## Uninstall

```sh
cswap remove <name>          # for each extra account; removes its login
rm ~/.local/bin/cswap
rm -rf ~/.cswap
```

Then delete the `cswap` lines from your shell startup file, `~/.claude/commands/swap.md` and `/Applications/CSwap.app`. Your `~/.claude` stays as it was.

## Development

```sh
git clone https://github.com/jx-grxf/cswap.git
cd cswap
swift build                          # compile everything
./script/build_and_run.sh            # build CSwap.app and launch it
swift test                           # run the tests
./build-app.sh                       # universal, ad-hoc signed; set SIGN_IDENTITY for Developer ID
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers the layout, testing without touching your real accounts, and the release process. Issues and pull requests are welcome.

## License

[MIT](LICENSE) © Johannes Grof

CSwap is an independent project, not affiliated with or endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic, PBC.
