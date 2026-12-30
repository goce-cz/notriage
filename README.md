# Notriage

Notification triage for GitHub, so you don't have to. A macOS menu bar app in the making: it shows only the
pull requests and issues where it is your turn, and lets you snooze or dismiss them from the keyboard.

## Try it

Requirements: macOS 14 or later and the [`gh` CLI](https://cli.github.com), signed in (`gh auth login`).
The app only reads from GitHub; snooze and done are stored locally.

Install the latest release (Apple silicon) from Terminal:

```sh
curl -L -o Notriage.zip https://github.com/goce-cz/notriage/releases/latest/download/Notriage.zip
ditto -x -k Notriage.zip /Applications
open /Applications/Notriage.app
```

The app is not notarized. Installed this way it opens normally; a zip downloaded in a browser is blocked by macOS
until you run `xattr -dr com.apple.quarantine Notriage.app` on the unzipped app.

Or clone the repository, which carries the same prebuilt app in `dist/`:

```sh
git clone https://github.com/goce-cz/notriage.git
open notriage/dist/Notriage.app
```

It lives in the menu bar: click its item or press
Control+Option+N (the default global shortcut; change or turn it off in Settings, General) to open the panel.
Right-click the item for Refresh, Settings… and Quit (Cmd+, in the panel also opens Settings). Settings are
saved as JSON in `~/Library/Application Support/Notriage/settings.json`;
`--settings <path>` or the `NOTRIAGE_SETTINGS` environment variable points the app at another file, and `--demo`
keeps settings in memory only.

To see the panel with sample data instead of your own:

```sh
open notriage/dist/Notriage.app --args --demo
```

| Key | Action |
|---|---|
| Up / Down | move between entries |
| Tab / Shift+Tab | switch tabs |
| Right, then Right / Left, Enter | snooze: pick a time, confirm (Esc cancels) |
| Left, then Left / Right, Enter | Address with agent, Copy for agent, then Done at the far end (a long swipe or drag left is Done) |
| Enter | open on GitHub |
| Backspace | done, hidden until something new happens |
| Shift+Backspace | everything in this tab done |
| Cmd+Shift+Backspace | everything in all tabs done |
| X, or Cmd+click / long press | select or unselect an entry; snooze, done, Address and Copy then act on every selected one |
| Shift+Up / Shift+Down | extend the selection |
| Cmd+A | select every entry in the tab |
| Esc | clear the selection |
| Cmd+Z | undo |
| Space | expand earlier events |

## Tabs

An entry is in one tab only: the first of these that fits.

| Tab | What is in it |
|---|---|
| Asked of you | pull requests where your review is requested by name |
| Team | a review is requested from one of your teams and no teammate has picked it up |
| Reviewed | pull requests you reviewed where the conversation went on: since your last review or comment, someone replied in a review thread you started or wrote a top-level comment |
| Your PRs | your own pull requests that need you: changes requested, failing CI, open threads, ready to merge |
| Assigned | other people's issues and pull requests assigned to you |
| Mentions | unread mentions of you or your team that are in no other tab |

Reviewed ignores pushes, CI, other people's reviews, replies in threads others started, drafts and comments by bot
accounts. A pull request with nothing that counts is not in the tab. After Done an entry there comes back only for the next reply or
comment that counts, or when someone mentions you by name; in the other tabs anyone else's activity brings it back. The tab
sends no banners of its own. Settings, Reviews, "Show PRs I reviewed" turns it off, and its GitHub search with it.

There is also a command-line version that prints the tabs: `./bin/notriage`.

## AI summaries (optional)

Off by default. In Settings, AI, pick "Claude CLI" as the provider. This needs the `claude` command line tool
installed and signed in (run `claude` once in Terminal). Notriage then sends the titles and recent comments of
your visible entries to it after a sync that brought changes, and shows:

- "Start here": up to three suggested next actions above the tabs; a stack of pull requests counts as one.
- a one-sentence summary on long threads;
- a "set aside as unimportant" row at the bottom of a tab, listing that tab's set-aside entries (`R` returns an entry to
  the tab's list).

The tool is run with its tools disabled, in an empty temporary folder. Results are cached, so an unchanged sync
makes no call.

## MCP server (for coding agents)

While it runs, the app serves your inbox to coding agents over MCP (Streamable HTTP) at
`http://127.0.0.1:47613/mcp`. Agents can list the inbox, read an entry's timeline, mark entries done, snooze them
and undo that, as you would in the panel; an open panel updates at once. Changes stay in Notriage on this Mac:
nothing is written to GitHub. The server listens on 127.0.0.1 only, has no authentication, and refuses requests from
web pages (a non-localhost `Origin`) and DNS-rebinding hosts.

It is on by default. Settings > Agents > MCP server has the switch, the port (default 47613), whether it is
listening (or that the port is taken), the last change an agent made, and the two commands to register it, built
from the port, each with a Copy button. Register it once (the app must be running when the agent starts):

```sh
claude mcp add --transport http --scope user notriage http://127.0.0.1:47613/mcp   # Claude Code
codex mcp add notriage --url http://127.0.0.1:47613/mcp                           # Codex
```

To try the connection without the app, `swift run notriage mcp --demo [--port N]` serves a small made-up inbox on
the same address (changes kept in memory, Ctrl+C stops). `NotriageApp --demo` does not start the server.

## Build from source

Needs Swift (Xcode or the Command Line Tools).

```sh
scripts/make-app.sh      # builds build/Notriage.app
swift run notriage       # command-line version
```

## Test

```sh
./test.sh
```

## Design

`design/index.html` is the design document with an interactive mock of the panel.
