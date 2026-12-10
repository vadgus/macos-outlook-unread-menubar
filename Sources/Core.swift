// macos-outlook-unread-menubar: logic without UI, so that it can be tested on its own.
//
// A Power Automate flow runs every five minutes and writes unread.json to OneDrive:
//   unread.unreadItemCount                       unread messages in the Inbox
//   checked                                      when the flow ran (UTC)
//   workingHours.value[0].workingHours           working days, hours and time zone from Outlook

import Foundation

let appName = "macos-outlook-unread-menubar"
let appVersion = "1.0.0"

/// How often the flow runs.
let flowInterval: TimeInterval = 5 * 60
/// How old the flow's result may get before the number is marked "?".
let staleAfter: TimeInterval = 20 * 60

struct WorkingHours: Codable, Equatable {
    var days: [String]      // "monday" ... "sunday", as Outlook writes them
    var startMinute: Int    // minutes after midnight, in timeZone
    var endMinute: Int      // may be at or before startMinute for hours that cross midnight
    var timeZone: String?   // IANA identifier, if Outlook's zone could be resolved

    static let dayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    var usesMacTimeZone: Bool { timeZone == nil }

    func contains(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return false }
        let today = Self.dayNames[weekday - 1]
        let yesterday = Self.dayNames[(weekday + 5) % 7]
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if startMinute < endMinute {
            return days.contains(today) && startMinute <= minute && minute < endMinute
        }
        // Hours that cross midnight (22:00–06:00), or the whole day when start equals end.
        return (days.contains(today) && minute >= startMinute)
            || (days.contains(yesterday) && minute < endMinute)
    }
}

/// A flow start can be specified to 100 ns. Two adjacent starts can round to the same Date.
struct FlowStart: Codable, Comparable {
    let seconds: Int64
    let nanoseconds: Int

    var date: Date {
        Date(timeIntervalSinceReferenceDate: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.seconds, lhs.nanoseconds) < (rhs.seconds, rhs.nanoseconds)
    }

    init?(_ text: String?) {
        guard let parts = text?.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\.([0-9]{1,9}))?(Z|[+-][0-9]{2}:?[0-9]{2})/),
              let whole = ISO8601DateFormatter().date(from: String(parts.1 + parts.3)) else { return nil }
        let fraction = parts.2 ?? ""
        seconds = Int64(whole.timeIntervalSinceReferenceDate)
        nanoseconds = Int(fraction + String(repeating: "0", count: 9 - fraction.count))!
    }
}

struct Snapshot: Codable, Equatable {
    var unread: Int?
    var start: FlowStart?
    var hours: WorkingHours?

    var checked: Date? { start?.date }

    /// The starter file `{}`: the flow has not run yet.
    var isEmpty: Bool { unread == nil && checked == nil && hours == nil }

    func usabilityProblem(now: Date) -> String? {
        let age = freshness(of: checked, now: now)
        if age == .future {
            return "Not usable yet. The check time is in the future. Check the clock."
        }
        guard unread != nil, hours != nil, age == .fresh else {
            return "Not usable yet. The flow must write the unread count, the working hours and "
                + "a check time less than \(Int(staleAfter / 60)) minutes old."
        }
        return nil
    }
}

enum ReadError: Error, Equatable { case missing, denied, unreadable(String), malformed(String) }

struct OutlookQuit: Codable, Equatable {
    let at: Date
    let latestStart: FlowStart?
    static let overdueMessage = "No new count since Outlook was quit"

    func precedes(_ start: FlowStart?) -> Bool {
        guard let start else { return false }
        // Compare within the flow's second: converting its full timestamp to Date can round
        // two adjacent flow ticks on opposite sides of the quit to the same instant.
        let wholeSecond = Date(timeIntervalSinceReferenceDate: Double(start.seconds))
        guard Double(start.nanoseconds) / 1_000_000_000 > at.timeIntervalSince(wholeSecond) else { return false }
        return latestStart.map { start > $0 } ?? true
    }

    func waitDeadline(for start: FlowStart?) -> Date? {
        precedes(start) ? nil : at.addingTimeInterval(staleAfter)
    }
}

/// OneDrive can deliver an earlier flow run after a later one, even across app restarts.
struct SnapshotHistory {
    private struct Accepted: Codable, Equatable {
        var snapshot: Snapshot?
        var hours: WorkingHours?
        var outlookQuit: OutlookQuit?
    }

    private let defaults: UserDefaults
    private let key: String
    private var accepted: Accepted {
        didSet {
            if oldValue != accepted { save() }
        }
    }
    var knownHours: WorkingHours? { accepted.hours }
    var outlookQuit: OutlookQuit? { accepted.outlookQuit }

