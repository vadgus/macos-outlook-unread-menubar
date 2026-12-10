# macos-outlook-unread-menubar

Shows the number of unread messages in your Outlook (Microsoft 365) Inbox in the macOS menu bar,
during the working hours set in Outlook.

- Outlook does not need to run, and no mail account is added to Apple Mail.
- No app registration or admin consent in your Microsoft 365 tenant: the mailbox is read by a
  Power Automate flow under your own account, with standard connectors.
- No Xcode: the menu bar app is a single Swift file built with the Command Line Tools.
- The app has no network access and no credentials; it only reads one file synced by OneDrive.

```
Power Automate flow ──every 5 min──▶ unread.json in OneDrive ──OneDrive for Mac──▶ menu bar app
 (Outlook: unread count,                                                            reads it once
  working hours)                                                                    a minute
```

In the menu bar you get an envelope with the count (`0` included) during working hours and
nothing outside them. While you have Outlook open the count is replaced by `…`, and after you
close Outlook it stays `…` until fresh data arrives, so you never see a count from before you
read your mail. A `?` marks data that has stopped updating.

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

## License

[MIT](LICENSE)
