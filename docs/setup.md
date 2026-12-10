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

- macOS 13 or later.
- Xcode Command Line Tools: `xcode-select --install`. Only `swiftc` is used; Xcode itself is
  not needed.
- OneDrive for Mac, signed in to your work or school account and syncing.
- Power Automate (make.powerautomate.com) with the **Office 365 Outlook** and
  **OneDrive for Business** connectors. Both are standard connectors included with Microsoft 365;
  no premium license, app registration or admin consent is needed.

## 1. Create the data file in OneDrive

In your OneDrive, create a folder `macos-outlook-unread-menubar` (anywhere, for example under
`Apps/`) and in it a file `unread.json` containing:

```json
{}
```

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

Five minutes is how long the counter may lag behind after you read mail. A shorter interval
works too (see [Cost](#cost)); if you change it, change `flowInterval` in `Sources/Core.swift` as well,
so that the menu predicts the next check correctly.

### 2.2 Step "Working hours"

1. **+ → Office 365 Outlook → Send an HTTP request**. Sign in when asked.
2. Rename the step to `Working hours` (click its title).
3. Parameters:
   - URI: `https://graph.microsoft.com/v1.0/me/calendar/getSchedule`
   - Method: `POST`
   - Advanced parameters → **Body**, with your own address in `schedules`:
     ```json
     {"schedules": ["you@example.com"], "startTime": {"dateTime": "2026-01-01T00:00:00", "timeZone": "UTC"}, "endTime": {"dateTime": "2026-01-01T00:30:00", "timeZone": "UTC"}, "availabilityViewInterval": 30}
     ```
   - Content-Type: `application/json`

![Working hours step](images/04-working-hours.png)

The answer carries your working days, start and end time and time zone, as set in Outlook
(Calendar → Work hours). The direct endpoint `/me/mailboxSettings` is refused by this connector;
`getSchedule` is allowed. The fixed half-hour window in the past only keeps the answer small and
does not affect the working hours.

### 2.3 Step "Unread"

1. **+ → Office 365 Outlook → Send an HTTP request**.
2. Rename the step to `Unread`.
3. Parameters:
   - URI: `https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=unreadItemCount`
   - Method: `GET`

![Unread step](images/05-unread.png)

### 2.4 Step "Update file"

1. **+ → OneDrive for Business → Update file**. Sign in when asked.
2. **File**: pick `unread.json` with the folder icon. The flow then addresses the file by its id,
   so renaming or moving the folder later does not break it.
3. **File Content**: type the text below and insert the three values where marked:

   ```
   {"unread": [Unread → Body], "checked": "[utcNow()]", "workingHours": [Working hours → Body]}
   ```

   - `[Unread → Body]` and `[Working hours → Body]`: click the lightning icon (dynamic content)
     and choose **Body** under the step of that name.
   - `[utcNow()]`: click the **fx** icon, type `utcNow()`, click **Add**.

   ![Lightning picker with the Body of Unread and Working hours](images/07-dynamic-content.png)

   The step when finished (your file shows in **File**):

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
     "checked": "2026-12-10T09:05:27.6818301Z",
     "workingHours": {"value": [{"workingHours": {
       "daysOfWeek": ["monday", "tuesday", "wednesday", "thursday", "friday"],
       "startTime": "09:00:00.0000000", "endTime": "18:00:00.0000000",
       "timeZone": {"name": "W. Europe Standard Time"}}}]}
   }
   ```

A Windows time zone name such as `W. Europe Standard Time` is expected: the app maps it to the
IANA zone with the ICU library that ships with macOS.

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
   - starts the app.
3. macOS asks whether `macos-outlook-unread-menubar` may access files managed by OneDrive.
   Click **Allow**; without it the app cannot read the file. Until the question is answered the
   menu bar shows `?` with "Waiting for OneDrive".
4. Within a minute the envelope and the number appear, during your working hours.

The app has no Dock icon and no window, so it does not appear in the Dock or in app switchers.
It uses no network and no credentials of its own.

## What the menu bar shows

| Situation | Menu bar |
| --- | --- |
| Within your Outlook working hours | envelope and the number, `0` included |
| Outside working hours | nothing |
| Outlook is open (it came to the front since it started) | `…` instead of the number |
| Outlook was just closed | `…` until the flow's next run, so a count from before you read your mail is never shown |
| Outlook was started in the background by macOS and never shown | the number, unchanged |
| The file has not changed for 20 minutes | the last number with `?` |
| The file cannot be read, or reading it hangs for 30 seconds | `?` |

Clicking the item opens a menu with the time of the last check and of the next one,
**Open Outlook** and **Quit**. Quit lasts until the next login.

The app reads the synced file once a minute and after the Mac wakes. A refresh or a frequency
setting in the menu is not possible: the schedule lives in the cloud flow, and the app
deliberately has no access to Microsoft 365.

## Updating and removing

To update, pull and run `install.sh` again with the same path. The app is signed locally, so
macOS treats every new build as a new app and asks for OneDrive file access again.

To remove the app and its LaunchAgent:

```bash
./uninstall.sh
```

The flow and the OneDrive file stay. Turn the flow off or delete it in Power Automate if you no
longer need it.

## Troubleshooting

- **`?` after the number**: the file has not changed for 20 minutes. Open the flow's run history
  in Power Automate. If a connection expired (after a password change, for example), fix it under
  **Connections**; the flow resumes on its own.
- **`?` alone**: the menu says why. "Waiting for OneDrive" means macOS is still asking for file
  access or OneDrive is offline; "Cannot read the file" usually means a wrong path was given to
  `install.sh`. Details are in the app's log:

  ```bash
  log show --last 1h --predicate 'process == "macos-outlook-unread-menubar"'
  ```
- **Nothing in the menu bar during working hours**: check the working hours in Outlook and that
  the item is allowed in System Settings → Menu Bar.
- **`…` does not go away**: the app waits for a flow run that started after you closed Outlook;
  if none comes within 20 minutes it shows the last number with `?`. Check the flow's run history.
- **The flow fails on the "Working hours" step**: check the address in the request body.

## Privacy

The flow runs inside your Microsoft 365 tenant under your own account. `unread.json` holds the
unread count, the time of the run, your working hours, your address (as `scheduleId`) and the
Inbox folder id; it stays in your OneDrive. The menu bar app reads that one file and sends
nothing anywhere.

## Cost

Each run makes four Power Platform requests (the trigger and three steps): about 1,150 a day at
five-minute intervals and about 2,900 at two-minute intervals. Check these against the Power
Platform request limits of your license; a Microsoft 365 license allows several thousand a day.