    init(dataFile: URL, defaults: UserDefaults) {
        self.defaults = defaults
        let path = dataFile.path
        key = "acceptedSnapshot:" + path
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: key), let record = try? decoder.decode(Accepted.self, from: data) {
            accepted = record
        } else {
            accepted = Accepted()
            if defaults.string(forKey: "workingHoursFile") == dataFile.path,
               let data = defaults.data(forKey: "workingHours") {
                accepted.hours = try? decoder.decode(WorkingHours.self, from: data)
            }
        }
        // Earlier builds stored only the time of the quit, separately from the snapshot.
        let closeKey = "outlookClosedAt:" + path
        if let closed = defaults.object(forKey: closeKey) as? Date {
            if accepted.outlookQuit == nil {
                accepted.outlookQuit = OutlookQuit(at: closed, latestStart: accepted.snapshot?.start)
                save()
            }
            defaults.removeObject(forKey: closeKey)
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accepted) { defaults.set(data, forKey: key) }
    }

    private mutating func discardFutureSnapshot(now: Date) {
        if freshness(of: accepted.snapshot?.checked, now: now) == .future {
            accepted.snapshot = nil
        }
    }

    mutating func recordOutlookQuit(at now: Date) {
        discardFutureSnapshot(now: now)
        accepted.outlookQuit = OutlookQuit(at: now, latestStart: accepted.snapshot?.start)
    }

    mutating func settleOutlookQuit() {
        accepted.outlookQuit = nil
    }

    mutating func receive(_ read: Snapshot, now: Date) -> Snapshot {
        discardFutureSnapshot(now: now)
        guard let start = read.start else { return read }
        if let latest = accepted.snapshot, let previousStart = latest.start, start < previousStart {
            return latest
        }
        // A newly observed timestamp too far ahead of the Mac clock cannot advance the cache.
        guard freshness(of: read.checked, now: now) != .future else { return read }
        accepted = Accepted(snapshot: read, hours: read.hours ?? accepted.hours, outlookQuit: outlookQuit)
        return read
    }
}

/// File Provider can block a coordinated read indefinitely. Use a monotonic clock that
/// includes sleep, so waking up cannot extend the deadline for that read.
struct ReadWatchdog {
    struct Attempt: Equatable {
        fileprivate let id = UUID()
        let warnAt: ContinuousClock.Instant
        let restartAt: ContinuousClock.Instant
    }

    enum Action { case ignore, warn, accept, restart }
    private var active: Attempt?

    mutating func begin(at now: ContinuousClock.Instant = .now) -> Attempt? {
        guard active == nil else { return nil }
        let attempt = Attempt(warnAt: now + .milliseconds(30_000), restartAt: now + .milliseconds(600_000))
        active = attempt
        return attempt
    }

    mutating func action(for attempt: Attempt, finished: Bool, at now: ContinuousClock.Instant = .now) -> Action {
        guard active == attempt else { return .ignore }
        if now >= attempt.restartAt {
            active = nil
            return .restart
        }
        if finished {
            active = nil
            return .accept
        }
        return now >= attempt.warnAt ? .warn : .ignore
    }
}

private typealias WindowsZoneMapper = @convention(c) (
    UnsafePointer<UInt16>, Int32, UnsafePointer<CChar>?, UnsafeMutablePointer<UInt16>, Int32,
    UnsafeMutablePointer<Int32>
) -> Int32

/// ICU's Windows-to-IANA mapping, looked up once.
private let windowsZoneMapper: WindowsZoneMapper? = {
    guard let icu = dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY),
          let symbol = dlsym(icu, "ucal_getTimeZoneIDForWindowsID") else { return nil }
    return unsafeBitCast(symbol, to: WindowsZoneMapper.self)
}()

/// Outlook may give a Windows time zone name ("W. Europe Standard Time"); ICU in macOS maps it to IANA.
func ianaTimeZone(_ name: String) -> String? {
    if TimeZone(identifier: name) != nil { return name }
    guard !name.isEmpty, let mapper = windowsZoneMapper else { return nil }
    let windowsName = Array(name.utf16)
    guard let nameLength = Int32(exactly: windowsName.count) else { return nil }
    var result = [UInt16](repeating: 0, count: 64)
    var status: Int32 = 0
    let length = mapper(windowsName, nameLength, nil, &result, Int32(result.count), &status)
    guard status <= 0, length > 0, length <= result.count else { return nil }
    let identifier = String(utf16CodeUnits: result, count: Int(length))
    return TimeZone(identifier: identifier) != nil ? identifier : nil
}

