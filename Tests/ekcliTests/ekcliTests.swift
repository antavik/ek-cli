import ArgumentParser
import EventKit
import Foundation
import XCTest

@testable import ekcliCore

// MARK: - Tests

/// What `success` and `error` print is pinned by `JSONCompactTests`.
final class CommandOutputTests: XCTestCase {

    /// `install` and `mcp install` report an install that failed this way.
    func testSuccessDoesNotOverwriteExistingStatus() {
        let output = CommandOutput.success(["status": "custom"])
        let dict = output.toDictionary()
        XCTAssertEqual(dict["status"] as? String, "custom")
    }
}

/// The `--format json|csv|text` flag. A field added to a dict from `eventToDict`, `reminderToDict`, etc. has to reach
/// CSV and text output without a formatter change, or they lag JSON: every key is discovered from the data, and no
/// test below names a field the formatter knows about.
///
/// The JSON form is pinned by `JSONCompactTests`; what CSV and text do with control characters and formula-looking
/// cells by `OutputNeutralisationTests`.
final class OutputFormatTests: XCTestCase {

    // MARK: - CSV: primary row detection

    /// `--fields` can leave one column. CSV readers would skip a blank line there, shifting the later rows up.
    func testCSVKeepsARowWhoseOnlyCellIsEmpty() {
        let data: [String: Any] = ["reminders": [["dueDate": "a"], ["dueDate": NSNull()], ["dueDate": "c"]]]
        XCTAssertEqual(OutputFormatter.csv(from: data), "dueDate\r\na\r\n\"\"\r\nc")
    }

    func testCSVUsesTheListAsRows() {
        for key in ["events", "reminders", "calendars", "aliases"] {
            let output = CommandOutput.success([key: [["id": "1", "title": "Foo"]], "count": 1])
            XCTAssertEqual(output.format(.csv), "id,title\r\n1,Foo", key)
        }
    }

    func testCSVWrapsSingleEventInOneRow() {
        let output = CommandOutput.success([
            "event": ["id": "1", "title": "Foo"]
        ])
        let lines = output.format(.csv).components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "id,title")
        XCTAssertEqual(lines[1], "1,Foo")
    }

    // MARK: - CSV: flattening

    func testCSVFlattensNestedObjectsWithDotNotation() {
        let events: [[String: Any]] = [
            [
                "id": "1",
                "calendar": ["id": "cal-1", "title": "Work"],
                "a": ["b": ["c": "deep"]],
            ]
        ]
        XCTAssertEqual(
            CommandOutput.success(["events": events]).format(.csv),
            "a.b.c,calendar.id,calendar.title,id\r\ndeep,cal-1,Work,1")
    }

    // MARK: - CSV: RFC 4180 escaping

    /// Line breaks in a cell and plain cells are pinned by `OutputNeutralisationTests`.
    func testCSVQuotesFieldsContainingCommaOrDoubleQuote() {
        let cases: [(title: String, cell: String)] = [
            ("Hello, World", "\"Hello, World\""),
            ("She said \"hi\"", "\"She said \"\"hi\"\"\""),
        ]
        for (title, cell) in cases {
            let output = CommandOutput.success(["events": [["title": title]]])
            XCTAssertEqual(output.format(.csv), "title\r\n" + cell, title)
        }
    }

    // MARK: - CSV: union of keys + missing fields

    func testCSVHeaderIsUnionOfKeysAlphabetised() {
        let events: [[String: Any]] = [
            ["id": "1", "title": "A"],
            ["id": "2", "title": "B", "extra": "value"],
        ]
        let output = CommandOutput.success(["events": events])
        let lines = output.format(.csv).components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "extra,id,title")
        XCTAssertEqual(lines[1], ",1,A")  // first row missing `extra`
        XCTAssertEqual(lines[2], "value,2,B")
    }

    // MARK: - CSV: empty + error cases

    func testCSVEmptyEventsListProducesEmptyString() {
        let empty: [[String: Any]] = []
        let output = CommandOutput.success(["events": empty])
        XCTAssertEqual(output.format(.csv), "")
    }

    func testCSVErrorResponseProducesSingleRow() {
        let output = CommandOutput.error("Calendar not found")
        let csv = output.format(.csv)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "error,status")
        XCTAssertEqual(lines[1], "Calendar not found,error")
    }

    // MARK: - CSV: value coercion

    /// NSNull is an empty cell, a Bool is `true`/`false` (not `1`/`0`), and a whole number has no trailing `.0`.
    func testCSVRendersNullBoolAndIntegerValues() {
        let events: [[String: Any]] = [["allDay": true, "id": "1", "location": NSNull(), "priority": 5]]
        XCTAssertEqual(
            CommandOutput.success(["events": events]).format(.csv),
            "allDay,id,location,priority\r\ntrue,1,,5")
    }

    // MARK: - CSV: drift resistance (the headline property)

    /// `availability` (ekctl issue #2) and `attendees` (ekctl PR #6) are the two fields the maintainer worried about;
    /// an array such as `attendees` is JSON-encoded into one cell, which is quoted with its `"` doubled.
    func testCSVPicksUpArbitraryNewFieldsWithoutCodeChanges() {
        let events: [[String: Any]] = [
            [
                "id": "1",
                "availability": "busy",
                "attendees": [["name": "Jane"]],
                "someFieldAddedInTheFuture": "shows up automatically",
            ]
        ]
        XCTAssertEqual(
            CommandOutput.success(["events": events]).format(.csv),
            "attendees,availability,id,someFieldAddedInTheFuture\r\n"
                + "\"[{\"\"name\"\":\"\"Jane\"\"}]\",busy,1,shows up automatically")
    }

    // MARK: - Text format

    func testTextRendersSortedKeyValueLinesWithABlankLineBetweenItems() {
        let events: [[String: Any]] = [
            ["zzz": "1", "calendar": ["title": "Work"], "aaa": "2"],
            ["id": "2", "shinyNewField": "automatic"],
        ]
        XCTAssertEqual(
            CommandOutput.success(["events": events]).format(.text),
            "aaa: 2\ncalendar.title: Work\nzzz: 1\n\nid: 2\nshinyNewField: automatic")
    }

    func testTextRendersErrorResponse() {
        let output = CommandOutput.error("Calendar not found")
        let text = output.format(.text)
        XCTAssertTrue(text.contains("error: Calendar not found"))
        XCTAssertTrue(text.contains("status: error"))
    }

    func testTextEmptyListProducesEmpty() {
        let empty: [[String: Any]] = []
        let output = CommandOutput.success(["events": empty])
        XCTAssertEqual(output.format(.text), "")
    }

    // MARK: - OutputFormat enum

    /// `json` and `json-pretty` are read in `JSONCompactTests`.
    func testCSVAndTextAreAskedForByName() {
        XCTAssertEqual(OutputFormat(argument: "csv"), .csv)
        XCTAssertEqual(OutputFormat(argument: "text"), .text)
    }

    func testOutputFormatAllCases() {
        // `json-sparse`, the MCP server's own, is taken but not offered.
        XCTAssertEqual(Set(OutputFormat.allValueStrings), ["json", "csv", "text", "json-pretty"])
    }
}

/// The `--search` and `--availability` filters on `event list` and `--search` on `reminder list`, through the pure
/// `EventFilter` helpers. Which fields a search looks through is covered by `SearchFieldsTests`.
final class EventFilterTests: XCTestCase {

    // MARK: - matchesSearch

    func testMatchesSearch() {
        let matching: [(needle: String?, fields: [String?])] = [
            // No needle, or an empty one, is "no filter requested".
            (nil, ["whatever"]),
            ("", ["whatever"]),
            // First, middle and last field.
            ("stand", ["Daily Standup", "Office", nil]),
            ("office", ["Coffee", "Office HQ", "notes"]),
            ("plan", ["Standup", nil, "remember to plan Q3"]),
            // Case-insensitive on both sides.
            ("STANDUP", ["daily standup", nil, nil]),
            ("standup", ["DAILY STANDUP", nil, nil]),
            // A substring, not just a whole word.
            ("anding", ["understanding", nil, nil]),
        ]
        for (needle, fields) in matching {
            XCTAssertTrue(EventFilter.matchesSearch(needle, in: fields), "\(needle ?? "nil") in \(fields)")
        }

        let notMatching: [(needle: String, fields: [String?])] = [
            ("xyz", ["Daily Standup", "Office", "notes"]),
            ("anything", [nil, nil, nil]),
            ("anything", []),
        ]
        for (needle, fields) in notMatching {
            XCTAssertFalse(EventFilter.matchesSearch(needle, in: fields), "\(needle) in \(fields)")
        }
    }

    // MARK: - matchesAvailability

    /// Each filter value is the string its events show: see `testAvailabilityFilterRawValuesAreTheStringsARecordShows`.
    func testMatchesAvailability() {
        XCTAssertTrue(EventFilter.matchesAvailability(nil, eventAvailability: "busy"))
        XCTAssertTrue(EventFilter.matchesAvailability(.busy, eventAvailability: "busy"))
        XCTAssertTrue(EventFilter.matchesAvailability(.notSupported, eventAvailability: "notSupported"))
        XCTAssertFalse(EventFilter.matchesAvailability(.busy, eventAvailability: "free"))
    }

    // MARK: - AvailabilityFilter enum

    func testAvailabilityFilterExpressibleByArgument() {
        XCTAssertEqual(AvailabilityFilter(argument: "busy"), .busy)
        XCTAssertEqual(AvailabilityFilter(argument: "free"), .free)
        XCTAssertEqual(AvailabilityFilter(argument: "tentative"), .tentative)
        XCTAssertEqual(AvailabilityFilter(argument: "unavailable"), .unavailable)
        XCTAssertEqual(AvailabilityFilter(argument: "notSupported"), .notSupported)
        // ArgumentParser matches raw values exactly; only matchesAvailability ignores case, against an event's string.
        XCTAssertNil(AvailabilityFilter(argument: "BUSY"))
    }

    /// The filter is compared with the string a record shows: if they drift, `--availability busy` skips every event.
    func testAvailabilityFilterRawValuesAreTheStringsARecordShows() {
        let shown = [EKEventAvailability.busy, .free, .tentative, .unavailable, .notSupported]
            .map(EventKitManager.availabilityString)
        XCTAssertEqual(AvailabilityFilter.allCases.map(\.rawValue), shown)
    }
}

