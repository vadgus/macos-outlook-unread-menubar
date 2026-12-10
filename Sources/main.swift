// macos-outlook-unread-menubar: the number of unread Outlook Inbox messages in the menu bar.
//
// OneDrive syncs unread.json (see Core.swift) to this Mac. The app only reads it, once a minute
// and after wake: during the Outlook working hours it shows an envelope with the number
// (0 included), "…" while Outlook is in use, and nothing outside working hours.

import AppKit
import os

let usage = """
    Usage:
      \(appName) PATH            run the menu bar app for unread.json at PATH (install.sh does this)
      \(appName) --status        what the running app shows now; exit 0 healthy, 1 not running, 2 problem
      \(appName) --check PATH    what the app would show for the file at PATH; exit 0 if usable
      \(appName) --version
    """

let bundleID = "local.\(appName)"
let outlookBundleID = "com.microsoft.Outlook"
let log = Logger(subsystem: bundleID, category: "app")

enum Paths {
    /// What the app last showed, for `--status`. Not in OneDrive, so any terminal can read it.
    static let status = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/\(appName)/status.json")
}

func shortTime(_ date: Date) -> String {
    DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
}

/// Reads the file the way File Provider (OneDrive) expects, so a cloud-only file is downloaded first.
func readFileData(_ url: URL) throws -> Data {
    var coordinationError: NSError?
    var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
    NSFileCoordinator(filePresenter: nil).coordinate(
        readingItemAt: url, options: [.withoutChanges], error: &coordinationError
    ) { url in
        result = Result { try Data(contentsOf: url) }
    }
    if let coordinationError { throw coordinationError }
    return try result.get()
}

func readSnapshot(at url: URL) throws -> Snapshot {
    let data: Data
    do {
        data = try readFileData(url)
    } catch {
        let nsError = error as NSError
        let posix = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError)
            || (posix?.domain == NSPOSIXErrorDomain && posix?.code == Int(ENOENT)) {
            throw ReadError.missing
        }
        if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError)
            || (posix?.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix?.code)) {
            throw ReadError.denied
        }
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map {
            " (\($0.domain) \($0.code))"
        } ?? ""
        throw ReadError.unreadable("\(nsError.domain) \(nsError.code)\(underlying)")
    }
    return try parseSnapshot(data)
}

/// Reads on a queue of its own: a read can block for a long time (macOS asking for access,
/// OneDrive offline), and it must not tie up Swift's shared threads.
enum Reader {
    static let queue = DispatchQueue(label: "\(appName).reader", qos: .utility)

    static func read(_ url: URL) async -> Result<Snapshot, Error> {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Result { try readSnapshot(at: url) }) }
        }
    }
}

@MainActor
final class Controller: NSObject {
    private let dataFile: URL
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var timer: Timer?
    private var lastLogged = ""
    private var watchdog = ReadWatchdog()
    private var watchdogTimer: Task<Void, Never>?
    private var lastSnapshot: Snapshot?   // the last read and its problem, to redraw without reading
    private var lastProblem: String?
    private var firstReadComplete = false
    // Outlook came to the front since it started. macOS sometimes starts Outlook in the
    // background for a few seconds; such runs do not touch the count.
    private var outlookUsed = false
    private var history: SnapshotHistory
    private var usesMacTimeZone = false
    private var knownHours: WorkingHours? { history.knownHours ?? lastSnapshot?.hours }

    init(dataFile: URL) {
        self.dataFile = dataFile
        history = SnapshotHistory(dataFile: dataFile, defaults: .standard)
        super.init()
        item.autosaveName = bundleID
        item.isVisible = false  // until the first read has finished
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
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: outlookBundleID) != nil {
            let open = NSMenuItem(title: "Open Outlook", action: #selector(openOutlook), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        }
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
        // The installer can identify this process even while the first read waits for permission.
        writeStatus(Display(visible: false, info: "Waiting for OneDrive (first read)"))
        refresh()
    }

    @objc func refresh() {
        // Redraw at once from what is known (Outlook or the time of day may have changed), then
        // read the file again unless a read is still under way.
        render()
        guard let attempt = watchdog.begin() else { return }
        let file = dataFile
        Task { [weak self] in
            let outcome = await Reader.read(file)
            self?.updateRead(attempt, outcome: outcome)
        }
        // A read can wait on macOS asking for file access, or on OneDrive while offline;
        // the old number must not stay on screen as if it were current meanwhile.
        watchdogTimer = Task { [weak self] in
            do {
                try await Task.sleep(until: attempt.warnAt, clock: .continuous)
                self?.updateRead(attempt)
                try await Task.sleep(until: attempt.restartAt, clock: .continuous)
                self?.updateRead(attempt)
            } catch { /* The read finished. */ }
        }
    }

    private func updateRead(_ attempt: ReadWatchdog.Attempt, outcome: Result<Snapshot, Error>? = nil) {
        switch watchdog.action(for: attempt, finished: outcome != nil) {
        case .ignore:
            return
        case .warn:
            lastProblem = "Waiting for OneDrive (file access or download)"
            lastSnapshot = nil
            note("Slow OneDrive read", dataFile.path)
            render()
        case .restart:
            log.error("OneDrive read timed out after ten minutes. Exiting so launchd can restart the app.")
            _exit(EXIT_FAILURE)
        case .accept:
            watchdogTimer?.cancel()
            if let outcome { finishRead(outcome) }
        }
    }

    @objc func appChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == outlookBundleID else { return }
        if notification.name == NSWorkspace.didActivateApplicationNotification {
            outlookUsed = true
        } else {
            if outlookUsed { history.recordOutlookQuit(at: Date()) }
            outlookUsed = false
        }
        refresh()
    }

