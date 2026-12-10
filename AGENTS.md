# Instructions for AI agents

You are an AI agent (Claude, Codex, Gemini or another) asked to set up `macos-outlook-unread-menubar`
for the person you work for. [README.md](README.md) says what the tool does;
[docs/setup.md](docs/setup.md) shows every screen of the setup. This file says what you can do
yourself, what only the person can do, and how to check each step.

## Before you start

Confirm with the person, and stop if any answer is no:

- a Mac with macOS 14.5 or later;
- a Microsoft 365 work or school account with Outlook;
- OneDrive for Mac signed in to that account and syncing;
- access to Power Automate (make.powerautomate.com). If their organisation blocks Power Automate
  or the **Office 365 Outlook** / **OneDrive for Business** connectors, this tool cannot work.

Ask for the mail address of that account: the flow needs it in one request body.

Look first for an earlier attempt: a flow named `macos-outlook-unread-menubar` in Power Automate
(**My flows**) or a folder of that name in OneDrive. Fix or reuse it, or ask the person before
creating a second one; two flows writing the same file are hard to tell apart.

Never put anything that identifies the person into this repository or into public places: mail
addresses, names, tenant, flow or file ids, OneDrive folder names, screenshots with their name or
avatar.

## Who does what

| Step | You | The person |
| --- | --- | --- |
| 1. Create `unread.json` in OneDrive | in OneDrive on the web, or in Finder | sign in if asked |
| 2. Build the Power Automate flow | in their browser, by [docs/setup.md §2](docs/setup.md#2-create-the-power-automate-flow) | sign in; click **Sign in** for each new connection (browsers open sign-in pop-ups only from a person's click) |
| 3. Test the flow | **Test → Manually → Run flow** | — |
| 4. Install the app | `./install.sh "<path>"` | click **Allow** when macOS asks about files managed by OneDrive |
| 5. Check | `--status` (below) | glance at the menu bar |

Without browser control, guide the person through docs/setup.md one step at a time and ask them to
confirm each step (or share a screenshot of the step, cropped to the Power Automate panel).

## 1. Data file

Use a private OneDrive folder named `macos-outlook-unread-menubar` with a file `unread.json`
containing `{}`. In **Manage access**, check that neither the folder nor the file is shared.
The flow writes the mailbox address and IDs to `unread.json`. On the Mac it is synced to
`~/Library/CloudStorage/OneDrive-<Organization>/…/macos-outlook-unread-menubar/unread.json`.

Your terminal may get *Operation not permitted* under `~/Library/CloudStorage`: macOS protects
files managed by OneDrive per app. That is not a wrong path. The installed app asks for its own
permission. If you cannot list the folder, ask the person to select `unread.json` in Finder, hold
**Option**, right-click and choose **Copy "unread.json" as Pathname**.

## 2. Flow

Use the exact values in [docs/setup.md §2](docs/setup.md#2-create-the-power-automate-flow):
a scheduled flow every 5 minutes; step `Working hours` (Office 365 Outlook → Send an HTTP request,
`POST https://graph.microsoft.com/v1.0/me/calendar/getSchedule` with the person's address and
the 00:00–00:05 UTC window on 1 January 2000 from the guide); step
`Unread` (`GET https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=unreadItemCount`);
step `Update file` (OneDrive for Business) writing
`{"unread": [Unread → Body], "checked": "[trigger()?['startTime']]", "workingHours": [Working hours → Body]}`.
Use the run's start time for `checked`. Using `utcNow()` would record the time the file was
written. After Outlook quits, the app requires a flow start later than both the quit time and
the last start accepted before the quit. **Update file** copies the
whole **Working hours** response. It contains no calendar events unless an event overlaps those
five minutes. An overlapping event's subject or location may reach OneDrive.

Microsoft Graph's `getSchedule` returns one start and end time for all working days.
Per-day working hours set in Outlook are not supported.

Known pitfalls of the Power Automate designer:

- Insert step outputs with the lightning (dynamic content) picker. Hand-typed `body('…')` with the
  new step name is rejected until the flow is saved: renamed steps keep their original internal
  names until then.
- In the fx editor the first **Add** may report *The expression is invalid* for a valid expression;
  click **Add** again. After **Add**, click at the end of the field before typing more text.
- A long expression typed into the fx editor can fail to apply without a message. Use the literal
  text plus three inserted values shown above instead of one big `concat(…)`.
- The Office 365 Outlook *Send an HTTP request* action refuses `/me/mailboxSettings`; that is why
  the working hours come from `getSchedule`.

After the test run succeeds, check the working days, start and end time, and time zone returned
in `unread.json` before installing. See the example in
[docs/setup.md §2.5](docs/setup.md#25-save-and-test).

## 3. Install

```bash
git clone https://github.com/vadgus/macos-outlook-unread-menubar.git
cd macos-outlook-unread-menubar
./test.sh                          # optional: all checks must pass
./install.sh "<path to unread.json>"
```

`install.sh` needs the Xcode Command Line Tools (`xcode-select --install`), builds the app into
`~/Applications` and starts it at every login. The installer uses a single 40-second wait to
verify the launch and report the first OneDrive read. If the read is still pending, ask the
person to click **Allow** if macOS is asking for access, then check `--status`. If it
reports *No access to OneDrive files*, they clicked **Don't Allow**: run
`tccutil reset FileProviderDomain local.macos-outlook-unread-menubar`, then `install.sh` again.

## 4. Check

```bash
~/Applications/macos-outlook-unread-menubar.app/Contents/MacOS/macos-outlook-unread-menubar --status
```

Exit code 0: healthy (the menu bar shows `✉ N`, `✉ …`, or nothing outside working hours).
Code 1 means the heartbeat is missing, older than three minutes or dated in the future. Check
the Mac clock if the timestamp is in the future. Code 2 reports a pending read or a data
problem, including stale or future flow data, even when the menu is hidden.

`--check <path>` reads a copy of `unread.json` and prints what the app would show for it; it only
works where your terminal can read that file. The app's log:
`log show --last 1h --predicate 'process == "macos-outlook-unread-menubar"'`.

## Changing the code

Since 1.0.0 every change goes through a branch and a pull request into `main`; nothing is pushed
to `main` directly. A pull request is merged only when CI is green.

- `Sources/Core.swift`: logic without UI. `Sources/main.swift`: the menu bar app and the command
  line. `Tests/`: plain Swift tests and installer tests with a fake `launchctl`, all run by `./test.sh`
  (no XCTest, no Xcode).
- Swift 6 language mode everywhere; keep builds free of warnings.
- Run `./test.sh` for every change. Reinstall the live app only when the person asks for a live
  test. Every new build is signed locally, so macOS asks for OneDrive access again.
- CI checks out this SHA-256 repository with `actions/checkout` v6.0.3.
- A pull request that changes behaviour bumps `appVersion` in `Sources/Core.swift` and adds a
  `CHANGELOG.md` entry; after the merge, tag the merge commit `vX.Y.Z` and publish a release.
