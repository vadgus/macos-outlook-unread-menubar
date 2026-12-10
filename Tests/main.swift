// Tests for Sources/Core.swift. Plain Swift, no XCTest, so they run with the Command Line Tools.
// Run with ./test.sh

import Foundation

var failures = 0
var checks = 0

@MainActor
func expect(_ condition: @autoclosure () -> Bool, _ message: String,
            file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL \(file):\(line): \(message)")
    }
}

@MainActor
func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #fileID, line: UInt = #line) {
    expect(actual == expected, "\(message) expected \(expected), got \(actual)", file: file, line: line)
}

@MainActor
func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("FAIL \(name): threw \(error)") }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
}

func date(_ iso: String) -> Date { FlowStart(iso)!.date }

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
// Thursday 15 January 2026.
let thursday10 = date("2026-01-15T10:00:00Z")

@MainActor
func show(_ snapshot: Snapshot?, problem: String? = nil, hours: WorkingHours? = weekdays,
          now: Date = thursday10, outlookInUse: Bool = false, outlookQuit: OutlookQuit? = nil) -> Display {
    display(snapshot: snapshot, problem: problem, hours: hours, now: now,
            outlookInUse: outlookInUse, outlookQuit: outlookQuit, clock: utcClock)
}

// MARK: - Parsing

test("minutes reads Outlook's time of day") {
    expectEqual(minutes("09:00"), 540)
    expectEqual(minutes("09:00:00.0000000"), 540)
    expectEqual(minutes("18:30:59"), 18 * 60 + 30)
    expectEqual(minutes("23:59:59.9999999"), 23 * 60 + 59)
    expectEqual(minutes("24:00"), 24 * 60)
    expectEqual(minutes("garbage"), nil)
    expectEqual(minutes(nil), nil)
}

test("minutes validates the entire ASCII time of day") {
    for bad in ["+9:00", "09:+9", "０９:００", "09:00:0", "09:00:60", "09:00:00junk",
                "09:00:00:", "09:00:00.", "09:00:00.٠", "09:00:00.0junk", "09:00\n",
                "24:00:01", "24:00:00.0000001"] {
        expectEqual(minutes(bad), nil, bad.debugDescription)
    }
}

test("flow start preserves all seven fraction digits and normalizes offsets") {
    let precise = FlowStart("2026-01-15T08:00:03.1234567Z")
    expectEqual(precise?.nanoseconds, 123_456_700)
    expectEqual(precise, FlowStart("2026-01-15T09:00:03.1234567+01:00"))
    expectEqual(FlowStart("2026-01-15T08:00:03Z")?.date.timeIntervalSince1970, 1_768_464_003)
    expectEqual(FlowStart("not a date"), nil)
}

test("ianaTimeZone maps Windows names and keeps IANA ones") {
    expectEqual(ianaTimeZone("W. Europe Standard Time"), "Europe/Berlin")
    expectEqual(ianaTimeZone("GMT Standard Time"), "Europe/London")
    expectEqual(ianaTimeZone("Europe/Paris"), "Europe/Paris")
    expectEqual(ianaTimeZone("No Such Time Zone"), nil)
}