    private var outlookIsOpen: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == outlookBundleID }
    }

    private var outlookInUse: Bool { outlookUsed && outlookIsOpen }

    private func finishRead(_ outcome: Result<Snapshot, Error>) {
        firstReadComplete = true
        switch outcome {
        case .success(let read):
            lastSnapshot = history.receive(read, now: Date())
            lastProblem = nil
            let fallback = knownHours?.usesMacTimeZone == true
            if fallback && !usesMacTimeZone {
                log.warning("Outlook time zone unsupported or missing. Using the Mac’s time zone.")
            }
            usesMacTimeZone = fallback
        case .failure(let error):
            lastSnapshot = nil
            switch error {
            case ReadError.missing:
                lastProblem = "The file is not there; check the path given to install.sh"
            case ReadError.denied:
                lastProblem = "No access to OneDrive files; see Troubleshooting in the setup guide"
            case ReadError.malformed(let why):
                lastProblem = "The file in OneDrive is malformed: \(why)"
            default:
                lastProblem = "Cannot read the file in OneDrive"
            }
            note("Cannot read data file", "\(dataFile.path): \(error)")
        }
        render()
    }

    private func render() {
        // Nothing to show before the first read has finished or the watchdog has spoken.
        guard lastSnapshot != nil || lastProblem != nil else { return }
        let result = display(
            snapshot: lastSnapshot, problem: lastProblem, hours: knownHours, now: Date(),
            outlookInUse: outlookInUse, outlookQuit: history.outlookQuit, clock: shortTime)
        if result.outlookCloseSettled { history.settleOutlookQuit() }
        show(result)
    }

    private func show(_ display: Display) {
        item.isVisible = display.visible
        if display.visible {
            item.button?.title = display.title
            info.title = display.info
        }
        note(display.visible ? "Menu visible" : "Menu hidden", "\(display.title) \(display.info)")
        writeStatus(display)
    }

    private func writeStatus(_ display: Display) {
        let deadlineMilliseconds = history.outlookQuit?.waitDeadline(for: lastSnapshot?.start).flatMap {
            Int64(exactly: ($0.timeIntervalSince1970 * 1000).rounded(.up))
        }
        let status = AppStatus(version: appVersion, updated: Date(), dataFile: dataFile.path,
                               visible: display.visible, title: display.title, info: display.info,
                               readProblem: lastProblem, pid: getpid(), firstReadComplete: firstReadComplete,
                               snapshot: lastSnapshot, postQuitDeadlineMilliseconds: deadlineMilliseconds)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(
                at: Paths.status.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(status).write(to: Paths.status, options: .atomic)
        } catch {
            note("Cannot write status", "\(Paths.status.path): \(error)")
        }
    }

    private func note(_ event: String, _ detail: String) {
        let message = "\(event): \(detail)"
        guard message != lastLogged else { return }
        lastLogged = message
        log.notice("\(event, privacy: .public): \(detail, privacy: .private)")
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

// MARK: - Command line

func readStatus(from url: URL) -> AppStatus? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(AppStatus.self, from: Data(contentsOf: url))
}

func printStatus(_ status: AppStatus?) -> Int32 {
    let report = statusReport(status, now: Date(), clock: shortTime)
    print(report.text)
    return report.code
}

func check(_ path: String) -> Int32 {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    print("File: \(url.path)")
    do {
        let report = checkReport(try readSnapshot(at: url), now: Date(), clock: shortTime)
        print(report.text)
        return report.code
    } catch ReadError.missing {
        print("No such file.")
    } catch ReadError.unreadable(let detail) {
        print("Cannot read it (\(detail)). A terminal may need its own permission for OneDrive files;")
        print("the installed app has its own. Use --status to see what the app reads.")
    } catch {
        print("Not the file the flow writes: \(error)")
    }
    return 2
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--version":
    print("\(appName) \(appVersion)")
    exit(0)
case "--help", "-h":
    print(usage)
    exit(0)
case "--status":
    exit(printStatus(readStatus(from: Paths.status)))
case "--install-status":
    // The installer supplies one immutable copy of the running app's status.
    guard arguments.count == 5, let pid = Int32(arguments[2]), pid > 0 else { exit(64) }
    guard let status = readStatus(from: URL(fileURLWithPath: arguments[1])),
          status.pid == pid, status.version == arguments[3], status.dataFile == arguments[4],
          let complete = status.firstReadComplete else { exit(1) }
    let code = printStatus(status)
    if !complete && code != 1 { exit(3) }  // Current heartbeat, still awaiting the first read.
    exit(code)
case "--check":
    guard arguments.count == 2 else { print(usage); exit(64) }
    exit(check(arguments[1]))
case let path? where !path.hasPrefix("-"):
    break
default:
    print(usage)
    exit(64)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// A windowless app may otherwise be quit by macOS when idle, and launchd would not restart it.
ProcessInfo.processInfo.disableAutomaticTermination("menu bar counter")
ProcessInfo.processInfo.disableSuddenTermination()
// Processes started by launchd may not download cloud-only (dataless) files by default.
setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
               IOPOL_MATERIALIZE_DATALESS_FILES_ON)
let controller = Controller(
    dataFile: URL(fileURLWithPath: (arguments[0] as NSString).expandingTildeInPath, isDirectory: false))
app.run()