/// The date math behind the `today` / `tomorrow` / `next` subcommands. The helpers take `now` and `calendar` as
/// parameters, so the tests pin them to fixed instants and explicit timezones.
final class DateRangesTests: XCTestCase {

    /// A fixed timezone, so results don't depend on the machine. The DST tests need America/New_York's two transitions.
    private func calendar(in tzID: String = "America/New_York") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tzID)!
        return cal
    }

    private func date(
        _ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ sec: Int = 0,
        in cal: Calendar
    ) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = h
        components.minute = min
        components.second = sec
        return cal.date(from: components)!
    }

    // MARK: - today()

    func testTodayRunsFromLocalMidnightToTheNextOne() {
        let cal = calendar()
        // At 23:59 it is still THAT day's range, not the next day's.
        for now in [date(2026, 3, 15, 14, 30, in: cal), date(2026, 3, 15, 23, 59, in: cal)] {
            let (start, end) = DateRanges.today(now: now, calendar: cal)
            XCTAssertEqual(start, date(2026, 3, 15, 0, 0, in: cal), "start for \(now)")
            XCTAssertEqual(end, date(2026, 3, 16, 0, 0, in: cal), "end for \(now)")
        }
    }

    // MARK: - tomorrow()

    func testTomorrowRunsFromTheNextLocalMidnightToTheOneAfter() {
        let cal = calendar()
        let (start, end) = DateRanges.tomorrow(now: date(2026, 3, 15, 14, 30, in: cal), calendar: cal)
        XCTAssertEqual(start, date(2026, 3, 16, 0, 0, in: cal))
        XCTAssertEqual(end, date(2026, 3, 17, 0, 0, in: cal))
    }

    // MARK: - DST handling

    /// In America/New_York 2026-03-08 (spring forward) has only 23 hours and 2026-11-01 (fall back) has 25. Calendar
    /// arithmetic gets the right midnight where 86400-second arithmetic gets 1am or 11pm.
    func testTodayCorrectOnDaysTheClocksChange() {
        let cal = calendar(in: "America/New_York")
        let cases: [(day: (month: Int, day: Int), hours: Double)] = [
            ((3, 8), 23),
            ((11, 1), 25),
        ]
        for (day, hours) in cases {
            let now = date(2026, day.month, day.day, 15, 0, in: cal)
            let (start, end) = DateRanges.today(now: now, calendar: cal)

            XCTAssertEqual(start, date(2026, day.month, day.day, 0, 0, in: cal), "start of \(day)")
            XCTAssertEqual(end, date(2026, day.month, day.day + 1, 0, 0, in: cal), "end of \(day)")
            XCTAssertEqual(
                end.timeIntervalSince(start), hours * 3600, accuracy: 1.0,
                "\(day) is \(hours)h long, not 24")
        }
    }

    /// In America/Santiago the clocks go forward at midnight: 2026-09-06 starts at 01:00. A day counted on from there
    /// would end at 01:00 as well, an hour into the next day.
    func testADayWithoutAMidnightEndsWhereTheNextDayStarts() {
        let cal = calendar(in: "America/Santiago")
        let startOfThe6th = date(2026, 9, 6, 1, 0, in: cal)
        let startOfThe7th = date(2026, 9, 7, 0, 0, in: cal)
        XCTAssertEqual(cal.startOfDay(for: date(2026, 9, 6, 15, 0, in: cal)), startOfThe6th, "no midnight that day")

        let today = DateRanges.today(now: date(2026, 9, 6, 15, 0, in: cal), calendar: cal)
        XCTAssertEqual(today.start, startOfThe6th)
        XCTAssertEqual(today.end, startOfThe7th)

        let tomorrow = DateRanges.tomorrow(now: date(2026, 9, 5, 15, 0, in: cal), calendar: cal)
        XCTAssertEqual(tomorrow.start, startOfThe6th)
        XCTAssertEqual(tomorrow.end, startOfThe7th)

        // `--days 1` from the start of a day is that day; from any other moment it is 24 hours on the clock.
        XCTAssertEqual(DateRanges.nextWindow(now: startOfThe6th, days: 1, calendar: cal).end, startOfThe7th)
        XCTAssertEqual(
            DateRanges.nextWindow(now: date(2026, 9, 6, 15, 0, in: cal), days: 1, calendar: cal).end,
            date(2026, 9, 7, 15, 0, in: cal))
    }

    // MARK: - nextWindow()

    func testNextWindowRunsFromNowToTheSameClockTimeDaysLater() {
        let cal = calendar()
        let now = date(2026, 3, 15, 14, 30, 45, in: cal)
        let (start, end) = DateRanges.nextWindow(now: now, days: 7, calendar: cal)
        XCTAssertEqual(start, now, "next-window start should be exactly `now`, not midnight")
        XCTAssertEqual(end, date(2026, 3, 22, 14, 30, 45, in: cal))
    }
}

final class ConfigManagerTests: ConfigSandboxTestCase {
    // ── Alias CRUD ───────────────────────────────────────────────────────────

    func testSetAndRetrieveAliases() throws {
        try ConfigManager.setAlias(name: "work", id: "CAL-1")
        try ConfigManager.setAlias(name: "personal", id: "CAL-2")
        try ConfigManager.setAlias(name: "groceries", id: "CAL-3")
        XCTAssertEqual(
            try ConfigManager.aliases(), ["work": "CAL-1", "personal": "CAL-2", "groceries": "CAL-3"])
    }

    func testOverwriteAlias() throws {
        try ConfigManager.setAlias(name: "work", id: "OLD-ID")
        try ConfigManager.setAlias(name: "work", id: "NEW-ID")
        XCTAssertEqual(try ConfigManager.aliases()["work"], "NEW-ID")
    }

