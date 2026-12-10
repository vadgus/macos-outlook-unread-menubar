# macos-outlook-unread-menubar

[![CI](https://github.com/vadgus/macos-outlook-unread-menubar/actions/workflows/ci.yml/badge.svg)](https://github.com/vadgus/macos-outlook-unread-menubar/actions/workflows/ci.yml)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Shows the number of unread messages in your Outlook (Microsoft 365) Inbox in the macOS menu bar,
during the working hours set in Outlook.

| Light | Dark |
| --- | --- |
| ![The counter and its open menu in the light menu bar](docs/images/menubar-light.png) | ![The counter and its open menu in the dark menu bar](docs/images/menubar-dark.png) |

<sub>Illustrations drawn with the system envelope symbol and menu fonts.</sub>

What the item shows:

- **✉ 2**: two unread messages in the Inbox. `0` is shown too, so you can see the counter works.
- **✉ …**: Outlook is open, or was just closed and fresh data has not arrived yet; a count from
  before you read your mail is never shown.
- **✉ 2?**: the count has not been updated for 20 minutes.
- **✉ ?**: the app cannot read its data; the menu says why.
- **Nothing**: outside your Outlook working hours.

The menu shows when the count was checked and when the next check is due, plus **Open Outlook**
and **Quit**.

## How it works

- Outlook does not need to run, and no mail account is added to Apple Mail.
- No app registration or admin consent in your Microsoft 365 tenant: the mailbox is read by a
  Power Automate flow under your own account, with standard connectors.
- No Xcode: the menu bar app is a small Swift program built with the Command Line Tools.
- The app has no network access and no credentials; it only reads one file synced by OneDrive.

```
Power Automate flow ──every 5 min──▶ unread.json in OneDrive ──OneDrive for Mac──▶ menu bar app
 (Outlook: unread count,                                                            reads it once
  working hours)                                                                    a minute
```

## Setup

You need macOS 13+, the Xcode Command Line Tools, OneDrive for Mac with your work or school
account, and Power Automate.

1. **OneDrive**: create `macos-outlook-unread-menubar/unread.json` containing `{}`.
2. **Power Automate**: create a scheduled flow that every 5 minutes reads your working hours and
   the Inbox unread count from Outlook and writes both into that file.
3. **Mac**: clone this repository and run
   `./install.sh "<path to unread.json in your synced OneDrive folder>"`, then allow the app to
   access OneDrive files when macOS asks.

Step-by-step instructions, including every setting of the flow, are in
**[docs/setup.md](docs/setup.md)**.

To remove the app: `./uninstall.sh`.

## Development

- `Sources/Core.swift`: reading `unread.json`, working hours and what the item shows; no UI.
- `Sources/main.swift`: the menu bar app.
- `Tests/main.swift`: tests of the core, run with `./test.sh` (no Xcode needed). CI runs them,
  builds the app and checks the scripts on every push.

## License

[MIT](LICENSE)
