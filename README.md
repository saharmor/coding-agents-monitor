<div align="center">

# Coding Agents Monitor

<img height="118" alt="The compact widget showing Claude and Codex usage with reset countdowns" src="https://github.com/user-attachments/assets/1d6aae87-6a07-4fbd-84c4-29b6b0dcc1b5" />

A tiny always-on-top macOS widget that shows how much of your Claude Code and Codex usage limits you have used, and when they reset, so you don't run out mid-flow.

<p>
<a href="https://www.linkedin.com/in/sahar-mor/" target="_blank"><img src="https://img.shields.io/badge/LinkedIn-Connect-blue" alt="LinkedIn"></a>
<a href="https://x.com/theaievangelist" target="_blank"><img src="https://img.shields.io/twitter/follow/theaievangelist" alt="X"></a>
<a href="http://aitidbits.ai/" target="_blank"><img src="https://github.com/saharmor/saharmor.github.io/blob/main/images/ai%20tidbits%20logo.png?raw=true" alt="Stay updated on AI" width="20" height="20" style="vertical-align: middle"> Stay updated on AI</a>
</p>

</div>

## What it shows

- **The compact pill**: Claude Code first, then Codex. Each shows how much of its 5-hour limit you have used and when it resets, for example `4%(59%) 2h`. The number in parentheses is Claude's Fable weekly usage. Accounts with only a weekly limit show that instead.
- **Weekly pace**: weekly usage is compared with how much of the week has passed. `27% (+13)` means 13 percentage points ahead of an even pace, `24% (-26)` means 26 points behind it. Green is at or below pace, orange is up to one day's allowance ahead, red is further ahead. The compact pill adds a `7d` reading when you are ahead of pace or above 80%.
- **The expanded view**: click the pill to see both windows and their resets. The calendar button shows the weekly limits, the arrow refreshes now, the minus shrinks it back to the pill, the eye hides it for an hour, and the cross quits it.
- **Honest readings**: `~` marks a cached reading. Hover over a reset time for when it was last checked and any error. A reading is never shown past its reset, and a missing value shows `--`, never a guessed zero.

## Quick Start

You need:

- macOS 13 or newer, and a Swift 6 toolchain to build it: Xcode 16, or its Command Line Tools (`xcode-select --install`). Check with `swift --version`.
- For Claude: Claude Code signed in with a Claude.ai account, and Node.js 18 or newer.
- For Codex: the Codex CLI signed in with ChatGPT.

Either provider is optional. The widget shows whichever ones it finds.

```bash
git clone https://github.com/saharmor/coding-agents-monitor.git
cd coding-agents-monitor
swift test
scripts/build_app.sh
open "outputs/Usage Monitor.app"
```

The build is called `Usage Monitor.app`, which is the name you will see in Activity Monitor and Login Items. Drag the widget anywhere and it remembers its position. If you lose it, `./run_monitor.sh` brings it back.

### What it changes on your Mac

This is everything the widget touches:

- **Claude Code's status line.** If `~/.claude` exists and Node is installed, it wraps `statusLine.command` in `~/.claude/settings.json`, so Claude Code hands it fresh usage as you work. Your existing status line keeps running and its output is shown unchanged. If you had none, Claude Code shows a short `Claude 5h 92% left` line. A backup named `settings.json.backup-usage-monitor-<time>` is saved first, and the file is rewritten with its keys sorted. If you later remove the hook, it stays removed.
- **`~/.usage-monitor/`**: the bridge script, the latest usage numbers, the refresh schedule, and a receipt that uninstall uses. Only your user can read it.
- **A login item** at `~/Library/LaunchAgents/com.saharmor.coding-agents-monitor.plist`, so the widget opens when you log in. Delete the file to opt out and it stays deleted.
- **Claude Code's sign-in.** Every five minutes it reads Claude Code's token from the Keychain item `Claude Code-credentials` (or `~/.claude/.credentials.json`) and asks Anthropic's usage endpoint for your limits. It never refreshes, copies or writes the token. When the token has expired, it waits until Claude Code renews it.
- **The Codex CLI.** Once a minute it starts `codex app-server` for a moment and asks for your rate limits. No model turn runs and no session files are read.
- **Preferences** (window position, snooze) in the `local.usage-monitor.widget` defaults domain.

It stores no prompts, transcripts, tokens or raw API responses, and talks to nothing except Anthropic's usage endpoint and your local Codex CLI.

## Update

```bash
pkill -x UsageMonitor
git pull
scripts/build_app.sh
open "outputs/Usage Monitor.app"
```

## Uninstall

