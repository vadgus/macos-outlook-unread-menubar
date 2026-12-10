// macos-outlook-unread-menubar: the number of unread Outlook Inbox messages in the menu bar.
//
// A Power Automate flow runs every hour and writes unread.json to OneDrive:
//   unread.unreadItemCount                       unread messages in the Inbox
//   checked                                      when the flow ran (UTC)
//   workingHours.value[0].workingHours           working days, hours and time zone from Outlook
// OneDrive syncs the file to this Mac. This app only reads it, once a minute and after wake:
// during the Outlook working hours it shows an envelope with the number (0 included),
// at any other time it shows nothing.
//
// Usage: macos-outlook-unread-menubar <path to the synced unread.json>   (install.sh passes it)

import AppKit
import os

let bundleID = "local.macos-outlook-unread-menubar"
let dataPath: String? = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
let dataFile = URL(fileURLWithPath: ((dataPath ?? "") as NSString).expandingTildeInPath)
// How often the flow runs, and how old its result may get before the number is marked "?".
let flowInterval: TimeInterval = 5 * 60
let staleAfter: TimeInterval = 20 * 60
let outlookBundleID = "com.microsoft.Outlook"
let log = Logger(subsystem: bundleID, category: "app")

struct WorkingHours: Codable, Equatable {
    var days: [String]      // "monday" ... "sunday", as Outlook writes them
    var startMinute: Int    // minutes after midnight, in timeZone
    var endMinute: Int
    var timeZone: String    // IANA identifier

    func contains(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        guard let weekday = parts.weekday, days.contains(names[weekday - 1]) else { return false }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return startMinute <= minute && minute < endMinute
    }
}

struct Snapshot {
    var unread: Int?
    var checked: Date?
    var hours: WorkingHours?
}

enum ReadError: Error { case unreadable(String), malformed(String) }

/// Outlook may give a Windows time zone name ("W. Europe Standard Time"); ICU in macOS maps it to IANA.
func ianaTimeZone(_ name: String) -> String {
    if TimeZone(identifier: name) != nil { return name }
    typealias Mapper = @convention(c) (
        UnsafePointer<UInt16>, Int32, UnsafePointer<CChar>?, UnsafeMutablePointer<UInt16>, Int32,
        UnsafeMutablePointer<Int32>
    ) -> Int32
    guard let icu = dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY),
          let symbol = dlsym(icu, "ucal_getTimeZoneIDForWindowsID") else {
        return TimeZone.current.identifier
    }
    let mapper = unsafeBitCast(symbol, to: Mapper.self)
    let windowsName = Array(name.utf16)
    var result = [UInt16](repeating: 0, count: 64)
    var status: Int32 = 0
    let length = mapper(windowsName, Int32(windowsName.count), nil, &result, 64, &status)
    guard status <= 0, length > 0 else { return TimeZone.current.identifier }
    let identifier = String(utf16CodeUnits: result, count: Int(length))
    return TimeZone(identifier: identifier) != nil ? identifier : TimeZone.current.identifier
}

func minutes(_ time: String?) -> Int? {
    guard let time else { return nil }
    let parts = time.split(separator: ":")
    guard parts.count >= 2, let hours = Int(parts[0]), let mins = Int(parts[1]) else { return nil }
    return hours * 60 + mins
}

func parseDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    // Power Automate writes 7 fraction digits, which ISO8601DateFormatter does not accept.
    let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    return ISO8601DateFormatter().date(from: trimmed)
}

/// Reads the file the way File Provider (OneDrive) expects, so a cloud-only file is downloaded first.
func readFileData() throws -> Data {
    var coordinationError: NSError?
    var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
    NSFileCoordinator(filePresenter: nil).coordinate(
        readingItemAt: dataFile, options: [.withoutChanges], error: &coordinationError
    ) { url in
        result = Result { try Data(contentsOf: url) }
    }
    if let coordinationError { throw coordinationError }
    return try result.get()
}

func readSnapshot() throws -> Snapshot {
    guard dataPath != nil else { throw ReadError.unreadable("no path to unread.json given") }
    let data: Data
    do {
        data = try readFileData()
    } catch {
        let nsError = error as NSError
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map {
            " (\($0.domain) \($0.code))"
        } ?? ""
        throw ReadError.unreadable("\(nsError.domain) \(nsError.code)\(underlying)")
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw ReadError.malformed("not JSON")
    }
    var snapshot = Snapshot()
    snapshot.unread = (root["unread"] as? [String: Any])?["unreadItemCount"] as? Int
    snapshot.checked = parseDate(root["checked"] as? String)
    if let schedules = (root["workingHours"] as? [String: Any])?["value"] as? [[String: Any]],
       let hours = schedules.first?["workingHours"] as? [String: Any],
       let days = hours["daysOfWeek"] as? [String],
       let start = minutes(hours["startTime"] as? String),
       let end = minutes(hours["endTime"] as? String) {
        let zone = (hours["timeZone"] as? [String: Any])?["name"] as? String ?? ""
        snapshot.hours = WorkingHours(
            days: days.map { $0.lowercased() }, startMinute: start, endMinute: end,
            timeZone: ianaTimeZone(zone))
    }
    return snapshot
}

