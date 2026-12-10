// macos-outlook-unread-menubar: logic without UI, so that it can be tested on its own.
//
// A Power Automate flow runs every five minutes and writes unread.json to OneDrive:
//   unread.unreadItemCount                       unread messages in the Inbox
//   checked                                      when the flow ran (UTC)
//   workingHours.value[0].workingHours           working days, hours and time zone from Outlook

import Foundation

/// How often the flow runs.
let flowInterval: TimeInterval = 5 * 60
/// How old the flow's result may get before the number is marked "?".
let staleAfter: TimeInterval = 20 * 60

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

struct Snapshot: Equatable {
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

/// "09:00:00.0000000" → 540.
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

/// The content of unread.json as the flow writes it.
func parseSnapshot(_ data: Data) throws -> Snapshot {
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

/// What the menu bar item shows.
struct Display: Equatable {
    var visible: Bool
    var title: String = ""
    var info: String = ""
    /// The data is newer than the moment Outlook was closed, so that moment can be forgotten.
    var outlookCloseSettled = false

    static let hidden = Display(visible: false)
}

/// Decides what to show from the last read of the file and the state of Outlook.
/// - Parameters:
///   - snapshot: the last successful read, nil if the read failed.
///   - problem: why the read failed, shown when there is nothing better.
///   - hours: the working hours known so far (from this or an earlier read).
///   - outlookInUse: Outlook is running and came to the front since it started.
///   - outlookClosedAt: when Outlook was last closed after being used, if the count since then
///     has not been refreshed yet.
///   - clock: formats a time for the menu.
func display(snapshot: Snapshot?, problem: String?, hours: WorkingHours?, now: Date,
             outlookInUse: Bool, outlookClosedAt: Date?, clock: (Date) -> String) -> Display {
    guard let hours else {
        // Never read the working hours: show the problem rather than nothing.
        return Display(visible: true, title: " ?", info: problem ?? "No working hours yet")
    }
    guard hours.contains(now) else { return .hidden }
    guard !outlookInUse else {
        // Mail is being read right now; the last count may already be out of date.
        return Display(visible: true, title: " …", info: "Outlook is open; the count returns after it is closed")
    }
    guard let snapshot, let unread = snapshot.unread else {
        return Display(visible: true, title: " ?", info: problem ?? "No unread count yet")
    }
    let checked = snapshot.checked
    var settled = false
    if let closed = outlookClosedAt {
        if let checked, checked > closed {
            settled = true
        } else if now.timeIntervalSince(closed) < staleAfter {
            return Display(visible: true, title: " …", info: "Updating after Outlook was closed")
        }
    }
    let stale = checked.map { now.timeIntervalSince($0) > staleAfter } ?? true
    let status = checked.map { checked in
        "Checked at \(clock(checked))"
            + (stale ? ", not updated since" : ", next around \(clock(checked + flowInterval))")
    }
    return Display(visible: true, title: " \(unread)\(stale ? "?" : "")",
                   info: status ?? "Check time unknown", outlookCloseSettled: settled)
}