    /// Removing from a missing config must not create anything (no directory, no lock file, no config file).
    func testRemoveNonExistentAliasReturnsFalse() throws {
        let removed = try ConfigManager.removeAlias(name: "ghost")
        XCTAssertFalse(removed)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ConfigManager.configDirectory.path),
            "removeAlias created \(ConfigManager.configDirectory.path)")
    }

    // ── Alias resolution ─────────────────────────────────────────────────────

    func testResolveAliasResolvesKnownNamesAndPassesTheRestThrough() throws {
        // No config yet: there is nothing to resolve.
        XCTAssertEqual(try ConfigManager.resolveAlias("anything"), "anything")

        try ConfigManager.setAlias(name: "work", id: "CA513B39-XXXX")
        XCTAssertEqual(try ConfigManager.resolveAlias("work"), "CA513B39-XXXX")
        XCTAssertEqual(try ConfigManager.resolveAlias("anything"), "anything")
    }

    // ── Calendar lists and config path ───────────────────────────────────────

    func testResolveCalendarIDsSplitsTrimsAndKeepsBlankEntries() throws {
        let cases: [(list: String, ids: [String])] = [
            ("a, b ,c", ["a", "b", "c"]),
            // An unset shell variable reaches `--calendar` as an empty string and resolves to no calendars. Commands
            // must reject that: `ek-cli free` would otherwise report the entire search window as open.
            ("", []),
            (",", []),
            // Only blanks and commas name no calendar either, so the same guard rejects them instead of an empty (or,
            // for `event list`, widened) selection.
            (" , ", []),
            // A trailing or doubled comma ("work," from "work,$UNSET") keeps the blank entry, so the lookup fails
            // instead of dropping it.
            ("a,", ["a", ""]),
            ("a,,b", ["a", "", "b"]),
        ]
        for (list, ids) in cases {
            XCTAssertEqual(try ConfigManager.resolveCalendarIDs(list), ids, list.debugDescription)
        }
    }

    /// Aliases resolve inside a list, and the list keeps `resolveAlias`'s rule: empty and UUID-shaped entries are never
    /// looked up, so aliases named "" or like a calendar ID (hand edits, older versions, planted) can't redirect them.
    func testResolveCalendarIDsResolvesAliasesButNeverLiteralIDs() throws {
        try writeRawConfig(
            #"{"aliases":{"work":"W","":"X","4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F":"OTHER"},"version":1}"#)
        XCTAssertEqual(
            try ConfigManager.resolveCalendarIDs("work, ,4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F,nope"),
            ["W", "", "4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F", "nope"])
    }

    /// An unreadable config.json is an error for a name, as for `resolveAlias` (testReadAccessorsOnCorruptConfig).
    func testResolveCalendarIDsRefusesANameOnCorruptConfig() throws {
        try writeRawConfig("not json")
        // A list of only IDs and blanks needs no alias table.
        XCTAssertEqual(
            try ConfigManager.resolveCalendarIDs(
                "4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F, ,CA513B39-1659-4359-8FE9-0C2A3DCEF153"),
            ["4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F", "", "CA513B39-1659-4359-8FE9-0C2A3DCEF153"])
        XCTAssertThrowsError(try ConfigManager.resolveCalendarIDs("work,4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F"))
    }

    /// Home is abbreviated, so `alias` output pasted into a bug report doesn't carry the account name.
    func testConfigPathIsTildeAbbreviatedNewLocation() {
        XCTAssertEqual(ConfigManager.configPath(), "~/.config/ek-cli/config.json")
    }

    // ── Persistence safety (L7) ──────────────────────────────────────────────

    private func rawConfigBytes() throws -> Data {
        try Data(contentsOf: configFileURL)
    }

    /// The `aliases` object of the saved config.json, decoded independently of ConfigManager.
    private func savedAliasesOnDisk(at url: URL? = nil) throws -> [String: String] {
        let data = try Data(contentsOf: url ?? configFileURL)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any],
            "config.json is not a JSON object")
        return try XCTUnwrap(
            object["aliases"] as? [String: String],
            "config.json has no string-to-string `aliases` object")
    }

    /// A write must not silently replace a corrupt config: that would wipe the user's whole alias table. The error
    /// names the file, home-abbreviated so it never carries the account name, and the underlying decode reason.
    func testWritesRefuseToOverwriteCorruptConfig() throws {
        try writeRawConfig("not json")
        let before = try rawConfigBytes()
        let path = "~/.config/ek-cli/config.json"

        let writes: [(name: String, run: () throws -> Void)] = [
            ("setAlias", { try ConfigManager.setAlias(name: "work", id: "ID-1") }),
            ("removeAlias", { _ = try ConfigManager.removeAlias(name: "work") }),
        ]
        for write in writes {
            XCTAssertThrowsError(try write.run(), "\(write.name) accepted a corrupt config") { error in
                XCTAssertTrue(
                    error is ConfigError,
                    "\(write.name): expected ConfigError, got \(type(of: error))")
                let message = error.localizedDescription
                XCTAssertTrue(
                    message.contains(path),
                    "\(write.name): error message should name the config file: \(message)")
                XCTAssertFalse(
                    message.contains(tempRoot.path),
                    "\(write.name): error message shows the home directory: \(message)")
                XCTAssertGreaterThan(
                    message.count, path.count,
                    "\(write.name): error message should include the underlying reason")
            }
            XCTAssertEqual(try rawConfigBytes(), before, "\(write.name) modified the corrupt config.json")
        }
    }

    func testReadAccessorsOnCorruptConfig() throws {
        try writeRawConfig("not json")

        XCTAssertThrowsError(try ConfigManager.aliases())
        // Not passed on unresolved: as a calendar's title the name could find another calendar than its alias names.
        XCTAssertThrowsError(try ConfigManager.resolveAlias("work"))
        // An ID needs no alias table.
        let id = "CA513B39-1659-4359-8FE9-0C2A3DCEF153"
        XCTAssertEqual(try ConfigManager.resolveAlias(id), id)
    }

    /// A config.json the process cannot read (mode 000) is an error too, not an empty table the next write overwrites.
    func testSetAliasRefusesToOverwriteUnreadableConfig() throws {
        try writeRawConfig(#"{"aliases":{"home":"ID-0"},"version":1}"#)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: configFileURL.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: configFileURL.path)
        }
        try XCTSkipIf(
            FileManager.default.isReadableFile(atPath: configFileURL.path),
            "mode 000 file is still readable (running as root?)")

        XCTAssertThrowsError(try ConfigManager.aliases())
        XCTAssertThrowsError(try ConfigManager.setAlias(name: "work", id: "ID-1")) { error in
            XCTAssertTrue(error is ConfigError, "expected ConfigError, got \(type(of: error))")
        }

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: configFileURL.path)
        XCTAssertEqual(
            try savedAliasesOnDisk(), ["home": "ID-0"],
            "unreadable config.json was overwritten")
    }

    func testMissingConfigYieldsEmptyAliases() throws {
        XCTAssertEqual(try ConfigManager.aliases(), [:])
    }

    func testVersionlessConfigLoadsAndIsPreservedAcrossSetAlias() throws {
        try writeRawConfig(#"{"aliases":{"work":"ID-1"}}"#)

        XCTAssertEqual(try ConfigManager.aliases(), ["work": "ID-1"])

        try ConfigManager.setAlias(name: "home", id: "ID-2")

        XCTAssertEqual(try ConfigManager.aliases(), ["work": "ID-1", "home": "ID-2"])
        XCTAssertEqual(try savedAliasesOnDisk(), ["work": "ID-1", "home": "ID-2"])
    }

    /// Users who keep config.json in a dotfiles repo symlink it into ~/.config/ek-cli. An atomic write must update the
    /// target, not replace the link with a regular file.
    func testSetAliasKeepsSymlinkedConfigAsSymlink() throws {
        try assertSetAliasKeepsSymlink(
            destination: tempRoot.appendingPathComponent("dotfiles-config.json").path)
    }

    /// Same with a relative link, which must be resolved against the link's directory, not the CWD.
    func testSetAliasKeepsRelativeSymlinkedConfigAsSymlink() throws {
        try assertSetAliasKeepsSymlink(destination: "../../dotfiles-config.json")
    }

    /// Links config.json to `<tempRoot>/dotfiles-config.json` via `destination` and checks that setAlias keeps the link
    /// (and its destination string) and updates the target.
    private func assertSetAliasKeepsSymlink(
        destination: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: ConfigManager.configDirectory, withIntermediateDirectories: true)
        let target = tempRoot.appendingPathComponent("dotfiles-config.json")
        try Data(#"{"aliases":{"home":"ID-0"},"version":1}"#.utf8).write(to: target)
        try fm.createSymbolicLink(atPath: configFileURL.path, withDestinationPath: destination)

        try ConfigManager.setAlias(name: "work", id: "ID-1")

        let attributes = try fm.attributesOfItem(atPath: configFileURL.path)
        XCTAssertEqual(
            attributes[.type] as? FileAttributeType, .typeSymbolicLink,
            "config.json was replaced by a regular file", file: file, line: line)
        XCTAssertEqual(
            try fm.destinationOfSymbolicLink(atPath: configFileURL.path), destination,
            file: file, line: line)
        XCTAssertEqual(
            try savedAliasesOnDisk(at: target), ["home": "ID-0", "work": "ID-1"],
            file: file, line: line)
    }

    /// An atomic write (temp file + rename), unlike an in-place truncate-and-write, puts a new inode at the path.
    func testSetAliasReplacesRegularConfigWithNewInode() throws {
        try writeRawConfig(#"{"aliases":{"home":"ID-0"},"version":1}"#)
        let fm = FileManager.default
        let inodeBefore = try XCTUnwrap(
            try fm.attributesOfItem(atPath: configFileURL.path)[.systemFileNumber] as? NSNumber)

        try ConfigManager.setAlias(name: "work", id: "ID-1")

        let attributes = try fm.attributesOfItem(atPath: configFileURL.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        let inodeAfter = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
        XCTAssertNotEqual(
            inodeBefore, inodeAfter,
            "config.json was rewritten in place, not replaced atomically")
        XCTAssertEqual(try savedAliasesOnDisk(), ["home": "ID-0", "work": "ID-1"])
    }

    /// The lock must exclude other processes, not just other threads. The test holds `config.lock` via its own
    /// descriptor (flock semantics, as a second `ek-cli` process would), writes config.json, then releases. Only a
    /// `setAlias` that waits for the lock and reads the config under it ends with both entries. No timing assertion,
    /// so a slow machine can't fail it; if this thread stalled for more than the 0.3 s before `setAlias` reaches
    /// the lock, an unlocked implementation would pass too.
    func testSetAliasWaitsForConfigLockHeldElsewhere() throws {
        try FileManager.default.createDirectory(
            at: ConfigManager.configDirectory,
            withIntermediateDirectories: true)
        let lockPath = ConfigManager.configDirectory.appendingPathComponent("config.lock").path
        // A let, so the background block never reads configDirectory (which follows `ConfigManager.home`, and tearDown
        // points that back at the real home).
        let configURL = configFileURL
        // O_NONBLOCK: fail at once rather than hang if the lock is somehow taken.
        let fd = open(lockPath, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            return XCTFail("could not open and lock \(lockPath): errno \(errno)")
        }

        let released = DispatchGroup()
        released.enter()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            try? Data(#"{"aliases":{"other":"ID-2"},"version":1}"#.utf8).write(to: configURL)
            close(fd)
            released.leave()
        }
        // On every path, the write has landed and the descriptor is closed before the test returns.
        defer { released.wait() }

        try ConfigManager.setAlias(name: "work", id: "ID-1")

        XCTAssertEqual(
            try ConfigManager.aliases(), ["other": "ID-2", "work": "ID-1"],
            "setAlias did not wait for config.lock, or read config.json before taking it")
    }
}

final class HexColorTests: XCTestCase {

    func testFromHexReadsRRGGBBWithOrWithoutHashInEitherCase() {
        let cases: [(input: String, hex: String)] = [
            ("#FF0000", "#FF0000"),
            ("0088FF", "#0088FF"),
            ("#000000", "#000000"),
            ("#FFFFFF", "#FFFFFF"),
            ("#ff5500", "#FF5500"),
            ("#1BADF8", "#1BADF8"),
        ]
        for (input, hex) in cases {
            XCTAssertEqual(CGColor.fromHex(input)?.hexString, hex, input)
        }
    }

    /// `--color` checks for six hex digits, and `Character.isHexDigit` takes the fullwidth ones too, so a string that
    /// is no colour gets this far.
    func testFromHexInvalidReturnsNil() {
        XCTAssertNil(CGColor.fromHex("ＦＦ００００"))
    }
}

/// Option handling of `event add` / `event update`. What `--alarms` and `--recurrence-interval` accept is covered by
/// `AlarmUnitParsingTests` and `RecurrenceParsingTests`.
final class EventOptionLogicTests: XCTestCase {

    // ── --url ────────────────────────────────────────────────────────────────

    /// An empty string is a value: it takes the link away. It used to leave the link and report success.
    func testAnEmptyURLTakesTheLinkAway() throws {
        let current = try XCTUnwrap(URL(string: "https://example.com/old"))
        XCTAssertNil(EventKitManager.link(from: "", keeping: current))
        XCTAssertEqual(
            EventKitManager.link(from: "https://example.com/new", keeping: current)?.absoluteString,
            "https://example.com/new")
        // Text that is no URL changes nothing, as before.
        XCTAssertEqual(EventKitManager.link(from: "http://[", keeping: current), current)
    }

    // ── Alarm rendering (inverse of --alarms) ────────────────────────────────

    /// Only absolute alarms need a date; a fixed string keeps it independent of timezone and formatter settings.
    private func alarmDicts(_ alarms: [EKAlarm]) -> [[String: Any]] {
        EventKitManager.alarmDicts(alarms) { _ in "FORMATTED_DATE" }
    }

    /// The round trip is covered by `AlarmUnitParsingTests.testRenderedAlarmsParseBackToTheSameOffset`.
    func testRelativeAlarmRendersAsMinutesBeforeStart() {
        let cases: [(offset: TimeInterval, minutes: Int)] = [
            // `--alarms "10"` stores -600s; output must read back as 10.
            (-600, 10),
            // `--alarms "+15"` stores +900s; output must read back as -15.
            (900, -15),
            (0, 0),
            // EventKit permits second-level offsets the flag cannot express; they round, not truncate toward zero.
            (-110, 2),
        ]
        for (offset, minutes) in cases {
            let dicts = alarmDicts([EKAlarm(relativeOffset: offset)])
            XCTAssertEqual(dicts.count, 1, "offset \(offset)")
            XCTAssertEqual(dicts[0]["type"] as? String, "relative", "offset \(offset)")
            XCTAssertEqual(dicts[0]["minutesBeforeStart"] as? Int, minutes, "offset \(offset)")
        }
    }

    func testAbsoluteAlarmRendersDateNotOffset() {
        let alarm = EKAlarm(absoluteDate: Date(timeIntervalSince1970: 0))
        let dicts = alarmDicts([alarm])
        XCTAssertEqual(dicts[0]["type"] as? String, "absolute")
        XCTAssertEqual(dicts[0]["date"] as? String, "FORMATTED_DATE")
        XCTAssertNil(dicts[0]["minutesBeforeStart"])
    }

    func testNoAlarmsRenderAsEmptyArray() {
        XCTAssertTrue(EventKitManager.alarmDicts(nil) { _ in "" }.isEmpty)
        XCTAssertTrue(alarmDicts([]).isEmpty)
    }
}

final class AcceptedDateFormatsTests: XCTestCase {

    /// Every "Invalid --<flag> date format." error ends with "Use" and this text, which every date flag's help shares.
    /// Scripts may match on it, so it is held against a literal here to make a change a visible diff.
    func testAcceptedFormatsWordingIsPinned() {
        XCTAssertEqual(
            DateParsing.acceptedFormats,
            "ISO 8601 with an offset (e.g., 2026-02-01T09:30:00Z, 2026-02-01T09:30:00+11:00, "
                + "or 2026-02-01T09:30:00+1100) or without one for local time "
                + "(2026-02-01T09:30, 2026-02-01T09:30:00, or 2026-02-01 09:30:00), "
                + "a date (2026-02-01), a shorthand "
                + "(now, today, tomorrow, fri, 'tomorrow 3pm', 14:30), or an offset "
                + "(+90m, +2h, +3d, +1w)")
    }
}

/// The `--availability` value on `event add` / `event update`. A misspelling is rejected, not ignored.
final class AvailabilitySettingTests: XCTestCase {

    func testParsesKnownValuesInAnyCaseAndRejectsTheRest() {
        let cases: [(argument: String, setting: AvailabilitySetting?)] = [
            ("busy", .busy),
            ("free", .free),
            ("tentative", .tentative),
            ("unavailable", .unavailable),
            // The old string-based flag lowercased input; keep that leniency.
            ("BUSY", .busy),
            ("bsy", nil),
            ("", nil),
            // Filterable but not settable: EventKit reports notSupported, you can't assign it.
            ("notSupported", nil),
        ]
        for (argument, setting) in cases {
            XCTAssertEqual(AvailabilitySetting(argument: argument), setting, argument.debugDescription)
        }
    }

    func testEventKitMapping() {
        XCTAssertEqual(AvailabilitySetting.busy.ekAvailability, .busy)
        XCTAssertEqual(AvailabilitySetting.free.ekAvailability, .free)
        XCTAssertEqual(AvailabilitySetting.tentative.ekAvailability, .tentative)
        XCTAssertEqual(AvailabilitySetting.unavailable.ekAvailability, .unavailable)
    }
}

/// The `--time-format` flag's rendering patterns (ekctl issue #3). `rfc3339` must stay byte-identical to the
/// historical output; `compact` must always produce a numeric offset jq's `%z` can parse.
final class TimeFormatTests: XCTestCase {

    /// 2026-01-01T00:00:00Z in `zone` through `timeFormat`, with `localDateFormatter`'s POSIX locale and pattern.
    private func render(_ timeFormat: TimeFormat, zone: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = timeFormat.dateFormatPattern
        formatter.timeZone = TimeZone(identifier: zone)
        return formatter.string(from: Date(timeIntervalSince1970: 1_767_225_600))
    }

    func testRFC3339RendersColonSeparatedOffset() {
        XCTAssertEqual(render(.rfc3339, zone: "Australia/Sydney"), "2026-01-01T11:00:00+11:00")
    }

    func testCompactRendersOffsetWithoutColon() {
        XCTAssertEqual(render(.compact, zone: "Australia/Sydney"), "2026-01-01T11:00:00+1100")
    }

    func testUTCRendering() {
        // rfc3339 keeps the historical `Z`; compact must render `+0000` because a literal `Z` breaks jq's `%z`.
        XCTAssertEqual(render(.rfc3339, zone: "UTC"), "2026-01-01T00:00:00Z")
        XCTAssertEqual(render(.compact, zone: "UTC"), "2026-01-01T00:00:00+0000")
    }

    func testDefaultIsRFC3339() throws {
        // Changing the flag default changes every consumer's output, so pin it. Through parse(): reading an @Option
        // property on a hand-constructed ParsableArguments traps. `JSONCompactTests` pins the `--format` default.
        XCTAssertEqual(try OutputFormatOptions.parse([]).timeFormat, .rfc3339)
    }

    /// The defining property (ekctl issue #3): anything ek-cli can emit must parse back in, in both the colon
    /// (`+11:00`) and compact (`+1100`) offset forms.
    func testEveryTimeFormatRoundTripsThroughDateParsing() {
        for timeFormat in TimeFormat.allCases {
            for zone in ["UTC", "Australia/Sydney", "America/New_York"] {
                let emitted = render(timeFormat, zone: zone)
                XCTAssertNotNil(
                    DateParsing.parse(emitted),
                    "\(timeFormat.rawValue) output \(emitted) must be valid ek-cli input")
            }
        }
    }
}

/// `DateParsing.parse`, the shared parser behind every date flag, as the commands call it: on the Mac's own calendar
/// and zone. The grammar is covered by `StrictOffsetDateTimeTests` (ISO with an offset), `LocalISODateTimeTests`
/// (ISO without one) and `RelativeDatesTests` (shorthand).
final class DateParsingTests: XCTestCase {

    /// West of UTC `--time-format compact` emits `-0400`: the same instant as the colon form.
    func testCompactAndColonOffsetsParseToSameInstant() {
        let expected = Date(timeIntervalSince1970: 1_773_086_400)  // 2026-03-09T20:00:00Z
        XCTAssertEqual(DateParsing.parse("2026-03-09T16:00:00-0400"), expected)
        XCTAssertEqual(DateParsing.parse("2026-03-09T16:00:00-04:00"), expected)
    }

    /// A fraction with `Z` or a colon offset is pinned by `StrictOffsetDateTimeTests` and `LocalISODateTimeTests`.
    func testParsesFractionalSecondsWithACompactOffset() {
        XCTAssertNotNil(DateParsing.parse("2026-03-09T16:00:00.123+1100"))
    }

    func testRejectsInputThatIsNeitherISONorShorthand() {
        XCTAssertNil(DateParsing.parse("March 5 2026"))
        XCTAssertNil(DateParsing.parse("05/03/2026"))
        XCTAssertNil(DateParsing.parse(""))
        XCTAssertNil(DateParsing.parse("   "))
    }

    /// A range endpoint like `--from 2026-03-05` should mean local midnight, so a date without a time is not rejected.
    func testPlainDateResolvesToLocalMidnight() throws {
        let parsed = try XCTUnwrap(DateParsing.parse("2026-03-05"))
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: parsed)
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 3)
        XCTAssertEqual(components.day, 5)
        XCTAssertEqual(components.hour, 0)
        XCTAssertEqual(components.minute, 0)
        XCTAssertEqual(components.second, 0)
    }
}