test("parseSnapshot reads the file the flow writes") {
    let json = """
    {"unread": {"@odata.context": "x", "id": "y", "unreadItemCount": 3},
     "checked": "2026-01-15T08:00:03.1234567Z",
     "workingHours": {"value": [{"scheduleId": "you@example.com", "workingHours": {
        "daysOfWeek": ["Monday", "tuesday"], "startTime": "08:30:00.0000000",
        "endTime": "17:00:00.0000000", "timeZone": {"name": "W. Europe Standard Time"}}}]}}
    """
    let snapshot = try parseSnapshot(Data(json.utf8))
    expectEqual(snapshot.unread, 3)
    expectEqual(snapshot.start, FlowStart("2026-01-15T08:00:03.1234567Z"))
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
    expect(weekdays.contains(date("2026-01-15T09:00:00Z")), "start is inclusive")
    expect(!weekdays.contains(date("2026-01-15T08:59:00Z")), "before start")
    expect(!weekdays.contains(date("2026-01-15T18:00:00Z")), "end is exclusive")
    expect(!weekdays.contains(date("2026-01-17T10:00:00Z")), "Saturday")
    let berlin = WorkingHours(days: weekdays.days, startMinute: 9 * 60, endMinute: 18 * 60,
                              timeZone: "Europe/Berlin")
    expect(berlin.contains(date("2026-01-15T08:30:00Z")), "08:30 UTC is 09:30 in Berlin")
    expect(!berlin.contains(date("2026-01-15T17:30:00Z")), "17:30 UTC is 18:30 in Berlin")
}

// MARK: - What the menu bar shows

let fresh = Snapshot(unread: 3, start: FlowStart("2026-01-15T09:55:00Z"), hours: weekdays)

test("fresh count during working hours") {
    expectEqual(show(fresh), Display(visible: true, title: " 3",
                                     info: "Checked at 09:55 · updates every 5 min"))
    expectEqual(show(Snapshot(unread: 0, start: fresh.start)).title, " 0", "zero is shown")
}

test("nothing outside working hours") {
    expectEqual(show(fresh, now: date("2026-01-15T19:00:00Z")), .hidden)
    expectEqual(show(fresh, now: date("2026-01-17T10:00:00Z")), .hidden)
    expectEqual(show(fresh, now: date("2026-01-15T19:00:00Z"), outlookInUse: true), .hidden)
}

test("stale data gets a question mark") {
    let old = Snapshot(unread: 3, start: FlowStart("2026-01-15T09:35:00Z"))
    expectEqual(show(old), Display(visible: true, title: " 3?", info: "Checked at 09:35, not updated since"))
    expectEqual(show(Snapshot(unread: 3)),
                Display(visible: true, title: " 3?", info: "Check time unknown"))
}

test("problems are shown as a question mark") {
    expectEqual(show(nil, problem: "Cannot read the file in OneDrive", hours: nil),
                Display(visible: true, title: " ?", info: "Cannot read the file in OneDrive"))
    expectEqual(show(Snapshot(), hours: nil),
                Display(visible: true, title: " ?", info: "Waiting for the first run of the flow"))
    expectEqual(show(nil, hours: nil), Display(visible: true, title: " ?", info: "No working hours yet"))
    expectEqual(show(nil, problem: "The file in OneDrive is malformed"),
                Display(visible: true, title: " ?", info: "The file in OneDrive is malformed"))
    expectEqual(show(Snapshot(unread: nil, start: fresh.start)).info, "No unread count yet")
}

test("Outlook in use shows an ellipsis") {
    expectEqual(show(fresh, outlookInUse: true).title, " …")
}

test("after Outlook is closed the old count is not shown") {
    let quit = OutlookQuit(at: date("2026-01-15T09:58:00Z"), latestStart: fresh.start)
    let waiting = show(fresh, outlookQuit: quit)
    expectEqual(waiting.title, " …", "data from 09:55 predates closing at 09:58")
    expect(!waiting.outlookCloseSettled, "still waiting")

    let newer = Snapshot(unread: 1, start: FlowStart("2026-01-15T10:00:00Z"))
    let settled = show(newer, now: date("2026-01-15T10:01:00Z"), outlookQuit: quit)
    expectEqual(settled.title, " 1")
    expect(settled.outlookCloseSettled, "data from 10:00 is newer than closing")

    let longAgo = show(fresh, now: date("2026-01-15T10:20:00Z"), outlookQuit: quit)
    expectEqual(longAgo.title, " 3?", "after 20 minutes without new data the old count returns marked")
}

// MARK: - Validation and edge cases found in review