/// "09:00:00.0000000" → 540; nil unless it is a valid time of day (24:00 allowed).
func minutes(_ time: String?) -> Int? {
    guard let parts = time?.wholeMatch(of: /([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?/),
          let hours = Int(parts.1), let mins = Int(parts.2), let seconds = Int(parts.3 ?? "00"),
          hours <= 24, mins < 60, seconds < 60,
          hours < 24 || (mins == 0 && seconds == 0 && (parts.4 ?? "").allSatisfy({ $0 == "0" })) else {
        return nil
    }
    return hours * 60 + mins
}

/// The content of unread.json as the flow writes it. Missing parts stay nil (the starter file is
/// `{}`); parts that are present but wrong are rejected with the reason.
func parseSnapshot(_ data: Data) throws -> Snapshot {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw ReadError.malformed("not a JSON object")
    }
    var snapshot = Snapshot()
    if let unread = root["unread"] {
        guard let number = (unread as? [String: Any])?["unreadItemCount"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int(exactly: number.doubleValue), count >= 0 else {
            throw ReadError.malformed("unread.unreadItemCount is not a count")
        }
        snapshot.unread = count
    }
    if let checked = root["checked"] {
        guard let start = FlowStart(checked as? String) else {
            throw ReadError.malformed("checked is not a date and time")
        }
        snapshot.start = start
    }
    if let workingHours = root["workingHours"] {
        guard let schedules = (workingHours as? [String: Any])?["value"] as? [[String: Any]],
              let hours = schedules.first?["workingHours"] as? [String: Any] else {
            throw ReadError.malformed("workingHours has no working hours")
        }
        let days = (hours["daysOfWeek"] as? [String])?.map { $0.lowercased() } ?? []
        guard !days.isEmpty, days.allSatisfy(WorkingHours.dayNames.contains) else {
            throw ReadError.malformed("workingHours has no valid working days")
        }
        guard let start = minutes(hours["startTime"] as? String),
              let end = minutes(hours["endTime"] as? String) else {
            throw ReadError.malformed("workingHours has an invalid start or end time")
        }
        let zone = (hours["timeZone"] as? [String: Any])?["name"] as? String ?? ""
        snapshot.hours = WorkingHours(days: days, startMinute: start % (24 * 60),
                                      endMinute: end % (24 * 60), timeZone: ianaTimeZone(zone))
    }
    return snapshot
}

/// What the menu bar item shows.
struct Display: Equatable {
    var visible: Bool
    var title: String = ""
    var info: String = ""
    /// The run started after the quit and after the last run accepted before it.
    var outlookCloseSettled = false

    static let hidden = Display(visible: false, info: "Outside working hours")
}

enum SnapshotFreshness { case missing, future, stale, fresh }

func freshness(of checked: Date?, now: Date) -> SnapshotFreshness {
    guard let checked else { return .missing }
    if checked.timeIntervalSince(now) > 5 * 60 { return .future }
    if now.timeIntervalSince(checked) >= staleAfter { return .stale }
    return .fresh
}

/// Decides what to show from the last read of the file and the state of Outlook.
/// - Parameters:
///   - snapshot: the last successful read, nil if the read failed.
///   - problem: why the read failed, shown when there is nothing better.
///   - hours: the working hours known so far (from this or an earlier read).
///   - outlookInUse: Outlook is running and came to the front since it started.
///   - outlookQuit: the last quit still waiting for a later flow run.
///   - clock: formats a time for the menu.
func display(snapshot: Snapshot?, problem: String?, hours: WorkingHours?, now: Date,
             outlookInUse: Bool, outlookQuit: OutlookQuit?, clock: (Date) -> String) -> Display {
    let waitingForFlow = snapshot?.isEmpty == true ? "Waiting for the first run of the flow" : nil
    guard let hours else {
        // Never read the working hours: show the problem rather than nothing.
        return Display(visible: true, title: " ?", info: problem ?? waitingForFlow ?? "No working hours yet")
    }
    guard hours.contains(now) else { return .hidden }
    guard !outlookInUse else {
        // Mail is being read right now; the last count may already be out of date.
        return Display(visible: true, title: " …", info: "Outlook is running; the count returns after you quit it")
    }
    guard let snapshot, let unread = snapshot.unread else {
        return Display(visible: true, title: " ?", info: problem ?? waitingForFlow ?? "No unread count yet")
    }
    let checked = snapshot.checked
    let checkFreshness = freshness(of: checked, now: now)
    if checkFreshness == .future {
        return Display(visible: true, title: " \(unread)?", info: "The check time is in the future; check the clock")
    }
    if let deadline = outlookQuit?.waitDeadline(for: snapshot.start) {
        if now < deadline {
            return Display(visible: true, title: " …", info: "Updating after Outlook was quit")
        }
        return Display(visible: true, title: " \(unread)?", info: OutlookQuit.overdueMessage)
    }
    let stale = checkFreshness != .fresh
    let status = checked.map { checked in
        "Checked at \(clock(checked))"
            + (stale ? ", not updated since" : " · updates every \(Int(flowInterval / 60)) min")
    }
    return Display(visible: true, title: " \(unread)\(stale ? "?" : "")",
                   info: status ?? "Check time unknown", outlookCloseSettled: outlookQuit != nil)
}

// MARK: - Self-check

/// What the running app last showed, written to a small file so that `--status` can report it
/// without needing access to OneDrive itself.
struct AppStatus: Codable, Equatable {
    var version: String
    var updated: Date
    var dataFile: String
    var visible: Bool
    var title: String
    var info: String
    var readProblem: String?
    var pid: Int32?
    var firstReadComplete: Bool?
    var snapshot: Snapshot?
    var postQuitDeadlineMilliseconds: Int64?
}

/// `--status`: a human-readable report and an exit code (0 healthy, 1 not running, 2 a problem).
func statusReport(_ status: AppStatus?, now: Date, clock: (Date) -> String) -> (text: String, code: Int32) {
    guard let status else {
        return ("\(appName) is not running: it has written no status yet. Run install.sh.", 1)
    }
    let age = now.timeIntervalSince(status.updated)
    var lines = ["\(appName) \(status.version)", "Data file: \(status.dataFile)"]
    if let pid = status.pid { lines.append("PID: \(pid)") }
    guard age >= 0 else {
        lines.append("Cannot verify the app is running: last status is in the future. Check the Mac clock.")
        return (lines.joined(separator: "\n"), 1)
    }
    guard age <= 180 else {
        lines.append("Not running: last status at \(clock(status.updated)), \(Int(age / 60)) min ago.")
        return (lines.joined(separator: "\n"), 1)
    }
    let item = status.visible ? "✉\(status.title)" : "nothing"
    lines.append("Menu bar: \(item) (\(status.info))")
    let problem: String?
    if let readProblem = status.readProblem {
        problem = "Read problem: \(readProblem)"
    } else if let snapshot = status.snapshot {
        let overdue = status.postQuitDeadlineMilliseconds.map { deadline in
            now.timeIntervalSince1970 * 1000 >= Double(deadline)
        } ?? false
        problem = snapshot.usabilityProblem(now: now) ?? (overdue ? OutlookQuit.overdueMessage : nil)
    } else {
        problem = status.firstReadComplete == false ? "Waiting for the first OneDrive read."
            : "No data health information in this status."
    }
    if let problem { lines.append(problem) }
    lines.append("Status updated \(Int(age)) s ago.")
    return (lines.joined(separator: "\n"), problem == nil ? 0 : 2)
}

/// `--check FILE`: what the app would show for this file right now, and whether it is healthy
/// (0 healthy, 2 the file cannot be used).
func checkReport(_ snapshot: Snapshot, now: Date, clock: (Date) -> String) -> (text: String, code: Int32) {
    var lines: [String] = []
    lines.append("Unread: " + (snapshot.unread.map(String.init) ?? "missing"))
    lines.append("Checked: " + (snapshot.checked.map {
        "\(clock($0)), \(Int(abs(now.timeIntervalSince($0)) / 60)) min \($0 > now ? "ahead" : "ago")"
    } ?? "missing"))
    if let hours = snapshot.hours {
        func hhmm(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
        lines.append("Working hours: \(hours.days.joined(separator: ", ")) "
            + "\(hhmm(hours.startMinute))–\(hhmm(hours.endMinute)) \(hours.timeZone ?? TimeZone.current.identifier)"
            + " (now \(hours.contains(now) ? "inside" : "outside"))")
        if hours.usesMacTimeZone {
            lines.append("Outlook time zone unsupported or missing. Using the Mac's time zone.")
        }
    } else {
        lines.append("Working hours: missing")
    }
    let shown = display(snapshot: snapshot, problem: nil, hours: snapshot.hours, now: now,
                        outlookInUse: false, outlookQuit: nil, clock: clock)
    lines.append("Menu bar now: " + (shown.visible ? "✉\(shown.title) (\(shown.info))" : "nothing (\(shown.info))"))
    let problem = snapshot.usabilityProblem(now: now)
    if let problem { lines.append(problem) }
    return (lines.joined(separator: "\n"), problem == nil ? 0 : 2)
}
