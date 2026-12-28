# How CSwap works

Accounts other than `main` live in `~/.cswap/<name>`, and `cswap <name>` starts Claude Code with `CLAUDE_CONFIG_DIR` pointing there. Claude Code then stores that account's login in its own Keychain item, so logins never collide.

| | Shared with `~/.claude` (symlink) | Own per account |
|---|---|---|
| Files | `settings.json`, `keybindings.json`, `statusline.sh`, top-level `*.md` | `.claude.json`, `history.jsonl` |
| Folders | `projects`, `skills`, `plugins`, `hooks`, `agents`, `commands`, `plans`, `tasks`, `todos`, `themes`, `file-history`, `output-styles`, `rules`, `workflows`, `agent-memory` | `sessions`, caches, logs |
| Login | — | Keychain item `Claude Code-credentials-<hash>` |

On every start, new shared items are linked. `mcpServers` and per-project trust, allowed tools and MCP servers from the main `.claude.json` are added where the account has no value of its own; what you set in an account stays. The merge takes Claude Code's own advisory lock.

An account created before `~/.claude/projects` existed can have a real `projects` folder. CSwap doesn't merge it on its own. `cswap doctor` names it, and removing the account asks first, because its transcripts would go with it.

**`/swap` and Move.** The shell integration wraps `claude` and `cswap <account>` in a small loop. `/swap` runs `cswap move` while Claude Code expands the command. It leaves a note for the loop and ends the session's process, and the loop resumes the conversation in the other account. Transcripts are shared, so the conversation continues with its full text. Thinking blocks of newer models are only valid for the account that produced them, so the new account may go on without them. A session started without the shell integration continues in a new terminal window in the same project folder, and the old one ends only after that window has opened.

Claude Code asks before it resumes a session that belongs to another account. You already chose the account, so CSwap turns that question off for this one resume (`CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1`).

**Which account starts.** `cswap <name>` always wins. Plain `claude` looks for the closest folder with an account of its own (`cswap folder`), then takes the default. When the default is full, new sessions use the account with the most room and return once the default has room again. A folder's account is never replaced that way. The 5-hour and weekly limits count, plus the weekly limit of one model if you choose it.

**Continue at the limit.** This is off until you turn it on. It adds one `StopFailure` hook to Claude Code's `settings.json`, which runs `cswap hook limit` when a session stops at a limit. The menu and the dashboard then offer to continue that session with the account that has the most room. Nothing moves until you confirm. Turning it off removes the hook and leaves the rest of the file as it was.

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

1. **Owner lines.** Since November 2026 Claude Code writes the claude.ai account id of a session into its transcript. After a move the line can keep naming the first account, so the prompt history decides about replies after it.
2. **Claude Desktop sessions** (`entrypoint: claude-desktop`) run under Desktop's own login. Desktop records each one in `claude-code-sessions/<account id>/…` with the transcript's session id, and the account id matches the one in an account's `.claude.json`.
3. **Before the first extra account** was created, `~/.claude` may have been logged in to different claude.ai accounts (CSwap 1 swapped one login). That usage goes to *Before accounts*.
4. **Prompt history.** `history.jsonl` is not shared; every typed prompt lands in the history of the account it was typed in. A reply belongs to the account with the latest prompt of its session before it, so a session moved with `/swap` is split at the move.
5. **Config folder.** T3 Code starts each Claude provider with its own `CLAUDE_CONFIG_DIR` and stores each run's session id in `~/.t3/userdata/statev2.sqlite`; CSwap maps the provider's folder to an account. Live session records (`<account>/sessions/<pid>.json`) are remembered the same way.
6. **Former logins.** An owner line can name an account that is no longer logged in anywhere. Its usage goes to the account whose folder was used with that login closest in time, within 30 days.
7. Anything left is shown as *Unassigned*, broken down by app.

**Fresh and cache tokens.** Fresh tokens are input and output. Cache tokens are context that Claude Code stores and reads again with every reply. They are most of all tokens, so CSwap shows the two apart.

Claude Code writes one transcript line per content block (text, thinking, each tool call), and each line repeats the reply's token usage. CSwap counts each reply once by its message and request id. `/stats` does the same since Claude Code 2.1.354; before that it added up every line and showed roughly twice as many tokens.

Claude Code deletes old transcripts after a while, but its `/stats` cache (`stats-cache.json` in each account) keeps daily totals per model. Whatever it knows about a day beyond the transcripts CSwap has read is shown as *Deleted transcripts*, split into token types like the model's other usage and not tied to an account. Totals from before 2.1.354 are scaled down first. It is an estimate. CSwap keeps the highest daily totals it has seen, so they stay when an account is removed.

Results are kept in `~/.cswap/.stats/usage.json` together with how far each transcript was read, so a refresh only reads new lines, and usage from transcripts Claude Code has since deleted stays. The file is carried over between versions and time zones. Costs use the Claude prices from LiteLLM's public price list, cached in `~/.cswap/.stats/prices.json` and fetched again after a day. They show what the tokens would cost on the API; a subscription doesn't bill per token. Models with a higher price for long prompts are counted with it. Nothing else is sent anywhere.