/// `WorkingHours` backs `ek-cli free --working-hours`. The parser is strict: a value it can't read must return nil so
/// the CLI can reject it, rather than search a window the user didn't ask for.
final class WorkingHoursTests: XCTestCase {

    func testParsesRanges() {
        let nineToFive = WorkingHours(startMinutes: 540, endMinutes: 1020)
        let cases: [(input: String, hours: WorkingHours)] = [
            ("09:00-17:00", nineToFive),
            ("9-17", nineToFive),
            ("8:30-16:45", WorkingHours(startMinutes: 510, endMinutes: 1005)),
            ("  09:00 - 17:00 ", nineToFive),
        ]
        for (input, hours) in cases {
            XCTAssertEqual(WorkingHours.parse(input), hours, input.debugDescription)
        }
    }

    func testParsesAllDayKeywords() {
        for keyword in ["all", "ALL", "any", "24h", "24", "always"] {
            XCTAssertEqual(WorkingHours.parse(keyword), .allDay, "keyword: \(keyword)")
            XCTAssertTrue(WorkingHours.parse(keyword)!.isFullDay)
        }
    }

    func testOvernightRangeSpansMidnight() {
        let hours = WorkingHours.parse("22:00-02:00")!
        XCTAssertEqual(hours, WorkingHours(startMinutes: 1320, endMinutes: 120))
        XCTAssertTrue(hours.spansMidnight)
        XCTAssertFalse(hours.isFullDay)
    }

    func testEndOfDayIsNotTreatedAsOvernight() {
        let hours = WorkingHours.parse("18:00-24:00")!
        XCTAssertEqual(hours.endMinutes, 1440)
        XCTAssertFalse(hours.spansMidnight)
        XCTAssertFalse(hours.isFullDay)  // starts at 18:00, not midnight
    }

    func testMidnightToMidnightIsFullDay() {
        XCTAssertTrue(WorkingHours.parse("00:00-24:00")!.isFullDay)
    }

    func testRejectsMalformedValues() {
        for bad in [
            "", "9", "9-", "-17", "25:00-17:00", "09:60-17:00", "09:00-09:00",
            "abc-def", "9:00:00-17:00", "09:00-17:00-19:00",
        ] {
            XCTAssertNil(WorkingHours.parse(bad), "should reject: \(bad)")
        }
    }
}

/// Numbers match `Calendar.component(.weekday:)` — 1 = Sunday … 7 = Saturday —
/// so the parsed set can be compared against a date without a lookup table.
final class WeekdaysTests: XCTestCase {

