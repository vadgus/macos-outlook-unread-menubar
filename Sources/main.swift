// macos-outlook-unread-menubar: the number of unread Outlook Inbox messages in the menu bar.
//
// OneDrive syncs unread.json (see Core.swift) to this Mac. This app only reads it, once a minute
// and after wake: during the Outlook working hours it shows an envelope with the number
// (0 included), "…" while Outlook is in use, and nothing outside working hours.
//
// Usage: macos-outlook-unread-menubar <path to the synced unread.json>   (install.sh passes it)

import AppKit
import os

let bundleID = "local.macos-outlook-unread-menubar"
let outlookBundleID = "com.microsoft.Outlook"
let dataPath: String? = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
let dataFile = URL(fileURLWithPath: ((dataPath ?? "") as NSString).expandingTildeInPath)
let log = Logger(subsystem: bundleID, category: "app")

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
    return try parseSnapshot(data)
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
            self.show(Display(visible: true, title: " ?", info: "Waiting for OneDrive (file access or download)"))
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
        let result = display(
            snapshot: snapshot, problem: problem, hours: knownHours, now: Date(),
            outlookInUse: outlookInUse, outlookClosedAt: outlookClosedAt,
            clock: { DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short) })
        if result.outlookCloseSettled { outlookClosedAt = nil }
        show(result)
    }

    private func show(_ display: Display) {
        item.isVisible = display.visible
        guard display.visible else {
            note("hidden")
            return
        }
        item.button?.title = display.title
        info.title = display.info
        note("shown:\(display.title) | \(display.info)")
    }

    private func note(_ message: String) {
        guard message != lastLogged else { return }
        lastLogged = message
        log.notice("\(message, privacy: .public)")
    }

    @objc func openOutlook() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: outlookBundleID) {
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
