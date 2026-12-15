# Notriage

Notification triage for GitHub, so you don't have to. A macOS menu bar app in the making: it shows only the
pull requests and issues where it is your turn, and lets you snooze or dismiss them from the keyboard.

## Try it

Requirements: macOS 14 or later and the [`gh` CLI](https://cli.github.com), signed in (`gh auth login`).
The app only reads from GitHub; snooze and done are stored locally.

```sh
git clone https://github.com/goce-cz/notriage.git
open notriage/dist/Notriage.app
```

A prebuilt app for Apple silicon Macs is in `dist/`. It lives in the menu bar: click its item or press
Control+Option+N to open the panel. Right-click the item for Refresh, Settings… and Quit (Cmd+, in the panel
also opens Settings). Settings are saved as JSON in `~/Library/Application Support/Notriage/settings.json`;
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
| Enter | open on GitHub |
| Backspace | done, hidden until something new happens |
| Shift+Backspace | everything in this tab done |
| Cmd+Shift+Backspace | everything in all tabs done |
| Cmd+Z | undo |
| Space | expand earlier events |

There is also a command-line version that prints the tabs: `./bin/notriage`.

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
