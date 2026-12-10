# Changelog

## 1.0.0 — 2026-12-10

First release.

- Menu bar counter of unread Outlook Inbox messages, shown during the working hours returned by
  Microsoft Graph.
- Data comes from a Power Automate flow that writes `unread.json` to OneDrive every five minutes;
  no app registration or admin consent needed.
- `…` while Outlook is in use and until fresh data arrives after it is quit; background launches
  of Outlook by macOS are ignored.
- `?` when the data stops updating or cannot be read, with the reason in the menu.
- Command line: `--status` (what the running app shows), `--check FILE`, `--version`.
- `install.sh` / `uninstall.sh`, built with the Command Line Tools only; starts at login. An
  update that does not start puts the previous version back.
- A read of the OneDrive file that hangs for 10 minutes restarts the app.
- Setup guide with screenshots, and AGENTS.md for setting it up with an AI agent.

Known limitations:

- Microsoft Graph's `getSchedule` returns one start and end time for all working days.
  Per-day working hours set in Outlook are not supported. Check the returned working hours in
  `unread.json` after the test run, before installing.
- If `install.sh` is killed with SIGKILL during an update, the LaunchAgent can remain stopped
  and the previous app and plist can remain in their backup directories. Run `install.sh` again
  with the same data path to reinstall from the sources.
- The flow stores the full `getSchedule` response in OneDrive. If a calendar event overlaps
  00:00–00:05 UTC on 1 January 2000, `unread.json` can include its subject and location.
- Tested on macOS 27.2 on Apple silicon only.
- The flow is built by hand from the guide; there is no importable flow template yet.
- The tests of `install.sh` and `uninstall.sh` use a fake `launchctl`; launchd itself and the
  OneDrive access dialog were tested by hand on one Mac.