test("delayed flow runs cannot replace a settled count or schedule, including after a restart") {
    let suite = "test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = URL(fileURLWithPath: "/test/account-a/unread.json")
    let otherFile = URL(fileURLWithPath: "/test/account-b/unread.json")
    var beforeQuit = fresh
    beforeQuit.hours?.days = ["sunday"]
    let closed = date("2026-01-15T09:58:00Z")
    let afterQuit = Snapshot(unread: 1, start: FlowStart("2026-01-15T09:59:00Z"), hours: weekdays)

    var history = SnapshotHistory(dataFile: file, defaults: defaults)
    _ = history.receive(beforeQuit, now: thursday10)
    history.recordOutlookQuit(at: closed)
    let update = history.receive(afterQuit, now: thursday10)
    expect(show(update, hours: history.knownHours, outlookQuit: history.outlookQuit).outlookCloseSettled,
           "the run after quitting clears the marker")
    history.settleOutlookQuit()
    let delayed = history.receive(beforeQuit, now: thursday10)
    expectEqual(show(delayed, hours: history.knownHours).title, " 1", "the quit marker is now gone")
    expectEqual(history.knownHours, weekdays, "a delayed Sunday schedule cannot hide the count")
    expectEqual(show(nil, problem: "Read failed", hours: history.knownHours).title, " ?", "a read error stays visible")

    var other = SnapshotHistory(dataFile: otherFile, defaults: defaults)
    expectEqual(other.receive(beforeQuit, now: thursday10), beforeQuit, "another file has its own history")
    var restarted = SnapshotHistory(dataFile: file, defaults: UserDefaults(suiteName: suite)!)
    expectEqual(restarted.receive(beforeQuit, now: thursday10), afterQuit, "recover latest on the next good read")
    expectEqual(restarted.knownHours, weekdays)

    var future = beforeQuit
    future.start = FlowStart("2026-01-15T20:00:00Z")
    expectEqual(restarted.receive(future, now: thursday10), future, "a clock error stays diagnosable")
    expectEqual(restarted.knownHours, weekdays, "a future run cannot change the remembered hours")
    expectEqual(restarted.receive(beforeQuit, now: thursday10), afterQuit, "a future timestamp cannot poison ordering")
    var next = afterQuit
    next.start = FlowStart("2026-01-15T10:00:00.1234568Z")
    expectEqual(restarted.receive(next, now: thursday10), next)
    var earlier = next
    earlier.start = FlowStart("2026-01-15T10:00:00.1234567Z")
    earlier.unread = 8
    expectEqual(restarted.receive(earlier, now: thursday10), next, "order runs even one flow clock tick apart")
}

@MainActor
func rejects(_ json: String, because reason: String) {
    do {
        _ = try parseSnapshot(Data(json.utf8))
        expect(false, "accepted \(json)")
    } catch ReadError.malformed(let why) {
        expect(why.contains(reason), "\(json): \(why)")
    } catch {
        expect(false, "\(json) threw \(error)")
    }
}

test("restarting before a post-quit run preserves the wait and its original deadline") {
    let suite = "test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = URL(fileURLWithPath: "/test/account-a/unread.json")
    let otherFile = URL(fileURLWithPath: "/test/account-b/unread.json")
    var history = SnapshotHistory(dataFile: file, defaults: defaults)
    _ = history.receive(fresh, now: thursday10)
    let closed = date("2026-01-15T09:58:00Z")
    history.recordOutlookQuit(at: closed)

    var restarted = SnapshotHistory(dataFile: file, defaults: UserDefaults(suiteName: suite)!)
    expectEqual(SnapshotHistory(dataFile: otherFile, defaults: defaults).outlookQuit, nil)
    let old = restarted.receive(fresh, now: thursday10)
    expectEqual(show(old, outlookQuit: restarted.outlookQuit).title, " …")
    expectEqual(show(old, now: closed.addingTimeInterval(staleAfter),
                     outlookQuit: restarted.outlookQuit).title, " 3?")
    expectEqual(restarted.outlookQuit?.at, closed)
    var newer = fresh
    newer.start = FlowStart("2026-01-15T10:00:00Z")
    let update = restarted.receive(newer, now: thursday10)
    let display = show(update, outlookQuit: restarted.outlookQuit)
    expect(display.outlookCloseSettled, "the newer run settles the persisted close time")
    if display.outlookCloseSettled { restarted.settleOutlookQuit() }
    expectEqual(SnapshotHistory(dataFile: file, defaults: defaults).outlookQuit, nil)
}

