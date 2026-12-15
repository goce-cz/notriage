# Notriage

Notification triage for GitHub, so you don't have to. A macOS menu bar app in the making: it shows only the
pull requests and issues where it is your turn, and lets you snooze or dismiss them from the keyboard.

Right now this repository holds the first milestone: a command-line spike that reads your GitHub data
through the `gh` CLI and prints the tabs the app will show. It only reads; nothing on GitHub is changed.

## Requirements

- macOS 14 or later
- Swift (Xcode or the Command Line Tools), only to build from source or run the tests
- the [`gh` CLI](https://cli.github.com), signed in (`gh auth login`)

## Run

A prebuilt binary for Apple silicon and Intel Macs is in `bin/`, so Swift is not needed just to try it:

```sh
./bin/notriage
```

Or build and run from source:

```sh
swift run notriage
```

Options: `--json` prints the tabs as JSON, `--save file.json` stores the fetched data, and
`--snapshot file.json` runs the rules on stored data instead of calling GitHub.

## Test

```sh
./test.sh
```

## Design

`design/index.html` is the design document with an interactive mock of the panel.
