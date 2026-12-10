// Tests for Sources/Core.swift. Plain Swift, no XCTest, so they run with the Command Line Tools.
// Run with ./test.sh

import Foundation

var failures = 0
var checks = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String,
            file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL \(file):\(line): \(message)")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #fileID, line: UInt = #line) {
    expect(actual == expected, "\(message) expected \(expected), got \(actual)", file: file, line: line)
}

func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("FAIL \(name): threw \(error)") }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
}

func date(_ iso: String) -> Date { parseDate(iso)! }

let utcClock: (Date) -> String = { date in
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
}

// Monday to Friday, 09:00–18:00 UTC.
let weekdays = WorkingHours(
    days: ["monday", "tuesday", "wednesday", "thursday", "friday"],
    startMinute: 9 * 60, endMinute: 18 * 60, timeZone: "UTC")
// Thursday 10 December 2026.
let thursday10 = date("2026-12-10T10:00:00Z")

func show(_ snapshot: Snapshot?, problem: String? = nil, hours: WorkingHours? = weekdays,
          now: Date = thursday10, outlookInUse: Bool = false, outlookClosedAt: Date? = nil) -> Display {
    display(snapshot: snapshot, problem: problem, hours: hours, now: now,
            outlookInUse: outlookInUse, outlookClosedAt: outlookClosedAt, clock: utcClock)
}

// MARK: - Parsing

test("minutes reads Outlook's time of day") {
    expectEqual(minutes("09:00:00.0000000"), 540)
    expectEqual(minutes("18:30:00"), 18 * 60 + 30)
    expectEqual(minutes("garbage"), nil)
    expectEqual(minutes(nil), nil)
}

test("parseDate accepts Power Automate's seven fraction digits") {
    expectEqual(parseDate("2026-12-10T09:05:27.6818301Z"), date("2026-12-10T09:05:27Z"))
    expectEqual(parseDate("2026-12-10T09:05:27Z")?.timeIntervalSince1970, 1_796_893_527)
    expectEqual(parseDate("not a date"), nil)
}

test("ianaTimeZone maps Windows names and keeps IANA ones") {
    expectEqual(ianaTimeZone("W. Europe Standard Time"), "Europe/Berlin")
    expectEqual(ianaTimeZone("GMT Standard Time"), "Europe/London")
    expectEqual(ianaTimeZone("Europe/Paris"), "Europe/Paris")
    expectEqual(ianaTimeZone("No Such Time Zone"), TimeZone.current.identifier)
}

test("parseSnapshot reads the file the flow writes") {
    let json = """
    {"unread": {"@odata.context": "x", "id": "y", "unreadItemCount": 3},
     "checked": "2026-12-10T09:05:27.6818301Z",
     "workingHours": {"value": [{"scheduleId": "you@example.com", "workingHours": {
        "daysOfWeek": ["Monday", "tuesday"], "startTime": "08:30:00.0000000",
        "endTime": "17:00:00.0000000", "timeZone": {"name": "W. Europe Standard Time"}}}]}}
    """
    let snapshot = try parseSnapshot(Data(json.utf8))
    expectEqual(snapshot.unread, 3)
    expectEqual(snapshot.checked, date("2026-12-10T09:05:27Z"))
    expectEqual(snapshot.hours, WorkingHours(days: ["monday", "tuesday"], startMinute: 510,
                                              endMinute: 1020, timeZone: "Europe/Berlin"))
}

test("parseSnapshot tolerates the empty starter file") {
    expectEqual(try parseSnapshot(Data("{}".utf8)), Snapshot())
}

test("parseSnapshot rejects what is not a JSON object") {
    for text in ["", "not json", "[1, 2]"] {
        do {
            _ = try parseSnapshot(Data(text.utf8))
            expect(false, "\"\(text)\" should be rejected")
        } catch ReadError.malformed {
        } catch {
            expect(false, "\"\(text)\" threw \(error)")
        }
    }
}

// MARK: - Working hours

test("working hours: inside, edges, weekend, time zone") {
    expect(weekdays.contains(thursday10), "Thursday 10:00 is working time")
    expect(weekdays.contains(date("2026-12-10T09:00:00Z")), "start is inclusive")
    expect(!weekdays.contains(date("2026-12-10T08:59:00Z")), "before start")
    expect(!weekdays.contains(date("2026-12-10T18:00:00Z")), "end is exclusive")
    expect(!weekdays.contains(date("2026-12-12T10:00:00Z")), "Saturday")
    let berlin = WorkingHours(days: weekdays.days, startMinute: 9 * 60, endMinute: 18 * 60,
                              timeZone: "Europe/Berlin")
    expect(berlin.contains(date("2026-12-10T08:30:00Z")), "08:30 UTC is 09:30 in Berlin")
    expect(!berlin.contains(date("2026-12-10T17:30:00Z")), "17:30 UTC is 18:30 in Berlin")
}

// MARK: - What the menu bar shows

let fresh = Snapshot(unread: 3, checked: date("2026-12-10T09:55:00Z"), hours: weekdays)

test("fresh count during working hours") {
    expectEqual(show(fresh), Display(visible: true, title: " 3",
                                     info: "Checked at 09:55, next around 10:00"))
    expectEqual(show(Snapshot(unread: 0, checked: fresh.checked)).title, " 0", "zero is shown")
}

test("nothing outside working hours") {
    expectEqual(show(fresh, now: date("2026-12-10T19:00:00Z")), .hidden)
    expectEqual(show(fresh, now: date("2026-12-12T10:00:00Z")), .hidden)
    expectEqual(show(fresh, now: date("2026-12-10T19:00:00Z"), outlookInUse: true), .hidden)
}

test("stale data gets a question mark") {
    let old = Snapshot(unread: 3, checked: date("2026-12-10T09:35:00Z"))
    expectEqual(show(old), Display(visible: true, title: " 3?", info: "Checked at 09:35, not updated since"))
    expectEqual(show(Snapshot(unread: 3, checked: nil)),
                Display(visible: true, title: " 3?", info: "Check time unknown"))
}

test("problems are shown as a question mark") {
    expectEqual(show(nil, problem: "Cannot read the file in OneDrive", hours: nil),
                Display(visible: true, title: " ?", info: "Cannot read the file in OneDrive"))
    expectEqual(show(Snapshot(), hours: nil), Display(visible: true, title: " ?", info: "No working hours yet"))
    expectEqual(show(nil, problem: "The file in OneDrive is malformed"),
                Display(visible: true, title: " ?", info: "The file in OneDrive is malformed"))
    expectEqual(show(Snapshot(unread: nil, checked: fresh.checked)).info, "No unread count yet")
}

test("Outlook in use shows an ellipsis") {
    expectEqual(show(fresh, outlookInUse: true).title, " …")
}

test("after Outlook is closed the old count is not shown") {
    let closed = date("2026-12-10T09:58:00Z")
    let waiting = show(fresh, outlookClosedAt: closed)
    expectEqual(waiting.title, " …", "data from 09:55 predates closing at 09:58")
    expect(!waiting.outlookCloseSettled, "still waiting")

    let newer = Snapshot(unread: 1, checked: date("2026-12-10T10:00:00Z"))
    let settled = show(newer, now: date("2026-12-10T10:01:00Z"), outlookClosedAt: closed)
    expectEqual(settled.title, " 1")
    expect(settled.outlookCloseSettled, "data from 10:00 is newer than closing")

    let longAgo = show(fresh, now: date("2026-12-10T10:20:00Z"), outlookClosedAt: closed)
    expectEqual(longAgo.title, " 3?", "after 20 minutes without new data the old count returns marked")
}

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