test("a cached run ahead of the Mac clock cannot settle a quit, even after restart") {
    let suite = "test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = URL(fileURLWithPath: "/test/unread.json")
    let before = Snapshot(unread: 3, start: FlowStart("2026-01-15T10:04:00.0000003Z"), hours: weekdays)
    let closed = thursday10.addingTimeInterval(60)
    var history = SnapshotHistory(dataFile: file, defaults: defaults)
    _ = history.receive(before, now: thursday10)
    history.recordOutlookQuit(at: closed)
    expectEqual(show(before, now: closed, outlookQuit: history.outlookQuit).title, " …", "redraw at quit")

    var restarted = SnapshotHistory(dataFile: file, defaults: UserDefaults(suiteName: suite)!)
    let same = restarted.receive(before, now: closed)
    let waiting = show(same, now: closed, outlookQuit: restarted.outlookQuit)
    expect(!waiting.outlookCloseSettled, "rereading the same file cannot settle the quit")
    expectEqual(waiting.title, " …")
    expectEqual(show(same, now: closed.addingTimeInterval(staleAfter), outlookQuit: restarted.outlookQuit).title,
                " 3?", "mark the count after the quit deadline even when its timestamp is only 17 minutes old")

    let after = Snapshot(unread: 0, start: FlowStart("2026-01-15T10:04:00.0000004Z"), hours: weekdays)
    expectEqual(before.checked, after.checked, "these adjacent flow ticks round to the same Date")
    let betweenTicks = OutlookQuit(at: before.checked!, latestStart: nil)
    expect(!betweenTicks.precedes(before.start) && betweenTicks.precedes(after.start),
           "compare the exact flow tick with the Mac quit instant")
    let next = restarted.receive(after, now: closed)
    let result = show(next, now: closed, outlookQuit: restarted.outlookQuit)
    expectEqual(result.title, " 0")
    expect(result.outlookCloseSettled, "a genuinely newer accepted start settles the quit")
}

test("a stored quit from an earlier build retains its deadline and captures its last accepted run") {
    let suite = "test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = URL(fileURLWithPath: "/test/unread.json")
    var history = SnapshotHistory(dataFile: file, defaults: defaults)
    _ = history.receive(fresh, now: thursday10)
    defaults.set(thursday10, forKey: "outlookClosedAt:" + file.path)
    history = SnapshotHistory(dataFile: file, defaults: defaults)
    expectEqual(history.outlookQuit, OutlookQuit(at: thursday10, latestStart: fresh.start))
    var equalToQuit = fresh
    equalToQuit.start = FlowStart("2026-01-15T10:00:00Z")
    _ = history.receive(equalToQuit, now: thursday10)
    history = SnapshotHistory(dataFile: file, defaults: defaults)
    expectEqual(history.outlookQuit?.latestStart, fresh.start, "later reads preserve the boundary recorded at quit")
    expectEqual(show(equalToQuit, outlookQuit: history.outlookQuit).title, " …", "strictly after both boundaries")
    history.settleOutlookQuit()
    expectEqual(SnapshotHistory(dataFile: file, defaults: defaults).outlookQuit, nil)
}