final class Controller: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var timer: Timer?
    private var lastLogged = ""
    private let reader = DispatchQueue(label: "\(bundleID).reader")
    private var reading = false
    // Mail may have been read in Outlook: the number before this moment is not trusted.
    private var outlookClosedAt: Date?
    // Outlook came to the front since it started. macOS sometimes starts Outlook in the
    // background for a few seconds; such runs do not touch the count.
    private var outlookUsed = false
    // Working hours from the last good read, so a sync hiccup does not lose them.
    private var knownHours: WorkingHours? {
        get {
            guard let data = UserDefaults.standard.data(forKey: "workingHours") else { return nil }
            return try? JSONDecoder().decode(WorkingHours.self, from: data)
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "workingHours")
        }
    }

    override init() {
        super.init()
        item.autosaveName = bundleID
        if let button = item.button {
            let image = NSImage(systemSymbolName: "envelope", accessibilityDescription: "Unread messages")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
        }
        let menu = NSMenu()
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Outlook", action: #selector(openOutlook), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(appChanged(_:)), name: name, object: nil)
        }
        outlookUsed = outlookIsOpen  // already open at login or after reinstall: assume it is in use
        let timer = Timer.scheduledTimer(
            timeInterval: 60, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        timer.tolerance = 10
        self.timer = timer
        refresh()
    }

    @objc func refresh() {
        // A cloud-only file may take a moment to download: read off the main thread.
        guard !reading else { return }
        reading = true
        let started = Date()
        reader.async {
            let outcome = Result { try readSnapshot() }
            DispatchQueue.main.async {
                self.reading = false
                self.render(outcome)
            }
        }
        // A read can wait on macOS asking for file access, or on OneDrive while offline;
        // the old number must not stay on screen as if it were current meanwhile.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            guard self.reading, Date().timeIntervalSince(started) >= 30,
                  self.knownHours?.contains(Date()) ?? true, !self.outlookInUse else { return }
            self.show(title: " ?", info: "Waiting for OneDrive (file access or download)")
        }
    }

    @objc func appChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == outlookBundleID else { return }
        if notification.name == NSWorkspace.didActivateApplicationNotification {
            outlookUsed = true
        } else {
            if outlookUsed { outlookClosedAt = Date() }
            outlookUsed = false
        }
        refresh()
    }

    private var outlookIsOpen: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == outlookBundleID }
    }

    private var outlookInUse: Bool { outlookUsed && outlookIsOpen }

    private func render(_ outcome: Result<Snapshot, Error>) {
        let now = Date()
        var snapshot: Snapshot?
        var problem: String?
        switch outcome {
        case .success(let read):
            snapshot = read
            if let hours = read.hours, hours != knownHours { knownHours = hours }
        case .failure(ReadError.unreadable(let detail)):
            problem = "Cannot read the file in OneDrive"
            note("cannot read \(dataFile.path): \(detail)")
        case .failure(let error):
            problem = "The file in OneDrive is malformed"
            note("cannot parse \(dataFile.path): \(error)")
        }

        guard let hours = knownHours else {
            // Never read the working hours: show the problem rather than nothing.
            show(title: " ?", info: problem ?? "No working hours yet")
            return
        }
        guard hours.contains(now) else {
            item.isVisible = false
            note("hidden: outside working hours")
            return
        }
        guard !outlookInUse else {
            // Mail is being read right now; the last count may already be out of date.
            show(title: " …", info: "Outlook is open; the count returns after it is closed")
            return
        }
        guard let snapshot, let unread = snapshot.unread else {
            show(title: " ?", info: problem ?? "No unread count yet")
            return
        }
        let checked = snapshot.checked
        if let closed = outlookClosedAt {
            if let checked, checked > closed {
                outlookClosedAt = nil
            } else if now.timeIntervalSince(closed) < staleAfter {
                show(title: " …", info: "Updating after Outlook was closed")
                return
            }
        }
        let stale = checked.map { now.timeIntervalSince($0) > staleAfter } ?? true
        let status = checked.map { checked in
            "Checked at \(clock(checked))"
                + (stale ? ", not updated since" : ", next around \(clock(checked + flowInterval))")
        }
        show(title: " \(unread)\(stale ? "?" : "")", info: status ?? "Check time unknown")
    }

    private func clock(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }

    private func show(title: String, info text: String) {
        item.button?.title = title
        info.title = text
        item.isVisible = true
        note("shown:\(title) | \(text)")
    }

    private func note(_ message: String) {
        guard message != lastLogged else { return }
        lastLogged = message
        log.notice("\(message, privacy: .public)")
    }

    @objc func openOutlook() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Outlook") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// A windowless app may otherwise be quit by macOS when idle, and launchd would not restart it.
ProcessInfo.processInfo.disableAutomaticTermination("menu bar counter")
ProcessInfo.processInfo.disableSuddenTermination()
// Processes started by launchd may not download cloud-only (dataless) files by default.
setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
               IOPOL_MATERIALIZE_DATALESS_FILES_ON)
let controller = Controller()
app.run()