```bash
"outputs/Usage Monitor.app/Contents/MacOS/UsageMonitor" --uninstall
```

It quits the widget, puts your previous Claude Code status line back (only if the hook is still the widget's, and keeping any other settings you changed since), and removes the login item, `~/.usage-monitor` and its preferences. Then delete the cloned folder.

## Troubleshooting

- **"Node unavailable" or "Codex CLI unavailable" after a restart.** The login launch doesn't load your shell's configuration. The widget checks Homebrew, nvm, the Codex app and `~/.local/bin`. If you installed Node or Codex another way (Volta, mise, asdf, fnm), link it into `~/.local/bin`:
  ```bash
  mkdir -p ~/.local/bin
  ln -s "$(command -v node)" ~/.local/bin/node
  ln -s "$(command -v codex)" ~/.local/bin/codex
  ```
  `USAGE_MONITOR_NODE_PATH` and `USAGE_MONITOR_CODEX_PATH` also work, but only when you start the widget from a shell.
- **"open Claude Code to sign in or renew".** Claude Code's token is missing or has expired. Using Claude Code renews it, and the widget picks it up at its next check.
- **A custom `CLAUDE_CONFIG_DIR`.** Only the default `~/.claude` profile is supported. With a custom one set, the widget leaves your settings alone.

## How it works

- **Codex**: a short-lived `codex app-server` connection calls [`account/rateLimits/read`](https://learn.chatgpt.com/docs/app-server#6-rate-limits-chatgpt), picks the `codex` bucket and maps windows by duration. It runs on launch, once a minute, on wake, when you expand the widget, and near a known reset. Checks time out after 15 seconds and back off up to five minutes after failures. Readings expire after two minutes.
- **Claude Code**: usage arrives two ways. While Claude Code runs, its status line hands the bridge the latest limits with no network request. On launch and every five minutes, the app also asks Anthropic's usage endpoint, with one request covering every window. After a rate limit it waits at least 15 minutes and stays at 15-minute checks for 24 hours. A server's `Retry-After` is always honored, other failures back off up to an hour, and a shared lock keeps app instances from doubling up. The refresh arrow can check sooner, but never during a cooldown and never twice within a minute. Readings older than two minutes are marked `~` and kept for up to 30 minutes, never past a reset.

## Development

```bash
swift test
node --check bridge/claude-statusline-bridge.mjs
node --test bridge/claude-statusline-bridge.test.mjs
bash -n scripts/build_app.sh
"outputs/Usage Monitor.app/Contents/MacOS/UsageMonitor" --check-codex-usage
```

`--install-bridge-only` installs or re-adds the Claude Code status line without opening the widget.

## Coding Agent Prompt

Paste this into Claude Code, Codex, Cursor or any coding agent to install the monitor on a Mac:

```text
Install Coding Agents Monitor (https://github.com/saharmor/coding-agents-monitor) on this Mac, build it from source, launch it and verify it.

Steps:
1. Confirm this is macOS 13 or newer and that `swift --version` reports Swift 6 or newer. If Swift is missing or older, stop and tell me to install Xcode 16 or its Command Line Tools. Do not install package managers.
2. Check which providers are available: Claude Code (`~/.claude` exists, and `node --version` is 18 or newer) and the Codex CLI (`codex` on PATH, signed in with ChatGPT). At least one is needed. Report which ones you found.
3. Clone the repository if it is not already here, then from its root run `swift test`, `node --test bridge/claude-statusline-bridge.test.mjs` and `scripts/build_app.sh`.
4. Before launching, tell me what the app will change, from the README's "What it changes on your Mac" section.
5. Launch it with `open "outputs/Usage Monitor.app"`.
6. If Codex is available, run `"outputs/Usage Monitor.app/Contents/MacOS/UsageMonitor" --check-codex-usage` and confirm it prints usage fields.
7. If Claude Code is available, confirm `~/.usage-monitor/claude-statusline-bridge.mjs` exists and `~/.claude/settings.json` has a statusLine command that runs it.
8. Summarize what you verified and tell me the uninstall command from the README.

Rules:
- Never print or store OAuth tokens, prompts, transcripts or raw API responses.
- Never edit ~/.claude/settings.json yourself. The app makes that change and backs up the file first.
- Do not delete files outside this repository.
```

## License

MIT. See [LICENSE](LICENSE). The MIT license covers the project code. The Claude and Codex names and logos belong to their respective owners.

## Connect

Built by [Sahar Mor](https://www.linkedin.com/in/sahar-mor/) • Follow [@theaievangelist](https://x.com/theaievangelist) • [Stay updated on AI](http://aitidbits.ai/)
