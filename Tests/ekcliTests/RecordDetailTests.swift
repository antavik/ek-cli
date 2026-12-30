import EventKit
import XCTest

@testable import ekcli
@testable import ekcliCore

/// Records are brief by default: notes, locations, URLs and people appear only when `--include` names them.
/// In-memory EventKit objects need no permission, so these tests never touch the user's calendars.
final class RecordDetailTests: XCTestCase {
    private static let note = "SECRET-NOTE passcode 4242"
    private static let place = "SECRET-PLACE 1 Hidden Lane"
    private static let link = "https://secret.example/join?pwd=abc"
    private static let secrets = ["SECRET-NOTE", "SECRET-PLACE", "secret.example"]

    private static let briefEventKeys: Set<String> = [
        "id", "title", "calendar", "allDay", "startDate", "endDate", "weekday",
        "occurrenceDate", "isDetached", "hasRecurrenceRules", "availability", "myStatus",
    ]
    private static let briefReminderKeys: Set<String> = [
        "id", "title", "list", "completed", "priority", "dueDate",
    ]

    private let store = EKEventStore()

    private func event() -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.title = "Standup"
        event.notes = Self.note
        event.location = Self.place
        event.url = URL(string: Self.link)
        event.startDate = Date(timeIntervalSince1970: 1_800_000_000)
        event.endDate = Date(timeIntervalSince1970: 1_800_003_600)
        return event
    }

    private func reminder() -> EKReminder {
        let reminder = EKReminder(eventStore: store)
        reminder.title = "Call dentist"
        reminder.notes = Self.note
        reminder.url = URL(string: "https://secret.example/r")
        return reminder
    }

    private func eventRecord(_ include: Set<Detail> = []) -> [String: Any] {
        EventKitManager(include: include, fields: nil).eventToDict(event())
    }

    private func reminderRecord(_ include: Set<Detail> = []) -> [String: Any] {
        EventKitManager(include: include, fields: nil).reminderToDict(reminder())
    }

    private func assertNoSecrets(
        _ record: [String: Any], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let data = try JSONSerialization.data(withJSONObject: record)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        for secret in Self.secrets {
            XCTAssertFalse(json.contains(secret), "brief record leaks \(secret): \(json)", file: file, line: line)
        }
    }

    /// Fail-closed pin: a field added later without a detail guard breaks this.
    func testDefaultEventRecordHasOnlyBriefKeys() {
        XCTAssertEqual(Set(eventRecord().keys), Self.briefEventKeys)
    }

    func testDefaultEventRecordLeaksNoHiddenText() throws {
        try assertNoSecrets(eventRecord())
    }

    /// Driven by `Detail.allCases`, so a new detail without an entry here fails.
    func testEachDetailAddsExactlyItsOwnEventKeys() {
        let added: [Detail: Set<String>] = [
            .location: ["location", "travelTimeMinutes"],
            .notes: ["notes"],
            .url: ["url"],
            .attendees: ["attendees"],
            .organizer: ["organizer"],
            .alarms: ["hasAlarms", "alarms"],
            .recurrence: ["recurrenceRules"],
        ]
        for detail in Detail.allCases {
            guard let expected = added[detail] else {
                XCTFail("no expected keys for detail .\(detail.rawValue)")
                continue
            }
            let keys = Set(eventRecord([detail]).keys)
            XCTAssertTrue(keys.isSuperset(of: Self.briefEventKeys), ".\(detail.rawValue) dropped brief keys")
            XCTAssertEqual(keys.subtracting(Self.briefEventKeys), expected, ".\(detail.rawValue)")
        }
    }

    func testIncludedEventDetailsCarryTheRealValues() {
        XCTAssertEqual(eventRecord([.notes])["notes"] as? String, Self.note)
        XCTAssertEqual(eventRecord([.location])["location"] as? String, Self.place)
        XCTAssertEqual(eventRecord([.url])["url"] as? String, Self.link)
    }

    /// Every detail gives the full 1.9.0 record plus `weekday`, so `--include all` restores what callers had before.
    func testAllDetailsGiveTheFullRecord() {
        let full: Set<String> = [
            "id", "title", "calendar", "allDay", "startDate", "endDate", "weekday", "location", "notes", "url",
            "hasAlarms", "alarms", "travelTimeMinutes", "hasRecurrenceRules", "recurrenceRules",
            "occurrenceDate", "isDetached", "availability", "attendees", "organizer", "myStatus",
        ]
        XCTAssertEqual(Set(eventRecord(Set(Detail.allCases)).keys), full)
    }

    /// A model that works the day out from the date gets it wrong: 2026-12-27 was called a Saturday.
    func testWeekdayNamesTheDayTheEventStarts() throws {
        let event = event()
        let noon = DateComponents(year: 2026, month: 12, day: 27, hour: 12)
        event.startDate = try XCTUnwrap(Calendar.current.date(from: noon))
        event.endDate = event.startDate.addingTimeInterval(3 * 24 * 3600)
        let record = EventKitManager(fields: nil).eventToDict(event)
        XCTAssertEqual(record["weekday"] as? String, "sunday")
    }

    // MARK: - Records for the MCP server's model

    private func manager(_ arguments: String...) throws -> EventKitManager {
        EventKitManager(output: try OutputFormatOptions.parse(arguments), fields: nil)
    }

    private func modelManager(fields: String? = nil) throws -> EventKitManager {
        let selection = try fields.map { try FieldSelection.parse($0, as: EventFields.self) }
        return EventKitManager(fields: selection, forModel: true)
    }

    private static let home: [String: Any] = [
        "title": "Change bed linen",
        "calendar": ["id": "C1", "title": "Home", "calendarType": "calDAV", "source": "iCloud"],
    ]

    private static let ada: [String: Any] = [
        "name": "Ada", "status": "accepted", "role": "required", "isCurrentUser": false, "email": "ada@example.com",
    ]

    /// Only the hidden format changes the shape: a script reading JSON keeps its records.
    func testOnlyTheModelsFormatGivesTheCalendarAsItsName() throws {
        let model = try manager("--format", OutputFormat.sparseJSON.rawValue)
        XCTAssertNotNil(model.eventToDict(event())["calendar"] as? String)
        XCTAssertNotNil(model.reminderToDict(reminder())["list"] as? String)
        for format in OutputFormat.allCases where format != .sparseJSON {
            let other = try manager("--format", format.rawValue)
            XCTAssertNotNil(other.eventToDict(event())["calendar"] as? [String: Any], "\(format)")
            XCTAssertNotNil(other.reminderToDict(reminder())["list"] as? [String: Any], "\(format)")
        }
    }

    /// Every command builds its manager from the output options, so this is the one place `--time-format` gets through.
    func testManagerFromTheOutputOptionsKeepsTheTimeFormat() throws {
        let start = try manager("--time-format", "compact").eventToDict(event())["startDate"] as? String
        XCTAssertNotNil(start?.range(of: #"[+-]\d{4}$"#, options: .regularExpression), start ?? "nil")
    }

    /// `free` said "no slots" and nothing more, and the model spent four calls finding the all-day event behind it.
    func testFreeSaysHowManyDaysAllDayEventsTake() throws {
        XCTAssertTrue(try modelManager().allDayNote(days: 0, ignored: false).isEmpty)
        XCTAssertTrue(try modelManager().allDayNote(days: 0, ignored: true).isEmpty)
        // A script gets the count alone, under a name that says which search it was.
        XCTAssertEqual(
            try manager().allDayNote(days: 7, ignored: false) as? [String: Int], ["daysBlockedByAllDayEvents": 7])
        XCTAssertEqual(
            try manager().allDayNote(days: 7, ignored: true) as? [String: Int], ["daysWithIgnoredAllDayEvents": 7])
    }

    /// The model is told which property ignores all-day events and that the user decides: a day of leave is one too.
    func testFreeTellsTheModelWhatToDoAboutAllDayEvents() throws {
        let blocked = try modelManager().allDayNote(days: 7, ignored: false)
        XCTAssertEqual(blocked["daysBlockedByAllDayEvents"] as? Int, 7)
        let hint = try XCTUnwrap(blocked["hint"] as? String)
        XCTAssertTrue(hint.contains("ignore_all_day"), hint)
        XCTAssertTrue(hint.contains("tell the user"), hint)
        XCTAssertNotNil(try commandTools().first { $0.tool.name == "free" }?.properties()["ignore_all_day"])

        // Searched without them, the answer must not pass for a plain "free".
        let ignored = try modelManager().allDayNote(days: 7, ignored: true)
        XCTAssertEqual(ignored["daysWithIgnoredAllDayEvents"] as? Int, 7)
        XCTAssertTrue(try XCTUnwrap(ignored["hint"] as? String).contains("tell the user"))
        XCTAssertNil(ignored["daysBlockedByAllDayEvents"])
    }

    /// "Home" was a calendar, and the model made it the place of the event.
    func testLighterRecordNamesItsCalendarAndNothingElseOfIt() throws {
        let lighter = try modelManager().lighter(Self.home, nameOf: "calendar")
        XCTAssertEqual(lighter["calendar"] as? String, "Home")
        XCTAssertEqual(lighter["title"] as? String, "Change bed linen")
    }

    /// A field the caller names is in the record, the title beside it or not.
    func testLighterRecordKeepsThePartsOfACalendarTheCallerNamed() throws {
        let named: [String: Set<String>] = [
            "title,calendar.id,calendar.title": ["id", "title"], "calendar.id": ["id"], "calendar.title": ["title"],
        ]
        for (fields, parts) in named {
            let selection = try FieldSelection.parse(fields, as: EventFields.self)
            let record = try modelManager(fields: fields).lighter(selection.narrow(Self.home), nameOf: "calendar")
            XCTAssertEqual((record["calendar"] as? [String: String]).map { Set($0.keys) }, parts, fields)
        }
        // The calendar as a whole is still its name.
        let whole = try modelManager(fields: "title,calendar")
        XCTAssertEqual(whole.lighter(Self.home, nameOf: "calendar")["calendar"] as? String, "Home")
    }

    /// A second date that only repeats the start read as the day the event belongs to.
    func testLighterRecordDropsAnOccurrenceDateThatRepeatsTheStart() throws {
        let start = "2026-12-27T10:35:00+01:00"
        let same = try modelManager().lighter(["startDate": start, "occurrenceDate": start], nameOf: "calendar")
        XCTAssertNil(same["occurrenceDate"])
        XCTAssertEqual(same["startDate"] as? String, start)

        // A moved occurrence: the date says which slot of the series it came from.
        let moved = try modelManager().lighter(
            ["startDate": start, "occurrenceDate": "2026-12-26T10:35:00+01:00"], nameOf: "calendar")
        XCTAssertEqual(moved["occurrenceDate"] as? String, "2026-12-26T10:35:00+01:00")
    }

    /// Attendees were 41% of a day's listing, and the answer used none of them.
    func testAttendeeInAListingForTheModelIsANameAndAStatus() throws {
        let brief = try modelManager().attendeeRecords([Self.ada], inListing: true)
        XCTAssertEqual(brief as? [[String: String]], [["name": "Ada", "status": "accepted"]])
    }

    /// `event show` is where the model gets an address, and a script always gets it.
    func testAttendeeIsWholeOutsideAListingAndForAnyOtherReader() throws {
        let shown = try modelManager().attendeeRecords([Self.ada], inListing: false)
        XCTAssertEqual(shown.first?["email"] as? String, "ada@example.com")
        let listed = EventKitManager(fields: nil).attendeeRecords([Self.ada], inListing: true)
        XCTAssertEqual(listed.first?.count, Self.ada.count)
    }

    /// So "who else is coming?" can leave the user out.
    func testBriefAttendeeSaysWhichOneIsTheUser() throws {
        var me = Self.ada
        me["isCurrentUser"] = true
        let brief = try modelManager().attendeeRecords([me, Self.ada], inListing: true)
        XCTAssertEqual(brief.map { $0["isCurrentUser"] as? Bool }, [true, nil])
    }

    /// Without a name nobody could tell who it is.
    func testBriefAttendeeWithoutANameIsKnownByTheAddress() throws {
        let nameless: [String: Any] = ["name": "", "status": "pending", "email": "ada@example.com"]
        let brief = try modelManager().attendeeRecords([nameless], inListing: true)
        XCTAssertEqual(brief as? [[String: String]], [["name": "ada@example.com", "status": "pending"]])
    }

    func testDefaultReminderRecordIsBriefAndLeaksNoHiddenText() throws {
        let record = reminderRecord()
        XCTAssertEqual(Set(record.keys), Self.briefReminderKeys)
        try assertNoSecrets(record)
    }

    func testReminderDetailsAddOnlyWhatApplies() {
        let withNotes = reminderRecord([.notes])
        XCTAssertEqual(Set(withNotes.keys).subtracting(Self.briefReminderKeys), ["notes"])
        XCTAssertEqual(withNotes["notes"] as? String, Self.note)

        XCTAssertEqual(Set(reminderRecord([.url]).keys).subtracting(Self.briefReminderKeys), ["url"])
    }

    /// `Detail.ofReminders` is what a model is told a reminder can have: exactly the details that add to one.
    func testTheDetailsOfRemindersAreTheOnesThatAddToARecord() {
        for detail in Detail.allCases {
            let adds = Set(reminderRecord([detail]).keys) != Self.briefReminderKeys
            XCTAssertEqual(adds, Detail.ofReminders.contains(detail), detail.rawValue)
        }
    }
}
