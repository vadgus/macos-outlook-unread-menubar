# macos-outlook-unread-menubar

[![CI](https://github.com/vadgus/macos-outlook-unread-menubar/actions/workflows/ci.yml/badge.svg)](https://github.com/vadgus/macos-outlook-unread-menubar/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/vadgus/macos-outlook-unread-menubar)](https://github.com/vadgus/macos-outlook-unread-menubar/releases/latest)
![macOS 14.5+](https://img.shields.io/badge/macOS-14.5%2B-000000?logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Shows the number of unread messages in your Outlook (Microsoft 365) Inbox in the macOS menu bar,
during the working hours returned by Microsoft Graph. Outlook does not need to run.

| Light | Dark |
| --- | --- |
| ![The counter and its open menu in the light menu bar](docs/images/menubar-light.png) | ![The counter and its open menu in the dark menu bar](docs/images/menubar-dark.png) |

<sub>Illustrations drawn with the system envelope symbol and menu fonts. Times follow the 12- or
24-hour setting of macOS.</sub>

What the item shows:

- **✉ 2**: two unread messages in the Inbox. `0` is shown too, so you can see the counter works.
- **✉ …**: Outlook is in use, or was just quit and fresh data has not arrived yet, so a count
  from before you read your mail is not shown as current.
- **✉ 2?**: the count has not been updated for 20 minutes.
- **✉ ?**: the app cannot read its data; the menu says why.
- **Nothing**: outside your Outlook working hours.

The menu shows when the count was checked, plus **Open Outlook** and **Quit**.

## How it works

```
Power Automate flow ──every 5 min──▶ unread.json in OneDrive ──OneDrive for Mac──▶ menu bar app
 (Outlook: unread count,                                                            reads it once
  working hours)                                                                    a minute
```

- No mail account in Apple Mail, and no app registration or admin consent in your Microsoft 365
  tenant: the mailbox is read by a Power Automate flow under your own account, with standard
  connectors.
- No Xcode: the app is a small Swift program built with the Command Line Tools.
- The app makes no network requests and uses no credentials. It reads the file OneDrive syncs.

## Setup with an AI agent

Give your agent (Claude, Codex, Gemini or another) this repository and ask:

> Set up https://github.com/vadgus/macos-outlook-unread-menubar for me, following its AGENTS.md.

The agent does the Mac part itself and, if it can control a browser, builds the Power Automate
flow as well. You still sign in to Power Automate, click **Sign in** for its two connections, tell
the agent your mail address and click **Allow** once when macOS asks about OneDrive files.
[AGENTS.md](AGENTS.md) is written for the agent.

## Setup by hand

You need macOS 14.5+, OneDrive for Mac with your work or school account, and Power Automate.
You also need Git 2.29 or later for this SHA-256 repository and the Swift 6 compiler. The Xcode
Command Line Tools include both.

1. In a private OneDrive folder named `macos-outlook-unread-menubar`, create `unread.json`
   containing `{}`.
2. **Power Automate**: create a scheduled flow that every 5 minutes reads your working hours and
   the Inbox unread count from Outlook and writes both into that file.
3. **Mac**: clone this repository and run
   `./install.sh "<path to unread.json in your synced OneDrive folder>"`, then click **Allow** when
   macOS asks whether the app may access files managed by OneDrive.

Every screen of steps 1–3 is in **[docs/setup.md](docs/setup.md)**.

Check it any time:

```bash
~/Applications/macos-outlook-unread-menubar.app/Contents/MacOS/macos-outlook-unread-menubar --status
```

To remove the app: `./uninstall.sh`.

## Limitations

- Counts the whole Inbox (Focused and Other), not its subfolders.
- Microsoft Graph's `getSchedule` returns one start and end time for all working days.
  Per-day working hours set in Outlook are not supported. Check the returned working hours in
  `unread.json` after the test run, before installing.
- Your organisation must allow Power Automate with the Office 365 Outlook and OneDrive for
  Business connectors.
- The count may lag behind Outlook by up to about seven minutes: the flow runs every five
  minutes, then OneDrive syncs the file to the Mac.
- After Outlook comes to the front, quit it with ⌘Q for the counter to resume. While the counter
  is running, it ignores background launches of Outlook by macOS until Outlook comes to the front.
- The app is signed locally, so macOS asks for OneDrive access again after every rebuild.
- Tested on macOS 27.2 on Apple silicon; the interface is in English.

## Development

- `Sources/Core.swift`: reading `unread.json`, working hours and what the item shows; no UI.
- `Sources/main.swift`: the menu bar app and its command line (`--status`, `--check`, `--version`).
- `Tests/`: tests of the core and of the install scripts (with a fake `launchctl`), run with
  `./test.sh` (no Xcode needed). CI runs them,
  builds the app, tries its command line and checks the scripts on every pull request and every
  push to `main`.

Changes go through pull requests and are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
