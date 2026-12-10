# Setup guide

Step-by-step installation and configuration of `macos-outlook-unread-menubar`. The
[README](../README.md) has the overview.

- [Requirements](#requirements)
- [1. Create the data file in OneDrive](#1-create-the-data-file-in-onedrive)
- [2. Create the Power Automate flow](#2-create-the-power-automate-flow)
- [3. Install the menu bar app](#3-install-the-menu-bar-app)
- [What the menu bar shows](#what-the-menu-bar-shows)
- [Updating and removing](#updating-and-removing)
- [Troubleshooting](#troubleshooting)
- [Privacy](#privacy)
- [Cost](#cost)

## Requirements

- macOS 14.5 or later.
- Xcode Command Line Tools (`xcode-select --install`) for the Swift 6 compiler and a version of
  Git that supports this SHA-256 repository (2.29 or later).
- OneDrive for Mac, signed in to your work or school account and syncing.
- Power Automate (make.powerautomate.com) with the **Office 365 Outlook** and
  **OneDrive for Business** connectors. Both are standard connectors included with Microsoft 365,
  so no premium license, app registration or admin consent is needed, as long as your
  organization's policies allow Power Automate and these two connectors.

## 1. Create the data file in OneDrive

In Finder, open your OneDrive folder (OneDrive in the sidebar) and create a folder
`macos-outlook-unread-menubar` anywhere in it. Create `unread.json` containing `{}` in that
folder, for example in Terminal: type `cd `, drag the folder onto the Terminal window, press
Return, then run:

```bash
printf '%s\n' '{}' > unread.json
```

OneDrive on the web works too: create the folder there, then **New → Text document** with `{}`,
renamed to `unread.json`. The app still needs OneDrive for Mac to sync the file to this Mac.

Keep the folder private: in OneDrive, **Manage access** for the folder should show only your
account and no sharing links. The flow writes your mailbox address, account ID and Inbox folder
ID to the file.

The flow overwrites this file on every run; it only has to exist so that the flow can select it.

## 2. Create the Power Automate flow

The flow runs every five minutes under your account, reads two things from Outlook through
Microsoft Graph and writes them to `unread.json`. When finished it has four steps:

![The finished flow: Recurrence, Working hours, Unread, Update file](images/02-flow-overview.png)

### 2.1 Trigger

1. In Power Automate: **Create → Scheduled cloud flow**.
2. Flow name: `macos-outlook-unread-menubar`. Repeat every **5 Minute**. **Create**.

   ![Build a scheduled cloud flow dialog](images/01-new-scheduled-flow.png)

3. Open the **Recurrence** trigger and set **Start time** to a round time such as
   `2026-01-01T00:00:00Z`, so that the runs fall on :00, :05, :10 and so on. The time zone does
   not matter for a five-minute interval.

   ![Recurrence trigger settings](images/03-recurrence.png)

The counter can lag up to about seven minutes behind Outlook: the five-minute interval, then
OneDrive's sync to the Mac and the app's once-a-minute read. A shorter interval works too (see
[Cost](#cost)); if you change it, change `flowInterval` in `Sources/Core.swift` as well, so that the
menu states the interval correctly.

### 2.2 Step "Working hours"

1. **+ → Office 365 Outlook → Send an HTTP request**. Sign in when asked.
2. Rename the step to `Working hours` (click its title).
3. Parameters:
   - URI: `https://graph.microsoft.com/v1.0/me/calendar/getSchedule`
   - Method: `POST`
   - Advanced parameters → **Body**, with your own address in `schedules`:
     ```json
     {"schedules": ["you@example.com"], "startTime": {"dateTime": "2000-01-01T00:00:00", "timeZone": "UTC"}, "endTime": {"dateTime": "2000-01-01T00:05:00", "timeZone": "UTC"}, "availabilityViewInterval": 5}
     ```
   - Content-Type: `application/json`

![Working hours step](images/04-working-hours.png)

Microsoft Graph's `getSchedule` returns your working days and time zone, with one start and end
time for all working days. Per-day working hours set in Outlook are not supported. The connector
refuses `/me/mailboxSettings` and accepts `getSchedule`. Working hours are independent of the
requested window.
The answer's `scheduleItems` array is empty unless a calendar event overlaps 00:00–00:05 UTC
on 1 January 2000. If one does, **Update file** copies its returned details, which can include
the subject and location, into `unread.json`.

### 2.3 Step "Unread"

1. **+ → Office 365 Outlook → Send an HTTP request**.
2. Rename the step to `Unread`.
3. Parameters:
   - URI: `https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=unreadItemCount`
   - Method: `GET`
   - Content-Type: `application/json`

![Unread step](images/05-unread.png)

### 2.4 Step "Update file"

1. **+ → OneDrive for Business → Update file**. Sign in when asked.
2. **File**: pick `unread.json` with the folder icon. The flow then addresses the file by its id,
   so renaming or moving the folder later does not break it.
3. **File Content**: type the text below and insert the three values where marked:

   ```
   {"unread": [Unread → Body], "checked": "[trigger()?['startTime']]", "workingHours": [Working hours → Body]}
   ```

   - `[Unread → Body]` and `[Working hours → Body]`: click the lightning icon (dynamic content)
     and choose **Body** under the step of that name.
   - `[trigger()?['startTime']]`: click the **fx** icon, type `trigger()?['startTime']`, click
     **Add**. The field then shows it as `trigger()`. This is the time the run started, before
     the count was read. After you quit Outlook the app waits for a start time later than both
     the quit and the latest flow start it had already accepted.

   ![Lightning picker with the Body of Unread and Working hours](images/07-dynamic-content.png)

   The step when finished. **File** shows your file; it is blanked in this picture:

   ![Update file step](images/06-update-file.png)

Notes on the designer:

- Insert step outputs with the lightning picker rather than typing `body('...')` by hand. Until
  the flow is saved the designer knows renamed steps by their original names, so a hand-typed
  reference to the new name is rejected.
- If the fx editor says *The expression is invalid* right after typing, click **Add** once more;
  the first click can validate the text before it is complete.

### 2.5 Save and test

1. **Save**.
2. **Test → Manually → Test → Run flow**, then **Done**. The run should succeed within seconds.

   ![A successful test run](images/08-test-run.png)

3. Open `unread.json` in OneDrive. It should look like this (shortened):

   ```json
   {
     "unread": {"unreadItemCount": 3, "...": "..."},
     "checked": "2026-01-15T08:00:03.1234567Z",
     "workingHours": {"value": [{"workingHours": {
       "daysOfWeek": ["monday", "tuesday", "wednesday", "thursday", "friday"],
       "startTime": "08:30:00.0000000", "endTime": "17:30:00.0000000",
       "timeZone": {"name": "W. Europe Standard Time"}}}]}
   }
   ```

Check that `daysOfWeek`, `startTime`, `endTime` and `timeZone` in `unread.json` match the
schedule you want the app to use before installing. A Windows time zone name such as
`W. Europe Standard Time` is expected. The app maps it to the IANA zone with the ICU library
that ships with macOS.

Optionally rename the two connections the flow created (Power Automate → **Connections** →
**⋮ → Rename**), for example to `Office 365 Outlook (macos-outlook-unread-menubar)`, so they are
easy to recognise later.

## 3. Install the menu bar app

1. Find the path of `unread.json` as OneDrive syncs it to your Mac: select the file in Finder,
   hold **Option**, right-click and choose **Copy "unread.json" as Pathname**. It looks like
   `~/Library/CloudStorage/OneDrive-<YourOrganization>/.../macos-outlook-unread-menubar/unread.json`.
2. Clone and install:

   ```bash
   git clone https://github.com/vadgus/macos-outlook-unread-menubar.git
   cd macos-outlook-unread-menubar
   ./install.sh "<path from step 1>"
   ```

   `install.sh`:
   - builds `~/Applications/macos-outlook-unread-menubar.app` with `swiftc` and signs it locally;
   - writes the LaunchAgent `~/Library/LaunchAgents/local.macos-outlook-unread-menubar.plist`,
     which passes the path to the app and starts it at every login;
   - allows up to 40 seconds to verify that the app started and print its first OneDrive result.
     If the app has started and the read is still pending, the installer reports that it is
     waiting for OneDrive. Click **Allow** if macOS asks for access.
3. macOS asks whether `macos-outlook-unread-menubar` may access files managed by OneDrive.
   Click **Allow** so the app can read the file. If the read takes 30 seconds, `--status`
   reports "Waiting for OneDrive". If you clicked **Don't Allow**, see
   [Troubleshooting](#troubleshooting).
4. Within a minute the envelope and the number appear, during your working hours. If the flow
   has not run yet, the item shows `?` with "Waiting for the first run of the flow". To check
   from the terminal at any time:

   ```bash
   ~/Applications/macos-outlook-unread-menubar.app/Contents/MacOS/macos-outlook-unread-menubar --status
   ```

   It prints what the menu bar shows. Exit code 0 means the data is healthy. Code 1 means the
   app has no current heartbeat (missing, older than three minutes or dated in the future).
   Code 2 means the app is running and its data is pending, unreadable, incomplete, at least
   20 minutes old or more than five minutes ahead of the Mac clock. It also reports a wait of
   20 minutes for a new count after Outlook quits. These checks also apply outside working hours.

The app has no Dock icon and no window, so it does not appear in the Dock or in app switchers.
It makes no network requests and uses no credentials.

## What the menu bar shows

| Situation | Menu bar |
| --- | --- |
| Within your Outlook working hours | envelope and the number, `0` included |
| Outside working hours | nothing |
| Outlook is running (it came to the front since it started) | `…` instead of the number |
| Outlook was just quit | `…` until a run starts later than both the quit time and the latest run already seen at quit. After 20 minutes without one, the last number with `?` |
| Outlook was started in the background by macOS and never shown | the number, unchanged |
| The file has not changed for 20 minutes | the last number with `?` |
| The file cannot be read, or reading it hangs for 30 seconds | `?` |

Closing Outlook's window does not quit Outlook, so the item keeps `…`; quit Outlook with ⌘Q.

Clicking the item opens a menu with the time of the last check ("Checked at 09:40 · updates
every 5 min", in the 12- or 24-hour format set in macOS), **Open Outlook** (when Outlook is
installed) and **Quit**. Quit lasts until the next login.

The app reads the synced file once a minute and after the Mac wakes. A refresh or a frequency
setting in the menu is not possible: the schedule lives in the cloud flow, and the app
deliberately has no access to Microsoft 365.

## Updating and removing

To update, pull and run `install.sh` again with the same path. The app is signed locally, so
macOS treats every new build as a new app and asks for OneDrive file access again. The installed
version: `…/macos-outlook-unread-menubar --version`, or **Get Info** on the app in Finder.

If you move or rename the folder within your OneDrive, run `install.sh` again with the new local
path to `unread.json`. The LaunchAgent stores the absolute path. The flow keeps working because
it uses the file ID.

To remove the app and its LaunchAgent:

```bash
./uninstall.sh
```

The flow and the OneDrive file stay. Turn the flow off or delete it in Power Automate if you no
longer need it.

## Troubleshooting

Start with `--status` (see step 3.4): it prints what the app shows and why.

- **`?` after the number**: the file has not changed for 20 minutes. Open the flow's run history
  in Power Automate. If a connection expired (after a password change, for example), fix it under
  **Connections**; the flow resumes on its own.
- **`?` alone**: the menu says why. "Waiting for OneDrive" means reading the file has taken more
  than 30 seconds: macOS is still asking for file access, or OneDrive is offline or still
  downloading. A read that hangs for 10 minutes makes the app restart itself. "The file is not there" means a wrong path was given to `install.sh`. Details
  are in the app's log:

  ```bash
  log show --last 1h --predicate 'process == "macos-outlook-unread-menubar"'
  ```
- **"No access to OneDrive files"**: **Don't Allow** was clicked. Let macOS ask again and click
  **Allow**:

  ```bash
  tccutil reset FileProviderDomain local.macos-outlook-unread-menubar
  ./install.sh "<path to unread.json>"
  ```
- **Nothing in the menu bar during working hours**: check the working hours in `unread.json`
  and that the item is allowed in System Settings → Menu Bar.
- **`…` does not go away**: Outlook is still running; closing its window is not enough, quit it
  with ⌘Q. The next count must come from a flow run that started after the quit and later than
  the last run the app had already seen. After 20 minutes without one, the app shows the last
  number with `?`. Check the flow's run history. If the Mac clock was far ahead when you quit,
  correct it, bring Outlook to the front and quit it again. The next flow run can then clear
  the wait.
- **The flow fails on the "Working hours" step**: check the address in the request body.

## Privacy

The flow runs inside your Microsoft 365 tenant under your own account. `unread.json` holds the
unread count, the time of the run, your working hours, your address (as `scheduleId`), your
account's object id and the Inbox folder id. Mail messages stay in Outlook. The flow writes the
whole **Working hours** response to OneDrive, including any event details returned for
00:00–00:05 UTC on 1 January 2000. If an event overlaps that window, its subject and location
may appear in `scheduleItems`. Otherwise the file contains no calendar events. The menu bar
app reads that one file and sends nothing anywhere.

## Cost

Each run makes four Power Platform requests (the trigger and three steps): about 1,150 a day at
five-minute intervals and about 2,900 at two-minute intervals. Check these against the Power
Platform request limits of your license; a Microsoft 365 license allows several thousand a day.