    func testParsesDaysRangesAndKeywords() {
        let cases: [(input: String, days: Set<Int>)] = [
            ("mon,wed,fri", [2, 4, 6]),
            ("monday,thursday", [2, 5]),
            // Case and whitespace don't matter.
            (" MON , Tue ", [2, 3]),
            ("weekdays", Weekdays.monToFri),
            ("weekends", Weekdays.weekend),
            ("all", Weekdays.all),
            ("mon-fri", Weekdays.monToFri),
            // A range wraps around the end of the week: Fri, Sat, Sun, Mon.
            ("fri-mon", [6, 7, 1, 2]),
            ("wed-wed", [4]),
            ("weekends,mon-tue", [1, 7, 2, 3]),
        ]
        for (input, days) in cases {
            XCTAssertEqual(Weekdays.parse(input), days, input)
        }
    }

    func testRejectsUnknownDay() {
        // A typo must not silently widen the search.
        XCTAssertNil(Weekdays.parse("funday"))
        XCTAssertNil(Weekdays.parse("mon,funday"))
        XCTAssertNil(Weekdays.parse("mon-funday"))
        XCTAssertNil(Weekdays.parse(""))
    }

    func testNameForWeekdayNumber() {
        XCTAssertEqual(Weekdays.name(for: 1), "sunday")
        XCTAssertEqual(Weekdays.name(for: 6), "friday")
    }

    /// The numbering has to agree with Foundation's, or the weekday filter silently selects the wrong days.
    func testNumbersMatchCalendarWeekdayComponent() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var components = DateComponents()
        components.year = 2026
        components.month = 3
        components.day = 9  // a Monday
        let monday = cal.date(from: components)!
        XCTAssertEqual(cal.component(.weekday, from: monday), Weekdays.parse("mon")!.first)
    }
}

/// The interval algebra behind `ek-cli free`, pinned to America/New_York and explicit instants so the results don't
/// move with the machine's clock or zone. March 2026 is used because the 8th is the local spring-forward day.
final class FreeBusyTests: XCTestCase {

