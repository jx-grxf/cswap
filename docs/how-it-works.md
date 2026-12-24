# How CSwap works

Accounts other than `main` live in `~/.cswap/<name>`, and `cswap <name>` starts Claude Code with `CLAUDE_CONFIG_DIR` pointing there. Claude Code then stores that account's login in its own Keychain item, so logins never collide.

| | Shared with `~/.claude` (symlink) | Own per account |
|---|---|---|
| Files | `settings.json`, `keybindings.json`, `statusline.sh`, top-level `*.md` | `.claude.json`, `history.jsonl` |
| Folders | `projects`, `skills`, `plugins`, `hooks`, `agents`, `commands`, `plans`, `tasks`, `todos`, `themes`, `file-history`, `output-styles` | `sessions`, caches, logs |
| Login | — | Keychain item `Claude Code-credentials-<hash>` |

On every start, new shared items are linked, and `mcpServers` plus per-project trust, allowed tools and MCP servers from the main `.claude.json` are merged in. The merge takes Claude Code's own advisory lock.

**`/swap` and Move.** The shell integration wraps `claude` and `cswap <account>` in a small loop. `/swap` runs `cswap move` while Claude Code expands the command. It leaves a note for the loop and ends the session's process, and the loop resumes the conversation in the other account. Transcripts are shared, so nothing is lost. A session started without the shell integration continues in a new terminal window in the same project folder.

**Usage.** CSwap reads each account's access token from the Keychain and asks Anthropic's usage endpoint. That endpoint allows roughly 30 requests per hour per account, so the app and `cswap` share one cache, poll every 5 minutes by default and back off on rate limits. An account whose token has expired shows as idle until Claude Code uses it again. Refreshing the token from outside would spend Claude Code's single-use refresh token and log the account out, which is why CSwap leaves it alone.

**Why no hot-swap of one login.** Tools that copy one shared login back and forth eventually log you out: Claude Code's refresh tokens are single-use, so a copied login goes stale the moment a running session refreshes it. Separate folders avoid that entirely.

## Claude Desktop

Claude Desktop keeps its login, chats and settings in one data folder, `~/Library/Application Support/Claude`, and only one instance runs per folder. CSwap starts further instances with Electron's `--user-data-dir` switch, one folder per account: `~/Library/Application Support/Claude-cswap-<name>`. Each folder logs in once and stays logged in. (`CLAUDE_USER_DATA_DIR` would be the documented switch, but signed builds of Claude Desktop ignore it.)

A Desktop folder belongs to the account whose claude.ai login it holds. CSwap compares the account id Claude Desktop records in `config.json` with the one Claude Code stores in each account's `.claude.json`, so your existing Desktop folder shows up under whichever account is logged in there, even if that isn't `main`.

`claude_desktop_config.json` can't be shared through a symlink: Claude Desktop replaces the file when it saves, which turns the link into a copy. A new folder starts with a copy of your normal config, and every later start merges `mcpServers` from the normal config in, while that instance is closed. Extensions are installed per folder.

Once a second instance runs, the Dock icon only brings an existing window to the front and won't start your normal profile. Open each account from CSwap or with `cswap desktop <name>` instead. Quitting from CSwap sends the same signal as Quit in the Dock.


## Statistics

Every account links `projects/` to `~/.claude/projects`, so all accounts write their transcripts into one folder. That is also why Claude Code's own `/stats` shows almost the same large numbers in every account: each one counts the transcripts of all of them.

CSwap reads the transcripts once and assigns every model reply to one account, in this order:

1. **Claude Desktop sessions** (`entrypoint: claude-desktop`) run under Desktop's own login. Desktop records each one in `claude-code-sessions/<account id>/…` with the transcript's session id, and the account id matches the one in an account's `.claude.json`. This holds at any date.
2. **Before the first extra account** was created, `~/.claude` may have been logged in to different claude.ai accounts (CSwap 1 swapped one login). That usage goes to *Before accounts*.
3. **Prompt history.** `history.jsonl` is not shared; every typed prompt lands in the history of the account it was typed in. A reply belongs to the account with the latest prompt of its session before it, so a session moved with `/swap` is split at the move.
4. **Config folder.** T3 Code starts each Claude provider with its own `CLAUDE_CONFIG_DIR` and stores each run's session id in `~/.t3/userdata/statev2.sqlite`; CSwap maps the provider's folder to an account. Live session records (`<account>/sessions/<pid>.json`) are remembered the same way.
5. Anything left, such as `claude -p` from scripts or SDK runs, is shown as *Unassigned*, broken down by app.

Claude Code deletes old transcripts after a while, but its `/stats` cache (`stats-cache.json` in each account) keeps daily totals per model. CSwap counts every transcript line the way `/stats` does as well, and whatever `/stats` knew about a day beyond that comes from deleted transcripts. That part is shown as *Deleted transcripts*: scaled to replies counted once with the ratio measured on the transcripts that still exist, split into token types like the model's other usage, and not tied to an account. It is an estimate. CSwap keeps the highest daily totals it has seen, so they stay when an account is removed.

Claude Code writes one transcript line per content block (text, thinking, each tool call), and each line repeats the reply's token usage. CSwap counts each reply once by its message and request id, which matches what the API bills. `/stats` adds up every line, so it shows roughly twice as many tokens.

Results are kept in `~/.cswap/.stats/usage.json` together with how far each transcript was read, so a refresh only reads new lines, and usage from transcripts Claude Code has since deleted stays. Costs use the Claude prices from LiteLLM's public price list, cached in `~/.cswap/.stats/prices.json` and fetched again after a day. They show what the tokens would cost on the API; a subscription doesn't bill per token, and long-context surcharges are left out. Nothing else is sent anywhere.