test("correcting the clock discards an invalid cached flow start") {
    let suite = "test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = URL(fileURLWithPath: "/test/unread.json")
    var history = SnapshotHistory(dataFile: file, defaults: defaults)
    var distant = fresh
    distant.start = FlowStart("2099-01-15T10:00:00Z")
    distant.unread = 99
    _ = history.receive(distant, now: distant.checked!)
    history = SnapshotHistory(dataFile: file, defaults: UserDefaults(suiteName: suite)!)
    expectEqual(history.receive(fresh, now: thursday10), fresh, "accept the current file after a restart")
    history = SnapshotHistory(dataFile: file, defaults: defaults)
    expectEqual(history.receive(Snapshot(unread: 5, start: FlowStart("2026-01-15T09:50:00Z")), now: thursday10),
                fresh, "persist the corrected ordering")

    let threshold = fresh.checked!.addingTimeInterval(-300)
    let older = Snapshot(unread: 2, start: FlowStart("2026-01-15T09:49:00Z"))
    expectEqual(history.receive(older, now: threshold), fresh, "exactly five minutes ahead remains valid")
    expectEqual(history.receive(older, now: threshold.addingTimeInterval(-0.001)), older,
                "a cached time beyond the allowance cannot reject a valid file")

    _ = history.receive(distant, now: distant.checked!)
    history.recordOutlookQuit(at: thursday10)
    expectEqual(history.outlookQuit?.latestStart, nil, "a new quit cannot capture an invalid future cache")
}