    private func calendar(in tzID: String = "America/New_York") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tzID)!
        return cal
    }

    private func date(
        _ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int,
        in cal: Calendar
    ) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = h
        components.minute = min
        return cal.date(from: components)!
    }

    /// A slot on 2026-03-11 (a Wednesday), from wallclock hour:minute pairs.
    private func slot(
        _ startHour: Int, _ startMinute: Int,
        _ endHour: Int, _ endMinute: Int,
        day: Int = 11, in cal: Calendar
    ) -> TimeSlot {
        TimeSlot(
            start: date(2026, 3, day, startHour, startMinute, in: cal),
            end: date(2026, 3, day, endHour, endMinute, in: cal))
    }

    /// "MM-dd HH:mm" rendering of a slot's edges, so assertions read like a diary.
    private func wallclock(_ slot: TimeSlot, in cal: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.timeZone = cal.timeZone
        return "\(formatter.string(from: slot.start))–\(formatter.string(from: slot.end))"
    }

    // MARK: - TimeSlot

    func testDurationMinutesRoundsDown() {
        let cal = calendar()
        let start = date(2026, 3, 11, 9, 0, in: cal)
        XCTAssertEqual(TimeSlot(start: start, end: start.addingTimeInterval(1799)).durationMinutes, 29)
        XCTAssertEqual(TimeSlot(start: start, end: start.addingTimeInterval(1800)).durationMinutes, 30)
    }

    // MARK: - merge

    func testMerge() {
        let cal = calendar()
        let cases: [(slots: [TimeSlot], merged: [String])] = [
            // Overlapping and touching intervals coalesce.
            ([slot(9, 0, 10, 30, in: cal), slot(10, 0, 11, 0, in: cal)], ["03-11 09:00–03-11 11:00"]),
            ([slot(9, 0, 10, 0, in: cal), slot(10, 0, 11, 0, in: cal)], ["03-11 09:00–03-11 11:00"]),
            // Disjoint intervals stay apart.
            (
                [slot(9, 0, 10, 0, in: cal), slot(11, 0, 12, 0, in: cal)],
                ["03-11 09:00–03-11 10:00", "03-11 11:00–03-11 12:00"]
            ),
            // Unordered input is sorted.
            (
                [slot(14, 0, 15, 0, in: cal), slot(9, 0, 10, 0, in: cal)],
                ["03-11 09:00–03-11 10:00", "03-11 14:00–03-11 15:00"]
            ),
            // A short meeting fully inside a long one must not extend it — the
            // naive "take the latest end" bug would shrink the busy block.
            ([slot(9, 0, 17, 0, in: cal), slot(10, 0, 11, 0, in: cal)], ["03-11 09:00–03-11 17:00"]),
            // Zero-length intervals are dropped.
            ([slot(9, 0, 9, 0, in: cal)], []),
            ([], []),
        ]
        for (slots, merged) in cases {
            XCTAssertEqual(
                FreeBusy.merge(slots).map { wallclock($0, in: cal) }, merged,
                "merging \(slots.map { wallclock($0, in: cal) })")
        }
    }

    // MARK: - expand (buffer)

    func testExpandPadsBothSides() {
        let cal = calendar()
        let expanded = FreeBusy.expand([slot(10, 0, 11, 0, in: cal)], byMinutes: 15)
        XCTAssertEqual(wallclock(expanded[0], in: cal), "03-11 09:45–03-11 11:15")
    }

    func testExpandByZeroIsIdentity() {
        let cal = calendar()
        let original = [slot(10, 0, 11, 0, in: cal)]
        XCTAssertEqual(FreeBusy.expand(original, byMinutes: 0), original)
    }

    // MARK: - subtract

    func testSubtractFromAWorkingDay() {
        let cal = calendar()
        let window = slot(9, 0, 17, 0, in: cal)
        let cases: [(busy: [TimeSlot], free: [TimeSlot])] = [
            ([], [window]),
            // Gaps are carved around the meetings.
            (
                [slot(10, 0, 11, 0, in: cal), slot(13, 0, 14, 0, in: cal)],
                [slot(9, 0, 10, 0, in: cal), slot(11, 0, 13, 0, in: cal), slot(14, 0, 17, 0, in: cal)]
            ),
            // A fully booked window leaves nothing.
            ([slot(8, 0, 18, 0, in: cal)], []),
            // Meetings overhanging the window are clipped to it.
            ([slot(8, 0, 10, 0, in: cal), slot(16, 0, 18, 0, in: cal)], [slot(10, 0, 16, 0, in: cal)]),
            // Meetings outside the window are ignored.
            ([slot(6, 0, 7, 0, in: cal), slot(19, 0, 20, 0, in: cal)], [window]),
        ]
        for (busy, free) in cases {
            XCTAssertEqual(
                FreeBusy.subtract(busy, from: window), free,
                "busy: \(busy.map { wallclock($0, in: cal) })")
        }
    }

    // MARK: - windows

    func testWindowsProduceOneWindowPerMatchingDay() {
        let cal = calendar()
        // Mon 2026-03-09 through Sun 2026-03-15.
        let windows = FreeBusy.windows(
            from: date(2026, 3, 9, 0, 0, in: cal),
            to: date(2026, 3, 16, 0, 0, in: cal),
            workingHours: .standard,
            weekdays: Weekdays.monToFri,
            calendar: cal)
        XCTAssertEqual(windows.count, 5)
        XCTAssertEqual(wallclock(windows[0], in: cal), "03-09 09:00–03-09 17:00")
        XCTAssertEqual(wallclock(windows[4], in: cal), "03-13 09:00–03-13 17:00")
    }

    func testWindowsClipToTheSearchRange() {
        let cal = calendar()
        // Starting mid-morning: the first window opens at "now", not 09:00.
        let windows = FreeBusy.windows(
            from: date(2026, 3, 11, 11, 30, in: cal),
            to: date(2026, 3, 11, 15, 0, in: cal),
            workingHours: .standard,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(windows.map { wallclock($0, in: cal) }, ["03-11 11:30–03-11 15:00"])
    }

    func testWindowsSkipDaysAlreadyPastTheirWorkingHours() {
        let cal = calendar()
        let windows = FreeBusy.windows(
            from: date(2026, 3, 11, 19, 0, in: cal),
            to: date(2026, 3, 12, 12, 0, in: cal),
            workingHours: .standard,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(windows.map { wallclock($0, in: cal) }, ["03-12 09:00–03-12 12:00"])
    }

    func testWindowsForFullDayHoursCoverWholeDays() {
        let cal = calendar()
        let windows = FreeBusy.windows(
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 13, 0, 0, in: cal),
            workingHours: .allDay,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(
            windows.map { wallclock($0, in: cal) },
            ["03-11 00:00–03-12 00:00", "03-12 00:00–03-13 00:00"])
    }

    /// An overnight window that opened *before* the search range still counts for the part that falls inside it.
    func testWindowsHandleOvernightHours() {
        let cal = calendar()
        let windows = FreeBusy.windows(
            from: date(2026, 3, 2, 0, 0, in: cal),
            to: date(2026, 3, 4, 0, 0, in: cal),
            workingHours: WorkingHours.parse("22:00-02:00")!,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(
            windows.map { wallclock($0, in: cal) },
            [
                "03-02 00:00–03-02 02:00",  // tail of Sunday night's window
                "03-02 22:00–03-03 02:00",
                "03-03 22:00–03-04 00:00",  // clipped by the range end
            ])
    }

    /// 2026-03-08 is the local spring-forward day (02:00 → 03:00). Building the window by adding 540 minutes to
    /// midnight would land at 10:00; wall-clock resolution keeps it at 09:00.
    func testWindowsHonourWallClockAcrossSpringForward() {
        let cal = calendar()
        let windows = FreeBusy.windows(
            from: date(2026, 3, 8, 0, 0, in: cal),
            to: date(2026, 3, 9, 0, 0, in: cal),
            workingHours: .standard,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(cal.component(.hour, from: windows[0].start), 9)
        XCTAssertEqual(cal.component(.hour, from: windows[0].end), 17)
    }

    /// The short day is 23 hours long, and a full-day window must reflect that rather than assume 86 400 seconds.
    func testFullDayWindowIsShortOnSpringForward() {
        let cal = calendar()
        let windows = FreeBusy.windows(
            from: date(2026, 3, 8, 0, 0, in: cal),
            to: date(2026, 3, 9, 0, 0, in: cal),
            workingHours: .allDay,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(windows[0].end.timeIntervalSince(windows[0].start), 23 * 3600, accuracy: 1)
    }

    // MARK: - roundStartUp

    func testRoundStartUpMovesToNextQuarterHour() {
        let cal = calendar()
        let rounded = FreeBusy.roundStartUp(
            slot(10, 7, 12, 0, in: cal),
            toMultipleOfMinutes: 15, calendar: cal)
        XCTAssertEqual(wallclock(rounded!, in: cal), "03-11 10:15–03-11 12:00")
    }

    func testRoundStartUpLeavesAlignedStartsAlone() {
        let cal = calendar()
        let aligned = slot(10, 30, 12, 0, in: cal)
        XCTAssertEqual(FreeBusy.roundStartUp(aligned, toMultipleOfMinutes: 30, calendar: cal), aligned)
    }

    func testRoundStartUpByZeroIsIdentity() {
        let cal = calendar()
        let original = slot(10, 7, 12, 0, in: cal)
        XCTAssertEqual(FreeBusy.roundStartUp(original, toMultipleOfMinutes: 0, calendar: cal), original)
    }

    func testRoundStartUpDropsSlotItWouldConsume() {
        let cal = calendar()
        XCTAssertNil(
            FreeBusy.roundStartUp(
                slot(10, 50, 10, 55, in: cal),
                toMultipleOfMinutes: 60, calendar: cal))
    }

    // MARK: - slots (end to end)

    func testSlotsFindsGapsAroundADayOfMeetings() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(10, 0, 11, 0, in: cal), slot(13, 0, 14, 0, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 30,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 09:00–03-11 10:00",
                "03-11 11:00–03-11 13:00",
                "03-11 14:00–03-11 17:00",
            ])
        XCTAssertEqual(found.map(\.durationMinutes), [60, 120, 180])
    }

    func testSlotsDropsGapsShorterThanTheRequestedDuration() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(10, 0, 11, 0, in: cal), slot(13, 0, 14, 0, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 90,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 11:00–03-11 13:00",
                "03-11 14:00–03-11 17:00",
            ])
    }

    func testSlotsAppliesBufferAroundMeetings() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(10, 0, 11, 0, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 15,
            bufferMinutes: 15,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 09:00–03-11 09:45",
                "03-11 11:15–03-11 17:00",
            ])
    }

    /// A meeting that starts where the search ends is outside it, and yet the minutes before it are its buffer.
    func testSlotsKeepTheBufferBeforeAMeetingThatStartsWhereTheSearchEnds() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(15, 0, 16, 0, in: cal)],
            from: date(2026, 3, 11, 9, 0, in: cal),
            to: date(2026, 3, 11, 15, 0, in: cal),
            weekdays: Weekdays.all,
            bufferMinutes: 15,
            calendar: cal)
        XCTAssertEqual(found.map { wallclock($0, in: cal) }, ["03-11 09:00–03-11 14:45"])
    }

    func testSlotsRoundsStartsWhenAsked() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(10, 0, 10, 20, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 30,
            roundToMinutes: 30,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 09:00–03-11 10:00",
                "03-11 10:30–03-11 17:00",
            ])
    }

    /// The limit counts *returned* slots, and it has to bite inside a day. An empty busy list yields one slot per day,
    /// which can't tell a per-slot limit from a per-day or per-window one, so the gaps here are all within one day. The
    /// sub-minimum first gap must not count towards the limit.
    func testSlotsStopsAtTheLimitWithinASingleDay() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(9, 20, 10, 0, in: cal), slot(11, 0, 11, 20, in: cal), slot(13, 0, 13, 30, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 30,
            limit: 2,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 10:00–03-11 11:00",
                "03-11 11:20–03-11 13:00",
            ])
    }

    func testSlotsIgnoresMeetingsOutsideWorkingHours() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(6, 0, 8, 0, in: cal), slot(19, 0, 21, 0, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(found.map { wallclock($0, in: cal) }, ["03-11 09:00–03-11 17:00"])
    }

    /// Overlapping meetings across two calendars must not produce a phantom gap between them.
    func testSlotsHandlesOverlappingMeetingsFromSeveralCalendars() {
        let cal = calendar()
        let found = FreeBusy.slots(
            busy: [slot(10, 0, 12, 0, in: cal), slot(11, 0, 13, 0, in: cal), slot(10, 30, 11, 30, in: cal)],
            from: date(2026, 3, 11, 0, 0, in: cal),
            to: date(2026, 3, 12, 0, 0, in: cal),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 30,
            calendar: cal)
        XCTAssertEqual(
            found.map { wallclock($0, in: cal) },
            [
                "03-11 09:00–03-11 10:00",
                "03-11 13:00–03-11 17:00",
            ])
    }

    // MARK: - daysBlocked (by busy all-day events)

    /// An all-day event as EventKit gives it: from midnight to a second before the midnight after its last day.
    private func allDay(_ firstDay: Int, through lastDay: Int? = nil, in cal: Calendar) -> TimeSlot {
        TimeSlot(
            start: date(2026, 3, firstDay, 0, 0, in: cal),
            end: date(2026, 3, (lastDay ?? firstDay) + 1, 0, 0, in: cal).addingTimeInterval(-1))
    }

    /// Days blocked in the working week of Monday 2026-03-09, searched with `free`'s defaults unless told otherwise.
    private func daysBlocked(
        by allDayBusy: [TimeSlot], from: Date? = nil, to: Date? = nil, hours: WorkingHours = .standard,
        weekdays: Set<Int> = Weekdays.monToFri, duration: Int = 30, buffer: Int = 0, in cal: Calendar
    ) -> Int {
        FreeBusy.daysBlocked(
            byAllDay: allDayBusy, from: from ?? date(2026, 3, 9, 0, 0, in: cal),
            to: to ?? date(2026, 3, 14, 0, 0, in: cal), workingHours: hours, weekdays: weekdays,
            minimumDurationMinutes: duration, bufferMinutes: buffer, calendar: cal)
    }

    func testDaysBlockedCountsEachSearchedDayAnAllDayEventCovers() {
        let cal = calendar()
        XCTAssertEqual(daysBlocked(by: [], in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], in: cal), 1)
        XCTAssertEqual(daysBlocked(by: [allDay(10, through: 12, in: cal)], in: cal), 3)
        // Two markers on one day block it once.
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal), allDay(11, in: cal), allDay(13, in: cal)], in: cal), 2)
        // One that began before the search and ends after it blocks every day of it.
        XCTAssertEqual(daysBlocked(by: [allDay(2, through: 20, in: cal)], in: cal), 5)
    }

    func testDaysBlockedLeavesOutDaysTheSearchSkips() {
        let cal = calendar()
        // 2026-03-14 is a Saturday.
        let weekend = date(2026, 3, 16, 0, 0, in: cal)
        XCTAssertEqual(daysBlocked(by: [allDay(14, in: cal)], to: weekend, in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(14, in: cal)], to: weekend, weekdays: Weekdays.all, in: cal), 1)
    }

    /// The last second of an all-day event's day is outside its interval, but no slot fits in it, so the day is taken.
    func testDaysBlockedCountsAWholeDayWindow() {
        let cal = calendar()
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: .allDay, in: cal), 1)
        // The spring-forward day is 23 hours long and still one day.
        XCTAssertEqual(
            daysBlocked(
                by: [allDay(8, in: cal)], from: date(2026, 3, 7, 0, 0, in: cal), hours: .allDay, weekdays: Weekdays.all,
                in: cal),
            1)
    }

    /// A night belongs to the day it opens, and is taken only when the day it runs into is taken too.
    func testDaysBlockedCountsANightOnlyWhenBothItsDaysAreTaken() throws {
        let cal = calendar()
        let night = try XCTUnwrap(WorkingHours.parse("22:00-02:00"))
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: night, in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal), allDay(12, in: cal)], hours: night, in: cal), 1)
        // Cut at midnight, that night needs only the first day.
        let midnight = date(2026, 3, 12, 0, 0, in: cal)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], to: midnight, hours: night, in: cal), 1)
    }

    /// A one-day search of nights has two windows on that day: the end of the night before and the start of its own.
    func testDaysBlockedCountsDaysAndNotWindows() throws {
        let cal = calendar()
        let night = try XCTUnwrap(WorkingHours.parse("22:00-02:00"))
        let tuesday = date(2026, 3, 10, 0, 0, in: cal)
        let wednesday = date(2026, 3, 11, 0, 0, in: cal)
        XCTAssertEqual(FreeBusy.windows(from: tuesday, to: wednesday, workingHours: night, calendar: cal).count, 2)
        XCTAssertEqual(daysBlocked(by: [allDay(10, in: cal)], from: tuesday, to: wednesday, hours: night, in: cal), 1)
    }

    /// At 16:45 no half-hour slot is left in the day with or without the event, and searching without all-day events
    /// would find nothing more.
    func testDaysBlockedLeavesOutADayThatHadNoSlotToLose() {
        let cal = calendar()
        let late = date(2026, 3, 11, 16, 45, in: cal)
        let close = date(2026, 3, 11, 17, 0, in: cal)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], from: late, to: close, in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], from: late, to: close, duration: 15, in: cal), 1)
    }

    /// What the event leaves of a window can be too short for the search, or go to the buffer after the event. The
    /// event took the day then too.
    func testDaysBlockedCountsADayWhoseRestIsTooShortToOffer() throws {
        let cal = calendar()
        let halfPastMidnight = try XCTUnwrap(WorkingHours.parse("22:00-00:30"))
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: halfPastMidnight, in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: halfPastMidnight, duration: 60, in: cal), 1)

        let oneAtNight = try XCTUnwrap(WorkingHours.parse("22:00-01:00"))
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: oneAtNight, in: cal), 0)
        XCTAssertEqual(daysBlocked(by: [allDay(11, in: cal)], hours: oneAtNight, buffer: 60, in: cal), 1)
    }

    // MARK: - Zones whose DST transition lands on midnight

    /// Chile moves the clock at midnight (2026-09-06 00:00 → 01:00), so that day has no midnight. Stepping the day
    /// cursor by plain day addition parks it at 01:00 for every later day, producing 25-hour full-day windows that
    /// overlap their neighbours. Each window must be one local day, back to back.
    func testFullDayWindowsDoNotDriftAcrossAMidnightDSTTransition() {
        let cal = calendar(in: "America/Santiago")
        let windows = FreeBusy.windows(
            from: date(2026, 9, 4, 0, 0, in: cal),
            to: date(2026, 9, 10, 0, 0, in: cal),
            workingHours: .allDay,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(windows.count, 6)

        for (index, window) in windows.enumerated() {
            // Each window starts at its local day's first instant: 01:00 on the transition day, which has no 00:00.
            XCTAssertEqual(
                window.start, cal.startOfDay(for: window.start),
                "window \(index) does not start at local midnight")
            if index + 1 < windows.count {
                XCTAssertEqual(
                    window.end, windows[index + 1].start,
                    "window \(index) does not abut the next one")
            }
        }

        // The transition day itself is 23 hours long.
        XCTAssertEqual(windows[2].end.timeIntervalSince(windows[2].start), 23 * 3600, accuracy: 1)
    }

    /// The working-hours edges must survive the same transition: 09:00 stays 09:00 on the day with no midnight.
    func testWorkingHoursSurviveAMidnightDSTTransition() {
        let cal = calendar(in: "America/Santiago")
        let windows = FreeBusy.windows(
            from: date(2026, 9, 6, 3, 0, in: cal),
            to: date(2026, 9, 8, 0, 0, in: cal),
            workingHours: .standard,
            weekdays: Weekdays.all,
            calendar: cal)
        XCTAssertEqual(
            windows.map { wallclock($0, in: cal) },
            [
                "09-06 09:00–09-06 17:00",
                "09-07 09:00–09-07 17:00",
            ])
    }

    // MARK: - Rounding across DST

    /// Rounding on elapsed seconds since midnight, not the wall clock, puts the start an hour off on a spring-forward
    /// day: 09:07 with --round 45 would come back as 09:15, which isn't a multiple of 45 minutes past midnight.
    func testRoundStartUpUsesWallClockOnSpringForwardDay() {
        let cal = calendar(in: "America/New_York")
        let gap = TimeSlot(
            start: date(2026, 3, 8, 9, 7, in: cal),
            end: date(2026, 3, 8, 17, 0, in: cal))
        let rounded = FreeBusy.roundStartUp(gap, toMultipleOfMinutes: 45, calendar: cal)
        XCTAssertEqual(wallclock(rounded!, in: cal), "03-08 09:45–03-08 17:00")
    }

    /// Lord Howe Island shifts by half an hour on 2026-10-04, so after the transition the elapsed time since midnight
    /// trails the wall clock by 30 minutes. Rounding on elapsed seconds would return 10:30 for --round 60. A --round of
    /// 15 or 30 divides the shift and so hides the bug.
    func testRoundStartUpHoldsTheGridInAHalfHourDSTZone() {
        let cal = calendar(in: "Australia/Lord_Howe")
        let gap = TimeSlot(
            start: date(2026, 10, 4, 10, 7, in: cal),
            end: date(2026, 10, 4, 17, 0, in: cal))
        let rounded = FreeBusy.roundStartUp(gap, toMultipleOfMinutes: 60, calendar: cal)
        XCTAssertEqual(wallclock(rounded!, in: cal), "10-04 11:00–10-04 17:00")
    }

    /// A start on the grid but carrying seconds must move up to the next boundary, or a slot would start at 10:00:30.
    func testRoundStartUpAdvancesPastStrayScondsOnAnAlignedStart() {
        let cal = calendar()
        let gap = TimeSlot(
            start: date(2026, 3, 11, 10, 0, in: cal).addingTimeInterval(30),
            end: date(2026, 3, 11, 12, 0, in: cal))
        let rounded = FreeBusy.roundStartUp(gap, toMultipleOfMinutes: 15, calendar: cal)
        XCTAssertEqual(wallclock(rounded!, in: cal), "03-11 10:15–03-11 12:00")
    }

    func testRoundStartUpDropsASlotThatRoundsPastMidnight() {
        let cal = calendar()
        let gap = TimeSlot(
            start: date(2026, 3, 11, 23, 50, in: cal),
            end: date(2026, 3, 11, 23, 55, in: cal))
        XCTAssertNil(FreeBusy.roundStartUp(gap, toMultipleOfMinutes: 30, calendar: cal))
    }
}

