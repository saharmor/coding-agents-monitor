<div align="center">

# Coding Agents Monitor

<img width="328" alt="The compact widget showing Claude Code and Codex usage with reset times" src="assets/widget-compact.png" />
<br>
<img width="220" alt="The expanded widget with each limit and when it resets" src="assets/widget-expanded.png" />

A tiny always-on-top macOS widget that shows how much of your Claude Code and Codex limits you've used, and when they reset.

<p>
<a href="https://www.linkedin.com/in/sahar-mor/" target="_blank"><img src="https://img.shields.io/badge/LinkedIn-Connect-blue" alt="LinkedIn"></a>
<a href="https://x.com/theaievangelist" target="_blank"><img src="https://img.shields.io/twitter/follow/theaievangelist" alt="X"></a>
<a href="http://aitidbits.ai/" target="_blank"><img src="https://github.com/saharmor/saharmor.github.io/blob/main/images/ai%20tidbits%20logo.png?raw=true" alt="Stay updated on AI" width="20" height="20" style="vertical-align: middle"> Stay updated on AI</a>
</p>

[Install](#install) · [Install with your coding agent](#install-with-your-coding-agent) · [Reading the widget](#reading-the-widget) · [What it changes](#what-it-changes-on-your-mac) · [Update and uninstall](#update-and-uninstall) · [Troubleshooting](#troubleshooting)

</div>

## Install

You need macOS 14.5+ with Xcode 16 or its Command Line Tools (`xcode-select --install`). For Claude: Claude Code and Node.js 18+. For Codex: the Codex CLI signed in with ChatGPT. Either one is enough.

```bash
git clone https://github.com/saharmor/coding-agents-monitor.git
cd coding-agents-monitor
scripts/build_app.sh
open "outputs/Usage Monitor.app"
```

The app is called Usage Monitor. Drag it anywhere. If you lose it, run `./run_monitor.sh`.

## Install with your coding agent

Paste this into Claude Code, Codex or Cursor:

```text
Install Coding Agents Monitor from https://github.com/saharmor/coding-agents-monitor on this Mac.
Clone it, run `swift test` and `scripts/build_app.sh`, then open "outputs/Usage Monitor.app".
If `swift --version` is older than 6, stop and tell me to install Xcode Command Line Tools.
Before opening the app, tell me what it will change, from the README's "What it changes on your Mac".
Don't edit ~/.claude/settings.json yourself. The app does that and backs it up first.
```

## Reading the widget

| You see | It means |
| --- | --- |
| `44% 2h` | 44% of the 5-hour limit used, resets in 2 hours |
| `(59%)` | Claude's Fable weekly usage |
| `27% (+13)` | Weekly usage, 13 points ahead of an even pace. Green is at or below pace, orange up to a day ahead, red further |
| `~` | Cached reading. Hover for when it was last checked |

Click the pill to expand it. The calendar button shows weekly limits and the arrow refreshes now.

## What it changes on your Mac

- Wraps the `statusLine` command in `~/.claude/settings.json`, so Claude Code sends usage as you work. Your own status line still runs and shows as before. If you had none, Claude Code shows a short usage line. A backup is saved next to the file first. Skipped if `~/.claude` or Node is missing.
- Keeps its files in `~/.usage-monitor/`.
- Adds a login item at `~/Library/LaunchAgents/com.saharmor.coding-agents-monitor.plist`. Delete it to stop launching at login.
- Every 5 minutes, reads Claude Code's token from the Keychain (or `~/.claude/.credentials.json`) and asks Anthropic for your usage. It never refreshes or writes the token.
- Once a minute, asks your Codex CLI for its rate limits.

No prompts, transcripts or tokens are stored.

## Update and uninstall

Update:

```bash
pkill -x UsageMonitor; git pull && scripts/build_app.sh && open "outputs/Usage Monitor.app"
```

Uninstall (restores your old status line and removes the login item, `~/.usage-monitor` and preferences), then delete the folder:

```bash
"outputs/Usage Monitor.app/Contents/MacOS/UsageMonitor" --uninstall
```

## Troubleshooting

- **"Install Node.js 18+ to show Claude usage" or "Codex CLI unavailable" after a restart.** Login launches don't load your shell config. If Node or Codex came from Volta, mise, asdf or fnm, link it into `~/.local/bin`, which the widget always checks: `ln -s "$(command -v node)" ~/.local/bin/node`.
- **"open Claude Code to sign in or renew".** Claude Code's token expired. Using Claude Code renews it, and the widget catches up within 5 minutes.
- **Custom `CLAUDE_CONFIG_DIR`.** Only the default `~/.claude` is supported.

## Development

```bash
swift test
node --test bridge/claude-statusline-bridge.test.mjs
```

## License

MIT. See [LICENSE](LICENSE). The MIT license covers the project code. The Claude and Codex names and logos belong to their respective owners.

Built by [Sahar Mor](https://www.linkedin.com/in/sahar-mor/) · [@theaievangelist](https://x.com/theaievangelist) · [AI Tidbits](http://aitidbits.ai/)