test("parseSnapshot rejects counts that are not counts") {
    rejects(#"{"unread": {"unreadItemCount": true}}"#, because: "not a count")
    rejects(#"{"unread": {"unreadItemCount": -3}}"#, because: "not a count")
    rejects(#"{"unread": {"unreadItemCount": 2.5}}"#, because: "not a count")
    rejects(#"{"unread": {"unreadItemCount": "3"}}"#, because: "not a count")
    rejects(#"{"unread": {}}"#, because: "not a count")
    expectEqual(try parseSnapshot(Data(#"{"unread": {"unreadItemCount": 0}}"#.utf8)).unread, 0)
}

test("parseSnapshot rejects bad check times and working hours") {
    rejects(#"{"checked": "yesterday"}"#, because: "checked")
    let zone = #""timeZone": {"name": "UTC"}"#
    rejects(#"{"workingHours": {"value": []}}"#, because: "no working hours")
    rejects(#"{"workingHours": {"value": [{"workingHours": {"daysOfWeek": [], "startTime": "09:00:00", "endTime": "18:00:00", \#(zone)}}]}}"#, because: "working days")
    rejects(#"{"workingHours": {"value": [{"workingHours": {"daysOfWeek": ["funday"], "startTime": "09:00:00", "endTime": "18:00:00", \#(zone)}}]}}"#, because: "working days")
    for bad in ["09:99:00", "09::30", "25:00:00", "-1:00:00", "9:00:00", "99999999999999999999:00"] {
        rejects(#"{"workingHours": {"value": [{"workingHours": {"daysOfWeek": ["monday"], "startTime": "\#(bad)", "endTime": "18:00:00", \#(zone)}}]}}"#, because: "start or end time")
    }
    expectEqual(minutes("24:00:00.0000000"), 24 * 60, "midnight at the end of the day")
    expectEqual(minutes("24:30:00"), nil)
}

test("hours that cross midnight") {
    let night = WorkingHours(days: ["thursday"], startMinute: 22 * 60, endMinute: 6 * 60, timeZone: "UTC")
    expect(night.contains(date("2026-01-15T23:00:00Z")), "Thursday 23:00")
    expect(night.contains(date("2026-01-16T05:59:00Z")), "Friday 05:59 belongs to Thursday's shift")
    expect(!night.contains(date("2026-01-16T06:00:00Z")), "Friday 06:00 is after the shift")
    expect(!night.contains(date("2026-01-15T05:00:00Z")), "Thursday 05:00 belongs to Wednesday, not listed")
    expect(!night.contains(date("2026-01-15T21:59:00Z")), "before the shift")
    let allDay = WorkingHours(days: ["thursday"], startMinute: 0, endMinute: 0, timeZone: "UTC")
    expect(allDay.contains(date("2026-01-15T00:00:00Z")) && allDay.contains(date("2026-01-15T23:59:00Z")),
           "start equal to end is the whole day")
}

test("a check time from the future is not trusted") {
    let future = Snapshot(unread: 3, start: FlowStart("2026-01-15T10:30:00Z"))
    expectEqual(show(future).title, " 3?")
    let skew = Snapshot(unread: 3, start: FlowStart("2026-01-15T10:02:00Z"))
    expectEqual(show(skew).title, " 3", "two minutes of clock skew is fine")
}

test("exactly twenty minutes is stale, and the Outlook wait ends at the same moment") {
    let start = FlowStart("2026-01-15T09:40:00Z")
    expectEqual(show(Snapshot(unread: 3, start: start)).title, " 3?")
    let quit = OutlookQuit(at: date("2026-01-15T09:40:00Z"), latestStart: nil)
    expectEqual(show(Snapshot(unread: 3, start: FlowStart("2026-01-15T09:39:00Z")), outlookQuit: quit).title, " 3?",
                "after the wait the old count returns only with a question mark")
}

// MARK: - Self-check reports

test("a blocked read warns, then restarts once and rejects its late result") {
    let start = ContinuousClock.now
    var watchdog = ReadWatchdog()
    let read = try requireAttempt(watchdog.begin(at: start))
    expectEqual(read.warnAt, start + .seconds(30))
    expectEqual(read.restartAt, start + .seconds(600))
    expectEqual(watchdog.begin(at: read.warnAt), nil, "only one coordinated read at a time")
    expectEqual(watchdog.action(for: read, finished: false, at: start), .ignore)
    expectEqual(watchdog.action(for: read, finished: false, at: read.warnAt), .warn)
    expectEqual(watchdog.action(for: read, finished: false, at: read.restartAt), .restart)
    let next = try requireAttempt(watchdog.begin(at: read.restartAt))
    expectEqual(watchdog.action(for: read, finished: true, at: read.restartAt), .ignore)
    expectEqual(watchdog.action(for: read, finished: false, at: read.restartAt), .ignore)
    expectEqual(watchdog.action(for: next, finished: true, at: next.restartAt - .milliseconds(1)), .accept)
    expectEqual(watchdog.action(for: next, finished: false, at: next.restartAt), .ignore)
}

test("completion at the hard deadline cannot win a race with the watchdog") {
    var watchdog = ReadWatchdog()
    let read = try requireAttempt(watchdog.begin())
    expectEqual(watchdog.action(for: read, finished: true, at: read.restartAt), .restart)
    expectEqual(watchdog.action(for: read, finished: true, at: read.restartAt), .ignore)
}

func requireAttempt(_ attempt: ReadWatchdog.Attempt?) throws -> ReadWatchdog.Attempt {
    guard let attempt else { throw TestError.noReadStarted }
    return attempt
}

enum TestError: Error { case noReadStarted }

test("version is semantic") {
    expect(appVersion.split(separator: ".").count == 3 && appVersion.allSatisfy { $0.isNumber || $0 == "." },
           "\(appVersion) is MAJOR.MINOR.PATCH")
}

test("--status reports a healthy, a stale and a missing app") {
    let status = AppStatus(version: "1.0.0", updated: date("2026-01-15T09:59:30Z"), dataFile: "/x/unread.json",
                           visible: true, title: " 3", info: "Checked at 09:55 · updates every 5 min",
                           firstReadComplete: true, snapshot: fresh)
    let healthy = statusReport(status, now: thursday10, clock: utcClock)
    expectEqual(healthy.code, 0)
    expect(healthy.text.contains("Menu bar: ✉ 3 (Checked at 09:55"), healthy.text)

    var hidden = status; hidden.visible = false; hidden.info = "Outside working hours"
    let quiet = statusReport(hidden, now: thursday10, clock: utcClock)
    expectEqual(quiet.code, 0)
    expect(quiet.text.contains("Menu bar: nothing (Outside working hours)"), quiet.text)

    var problem = status; problem.snapshot = nil; problem.readProblem = "Cannot read the file in OneDrive"
    expectEqual(statusReport(problem, now: thursday10, clock: utcClock).code, 2)

    var old = status; old.updated = date("2026-01-15T09:50:00Z")
    let stopped = statusReport(old, now: thursday10, clock: utcClock)
    expectEqual(stopped.code, 1)
    expect(stopped.text.contains("Not running"), stopped.text)

    expectEqual(statusReport(nil, now: thursday10, clock: utcClock).code, 1)
}

test("--status accepts heartbeat ages from zero through three minutes inclusive") {
    var record = AppStatus(version: appVersion, updated: thursday10, dataFile: "/test/unread.json",
                           visible: false, title: "", info: "Outside working hours",
                           firstReadComplete: true, snapshot: fresh)
    for (age, code): (TimeInterval, Int32) in [(-0.001, 1), (0, 0), (180, 0), (180.001, 1)] {
        record.updated = thursday10.addingTimeInterval(-age)
        expectEqual(statusReport(record, now: thursday10, clock: utcClock).code, code, "heartbeat age \(age)")
    }
}

test("--status and --check agree on data health even when the menu hides the count") {
    let evening = date("2026-01-15T19:00:00Z")
    for checked in ["2026-01-15T18:40:00Z", "2026-01-15T18:40:00.001Z",
                    "2026-01-15T19:05:00Z", "2026-01-15T19:05:00.001Z", nil] {
        var sample = fresh
        sample.start = FlowStart(checked)
        let expected = checkReport(sample, now: evening, clock: utcClock)
        let record = AppStatus(version: appVersion, updated: evening.addingTimeInterval(-30),
                               dataFile: "/test/unread.json", visible: false, title: "",
                               info: "Outside working hours", firstReadComplete: true, snapshot: sample)
        let reported = statusReport(record, now: evening, clock: utcClock)
        expectEqual(reported.code, expected.code, "checked \(checked ?? "missing")")
        if expected.code == 2 {
            expect(reported.text.contains("Not usable yet"), reported.text)
        }
    }
    for partial in [Snapshot(unread: 3, start: fresh.start), Snapshot(start: fresh.start, hours: weekdays)] {
        let record = AppStatus(version: appVersion, updated: thursday10, dataFile: "/test/unread.json",
                               visible: true, title: " …", info: "Outlook is running",
                               firstReadComplete: true, snapshot: partial)
        expectEqual(statusReport(record, now: thursday10, clock: utcClock).code, 2)
    }
}

test("--status reports a read failure even when the menu hides the count") {
    let problem = "No access to OneDrive files"
    var status = AppStatus(version: appVersion, updated: thursday10, dataFile: "/test/unread.json",
                           visible: false, title: "", info: "Outside working hours",
                           readProblem: problem, pid: 123, firstReadComplete: true)
    let data = try JSONEncoder().encode(status)
    let saved = try JSONDecoder().decode(AppStatus.self, from: data)
    expectEqual(saved.pid, 123, "identify the process that wrote this status")
    let hidden = statusReport(saved, now: thursday10, clock: utcClock)
    expectEqual(hidden.code, 2)
    expect(hidden.text.contains("PID: 123"), hidden.text)
    expect(hidden.text.contains("Menu bar: nothing (Outside working hours)"), hidden.text)
    expect(hidden.text.contains(problem), hidden.text)
    status.visible = true
    status.title = " …"
    status.info = "Outlook is running"
    expectEqual(statusReport(status, now: thursday10, clock: utcClock).code, 2)
    status.readProblem = nil
    status.snapshot = fresh
    expectEqual(statusReport(status, now: thursday10, clock: utcClock).code, 0)
}

test("--status reports an overdue post-quit count even while its flow timestamp is fresh") {
    let closed = thursday10.addingTimeInterval(60)
    var before = fresh
    before.start = FlowStart("2026-01-15T10:04:00Z")
    let quit = OutlookQuit(at: closed, latestStart: before.start)
    let deadline = quit.waitDeadline(for: before.start)!
    for visible in [true, false] {
        let record = AppStatus(version: appVersion, updated: deadline.addingTimeInterval(-30),
                               dataFile: "/test/unread.json", visible: visible, title: visible ? " 3?" : "",
                               info: visible ? OutlookQuit.overdueMessage : "Outside working hours",
                               firstReadComplete: true, snapshot: before,
                               postQuitDeadlineMilliseconds: Int64(deadline.timeIntervalSince1970 * 1000))
        expectEqual(statusReport(record, now: deadline.addingTimeInterval(-0.001), clock: utcClock).code, 0)
        let reported = statusReport(record, now: deadline, clock: utcClock)
        expectEqual(reported.code, 2)
        expect(reported.text.contains(OutlookQuit.overdueMessage), reported.text)
        expectEqual(checkReport(before, now: deadline, clock: utcClock).code, 0, "the file itself is still usable")
    }
}

test("--check accepts a fresh file and rejects an incomplete one") {
    let good = checkReport(fresh, now: thursday10, clock: utcClock)
    expectEqual(good.code, 0)
    expect(good.text.contains("Unread: 3"), good.text)
    expect(good.text.contains("Working hours: monday, tuesday, wednesday, thursday, friday 09:00–18:00 UTC (now inside)"),
           good.text)
    expect(good.text.contains("Menu bar now: ✉ 3"), good.text)

    let empty = checkReport(Snapshot(), now: thursday10, clock: utcClock)
    expectEqual(empty.code, 2)
    expect(empty.text.contains("Not usable yet"), empty.text)

    let old = Snapshot(unread: 3, start: FlowStart("2026-01-15T09:00:00Z"), hours: weekdays)
    expectEqual(checkReport(old, now: thursday10, clock: utcClock).code, 2, "an hour-old file is not usable")
}

test("--check and the menu agree on freshness at both boundaries") {
    for (offset, title, code): (TimeInterval, String, Int32) in [
        (-1_200, " 3?", 2), (-1_199.999, " 3", 0), (300, " 3", 0), (300.001, " 3?", 2)
    ] {
        let now = fresh.checked!.addingTimeInterval(-offset)
        expectEqual(show(fresh, now: now).title, title, "check time is \(offset) seconds from now")
        expectEqual(checkReport(fresh, now: now, clock: utcClock).code, code,
                    "check time is \(offset) seconds from now")
    }
}

test("--check reports a future timestamp outside working hours") {
    var sample = fresh
    let evening = date("2026-01-15T19:00:00Z")
    sample.start = FlowStart("2026-01-15T20:00:00Z")
    let report = checkReport(sample, now: evening, clock: utcClock)
    expectEqual(report.code, 2)
    expect(report.text.contains("in the future"), report.text)
    expect(report.text.contains("Menu bar now: nothing"), report.text)
}

test("--check reports when working hours use the Mac's time zone") {
    let json = """
    {"workingHours": {"value": [{"workingHours": {
        "daysOfWeek": ["thursday"], "startTime": "08:30:00", "endTime": "17:00:00",
        "timeZone": {"name": "No Such Time Zone"}}}]}}
    """
    var sample = fresh
    sample.hours = try parseSnapshot(Data(json.utf8)).hours
    let report = checkReport(sample, now: thursday10, clock: utcClock)
    expectEqual(report.code, 0, "the fallback schedule remains usable")
    expect(report.text.contains("08:30–17:00 \(TimeZone.current.identifier)"), report.text)
    expect(report.text.contains("Outlook time zone unsupported or missing"), report.text)
}

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