/// `EventKitManager.blocksTime` decides which events eat into the slots `ek-cli free` reports. It takes plain values so
/// it can be exercised here: an `EKEvent` built outside a store can't hold an availability, and its `status` and
/// attendees are read-only.
final class BlocksTimeTests: XCTestCase {

    private func blocks(
        _ availability: EKEventAvailability,
        allDay: Bool = false,
        status: EKEventStatus = .confirmed,
        declined: Bool = false,
        ignoreAllDay: Bool = false
    ) -> Bool {
        EventKitManager.blocksTime(
            availability: availability,
            isAllDay: allDay,
            status: status,
            currentUserDeclined: declined,
            ignoreAllDay: ignoreAllDay)
    }

    func testEventsThatBlockTime() {
        let blocking: [(what: String, result: Bool)] = [
            ("a busy event", blocks(.busy)),
            // Tentative and unavailable are still commitments: only an explicit "free" releases the time.
            ("tentative availability", blocks(.tentative)),
            ("unavailable availability", blocks(.unavailable)),
            // Calendars without availability report `notSupported`; their timed events are real, so they must block.
            ("notSupported availability", blocks(.notSupported)),
            ("a tentative status", blocks(.busy, status: .tentative)),
            ("no status", blocks(.busy, status: .none)),
            ("a busy all-day event", blocks(.busy, allDay: true)),
            ("a timed event when all-day events are ignored", blocks(.busy, ignoreAllDay: true)),
        ]
        for (what, result) in blocking {
            XCTAssertTrue(result, "\(what) should block")
        }
    }

    func testEventsThatDoNotBlockTime() {
        let released: [(what: String, result: Bool)] = [
            ("a free event", blocks(.free)),
            ("a cancelled event", blocks(.busy, status: .canceled)),
            ("a declined invitation", blocks(.busy, declined: true)),
            ("an all-day event when those are ignored", blocks(.busy, allDay: true, ignoreAllDay: true)),
            // A free all-day event — the usual shape of a birthday or holiday banner — must not swallow the whole day.
            ("a free all-day event", blocks(.free, allDay: true)),
            // A holiday or birthday calendar has no availability to set, so its banners can't be marked free and would
            // take every day.
            ("an all-day event without availability", blocks(.notSupported, allDay: true)),
        ]
        for (what, result) in released {
            XCTAssertFalse(result, "\(what) should not block")
        }
    }
}

/// `RelativeDates` lets every date flag take `tomorrow`, `fri 3pm` or `+2h` instead of a full ISO 8601 stamp. `now`
/// and `calendar` are injected, so every case below is pinned to Wednesday 2026-03-11 14:23 in America/New_York.
final class RelativeDatesTests: XCTestCase {

    private var cal: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private var now: Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 3
        components.day = 11
        components.hour = 14
        components.minute = 23
        return cal.date(from: components)!
    }

    private func parse(_ input: String) -> Date? {
        RelativeDates.parse(input, now: now, calendar: cal)
    }

    /// Full "yyyy-MM-dd HH:mm:ss" in the pinned zone. Without the year and seconds, a result two thousand years off, or
    /// one carrying stray seconds, would match the expected string.
    private func stamp(_ date: Date?) -> String? {
        guard let date = date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = cal.timeZone
        return formatter.string(from: date)
    }

    // MARK: - now and offsets

    func testNow() {
        XCTAssertEqual(parse("now"), now)
    }

    func testMinuteHourDayAndWeekOffsets() {
        XCTAssertEqual(stamp(parse("+90m")), "2026-03-11 15:53:00")
        XCTAssertEqual(stamp(parse("+2h")), "2026-03-11 16:23:00")
        XCTAssertEqual(stamp(parse("+3d")), "2026-03-14 14:23:00")
        XCTAssertEqual(stamp(parse("+1w")), "2026-03-18 14:23:00")
    }

    func testNegativeOffsets() {
        XCTAssertEqual(stamp(parse("-30m")), "2026-03-11 13:53:00")
        XCTAssertEqual(stamp(parse("-1d")), "2026-03-10 14:23:00")
    }

    func testLongFormOffsetUnits() {
        XCTAssertEqual(stamp(parse("+45minutes")), "2026-03-11 15:08:00")
        XCTAssertEqual(stamp(parse("+2hours")), "2026-03-11 16:23:00")
        XCTAssertEqual(stamp(parse("+2weeks")), "2026-03-25 14:23:00")
    }

    /// Day offsets move the wall clock; hour offsets move real time. On a fall-back day the two diverge, which keeps a
    /// repeated `--from -1d` walk from drifting an hour. 2026-11-01 in America/New_York is 25 hours long.
    func testDayAndHourOffsetsDivergeAcrossFallBack() {
        var components = DateComponents()
        components.year = 2026
        components.month = 11
        components.day = 1
        components.hour = 0
        components.minute = 30
        let duringLongDay = cal.date(from: components)!

        let plusDay = RelativeDates.parse("+1d", now: duringLongDay, calendar: cal)!
        XCTAssertEqual(cal.component(.hour, from: plusDay), 0)
        XCTAssertEqual(cal.component(.minute, from: plusDay), 30)
        XCTAssertEqual(cal.component(.day, from: plusDay), 2)
        XCTAssertEqual(plusDay.timeIntervalSince(duringLongDay), 25 * 3600, accuracy: 1)

        let plusHours = RelativeDates.parse("+24h", now: duringLongDay, calendar: cal)!
        XCTAssertEqual(plusHours.timeIntervalSince(duringLongDay), 24 * 3600, accuracy: 1)
        XCTAssertEqual(cal.component(.day, from: plusHours), 1)
        XCTAssertEqual(cal.component(.hour, from: plusHours), 23)
    }

    func testRejectsMalformedOffsets() {
        XCTAssertNil(parse("+3"))
        XCTAssertNil(parse("+d"))
        XCTAssertNil(parse("3d"))  // no sign — could be a time or a date
        XCTAssertNil(parse("+3x"))
        XCTAssertNil(parse("+3mo"))  // months are deliberately unsupported
    }

    // MARK: - Named days

    func testTodayTomorrowYesterday() {
        XCTAssertEqual(stamp(parse("today")), "2026-03-11 00:00:00")
        XCTAssertEqual(stamp(parse("tomorrow")), "2026-03-12 00:00:00")
        XCTAssertEqual(stamp(parse("yesterday")), "2026-03-10 00:00:00")
    }

    func testBareWeekdayIsTheNextOccurrence() {
        XCTAssertEqual(stamp(parse("fri")), "2026-03-13 00:00:00")
        XCTAssertEqual(stamp(parse("friday")), "2026-03-13 00:00:00")
        // Monday has already passed this week, so it's next week's.
        XCTAssertEqual(stamp(parse("mon")), "2026-03-16 00:00:00")
    }

    func testBareWeekdayIncludesToday() {
        XCTAssertEqual(stamp(parse("wed")), "2026-03-11 00:00:00")
    }

    func testNextWeekdayExcludesToday() {
        XCTAssertEqual(stamp(parse("next wed")), "2026-03-18 00:00:00")
        XCTAssertEqual(stamp(parse("next fri")), "2026-03-13 00:00:00")
    }

    func testLastWeekdayLooksBackwards() {
        XCTAssertEqual(stamp(parse("last fri")), "2026-03-06 00:00:00")
        XCTAssertEqual(stamp(parse("last wed")), "2026-03-04 00:00:00")
    }

    func testNextAndLastWeek() {
        XCTAssertEqual(stamp(parse("next week")), "2026-03-18 00:00:00")
        XCTAssertEqual(stamp(parse("last week")), "2026-03-04 00:00:00")
    }

    // MARK: - Plain dates

    /// `Int(_:)` accepts a leading sign, so the fields are checked to be plain digits first.
    func testRejectsImpossibleAndSignedDates() {
        for bad in [
            "2026-02-31", "2026-13-01", "2026-00-10", "0000-01-01",
            "26-02-01",  // two-digit year
            "2026-2-1",  // unpadded
            "+026-02-01", "2026-+2-01", "2026-02-+1",
        ] {
            XCTAssertNil(parse(bad), "should reject: \(bad)")
        }
    }

    // MARK: - Times

    func testTwentyFourHourTimes() {
        XCTAssertEqual(stamp(parse("14:30")), "2026-03-11 14:30:00")
        XCTAssertEqual(stamp(parse("09:00")), "2026-03-11 09:00:00")
        XCTAssertEqual(stamp(parse("00:00")), "2026-03-11 00:00:00")
    }

    func testTwelveHourTimes() {
        XCTAssertEqual(stamp(parse("3pm")), "2026-03-11 15:00:00")
        XCTAssertEqual(stamp(parse("9am")), "2026-03-11 09:00:00")
        XCTAssertEqual(stamp(parse("9:15am")), "2026-03-11 09:15:00")
        XCTAssertEqual(stamp(parse("12pm")), "2026-03-11 12:00:00")
        XCTAssertEqual(stamp(parse("12am")), "2026-03-11 00:00:00")
    }

    func testNoonAndMidnight() {
        XCTAssertEqual(stamp(parse("noon")), "2026-03-11 12:00:00")
        XCTAssertEqual(stamp(parse("midnight")), "2026-03-11 00:00:00")
    }

    /// A bare number could be a time or a day of the month, and guessing wrong books a meeting three weeks out.
    func testRejectsBareNumberAsTime() {
        XCTAssertNil(parse("9"))
        XCTAssertNil(parse("14"))
    }

    /// Both sides of each guard, not just values well past them: widening either bound by one would otherwise go
    /// unnoticed, and "14:60" would mean 15:00 while "24:00" would mean midnight *tomorrow*.
    func testRejectsOutOfRangeTimes() {
        XCTAssertNil(parse("24:00"))
        XCTAssertNil(parse("14:60"))
        XCTAssertNil(parse("13pm"))
        XCTAssertNil(parse("0am"))
        XCTAssertNil(parse("9:5"))  // minutes must be two digits
    }

    func testAcceptsTheTopOfTheRange() {
        XCTAssertEqual(stamp(parse("23:59")), "2026-03-11 23:59:00")
        XCTAssertEqual(stamp(parse("12:59am")), "2026-03-11 00:59:00")
    }

    // MARK: - Day plus time

    func testDayAndTimeCombinations() {
        XCTAssertEqual(stamp(parse("tomorrow 3pm")), "2026-03-12 15:00:00")
        XCTAssertEqual(stamp(parse("today 09:30")), "2026-03-11 09:30:00")
        XCTAssertEqual(stamp(parse("fri 17:00")), "2026-03-13 17:00:00")
        XCTAssertEqual(stamp(parse("2026-02-01 14:30")), "2026-02-01 14:30:00")
        XCTAssertEqual(stamp(parse("yesterday noon")), "2026-03-10 12:00:00")
    }

    func testQualifiedDayAndTime() {
        XCTAssertEqual(stamp(parse("next wed 08:00")), "2026-03-18 08:00:00")
        XCTAssertEqual(stamp(parse("last fri 5pm")), "2026-03-06 17:00:00")
    }

    func testAtIsOptionalFiller() {
        XCTAssertEqual(stamp(parse("tomorrow at 3pm")), "2026-03-12 15:00:00")
        XCTAssertEqual(stamp(parse("next fri at 09:00")), "2026-03-13 09:00:00")
    }

    func testIsCaseInsensitiveAndWhitespaceTolerant() {
        XCTAssertEqual(stamp(parse("TOMORROW 3PM")), "2026-03-12 15:00:00")
        XCTAssertEqual(stamp(parse("Next   Fri")), "2026-03-13 00:00:00")
    }

    /// A time grafted onto a day is built from date components, so it is wall-clock even on the day the clocks move.
    func testTimeOnADSTTransitionDayIsWallClock() {
        var components = DateComponents()
        components.year = 2026
        components.month = 3
        components.day = 7
        components.hour = 10
        let dayBeforeTransition = cal.date(from: components)!
        let parsed = RelativeDates.parse(
            "tomorrow 09:00",
            now: dayBeforeTransition, calendar: cal)
        XCTAssertEqual(stamp(parsed), "2026-03-08 09:00:00")
    }

    // MARK: - Strictness

    /// The meridiem is stripped once, not in a loop, where "3pmam" would lose "am", then "pm", and parse as 3pm.
    func testRejectsDoubledMeridiem() {
        XCTAssertNil(parse("3pmam"))
        XCTAssertNil(parse("3ampm"))
        XCTAssertNil(parse("tomorrow 3pmam"))
    }

    /// A lone am/pm may stand apart, but nothing else is glued together: a mistyped "1 4:30" must not become 14:30.
    func testRejectsWhitespaceInsideATime() {
        XCTAssertNil(parse("1 4:30"))
        XCTAssertNil(parse("9 : 05"))
        XCTAssertNil(parse("tomorrow 1 4:30"))
    }

    func testAllowsMeridiemAsItsOwnToken() {
        XCTAssertEqual(stamp(parse("3 pm")), "2026-03-11 15:00:00")
        XCTAssertEqual(stamp(parse("tomorrow 3 pm")), "2026-03-12 15:00:00")
    }

    /// `Int(_:)` accepts a leading sign and non-ASCII digits, so the components are checked to be ASCII digits first.
    func testRejectsSignedAndNonASCIITimeComponents() {
        XCTAssertNil(parse("+3:30"))
        XCTAssertNil(parse("-3:30"))
        XCTAssertNil(parse("3:+0"))
    }

    /// A garbled magnitude must error rather than resolve to a date in year 5828963 — or, when Foundation gives up,
    /// silently to "now".
    func testRejectsAbsurdOffsetMagnitudes() {
        XCTAssertNil(parse("+9223372036854775807d"))
        XCTAssertNil(parse("+99999999999999999999d"))  // beyond Int
        XCTAssertNil(parse("-10000000d"))
        XCTAssertNil(parse("+99999w"))
    }

    func testAcceptsGenerousButSaneOffsets() {
        XCTAssertNotNil(parse("+3650d"))  // ten years
        XCTAssertNotNil(parse("+520w"))  // ten years
        XCTAssertNotNil(parse("-3650d"))
    }

    // MARK: - Rejections

    func testRejectsUnknownWords() {
        XCTAssertNil(parse("someday"))
        XCTAssertNil(parse("next someday"))
        XCTAssertNil(parse("soon 3pm"))
        XCTAssertNil(parse("march 5 2026"))
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("tomorrow 3pm extra"))
    }
}

/// `RelativeDatesTests` injects a Gregorian calendar, but the shipped entry point, `DateParsing.parse(_:)`, passes
/// `Calendar.current`, which follows System Settings › Language & Region › Calendar. A `yyyy-MM-dd` string means a
/// *Gregorian* year, so it must resolve to the same instant under any region calendar.
final class NonGregorianCalendarTests: XCTestCase {

    private func calendar(_ identifier: Calendar.Identifier) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }

    private var now: Date { Date(timeIntervalSince1970: 1_773_246_180) }

    func testPlainDateIsTheSameInstantInARegionCalendar() {
        for input in ["2026-02-01", "2026-02-01 14:30"] {
            let reference = RelativeDates.parse(input, now: now, calendar: calendar(.gregorian))
            XCTAssertNotNil(reference, input)

            // An offset of years, eras, and months of another length.
            for identifier in [Calendar.Identifier.buddhist, .japanese, .hebrew] {
                XCTAssertEqual(
                    RelativeDates.parse(input, now: now, calendar: calendar(identifier)),
                    reference,
                    "\(input) drifted under the \(identifier) calendar")
            }
        }
    }

    /// The README calls a plain date and the ISO 8601 spelling of the same instant interchangeable.
    func testPlainDateAgreesWithTheISOSpelling() {
        var sydney = Calendar(identifier: .buddhist)
        sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        XCTAssertEqual(
            RelativeDates.parse("2026-02-01", now: now, calendar: sydney),
            DateParsing.parse("2026-02-01T00:00:00+11:00"))
    }
}
