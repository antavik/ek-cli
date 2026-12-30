import EventKit
import XCTest

@testable import ekcliCore

/// What a record costs the MCP server's model, which reads a date a token a digit: moments without what goes without
/// saying, flags only when set, and a calendar by what it is picked by. A script's records stay as they were.
/// In-memory EventKit objects need no permission.
final class ModelRecordTests: XCTestCase {
    private let store = EKEventStore()
    private let model = EventKitManager(fields: nil, forModel: true)
    private let script = EventKitManager(fields: nil)

    private func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0)
        throws -> Date
    {
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return try XCTUnwrap(Calendar.current.date(from: parts))
    }

    private func event(from start: Date, to end: Date, allDay: Bool = false) -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.title = "Standup"
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        return event
    }

    // MARK: - Dates

    /// 16 characters for 25, and the form every date option takes.
    func testMomentForTheModelIsLocalTimeToTheMinute() throws {
        let moment = try local(2026, 3, 9, 16, 0)
        XCTAssertEqual(model.dateText(moment), "2026-03-09T16:00")
        XCTAssertEqual(model.dateText(try local(2026, 3, 9, 9, 5)), "2026-03-09T09:05")
        // A script gets the offset, as before.
        let whole = script.dateText(moment)
        XCTAssertTrue(whole.hasPrefix("2026-03-09T16:00:00"), whole)
        XCTAssertGreaterThan(whole.count, 19, "no offset: \(whole)")
    }

    /// Without them 16:00:30 and 16:00 would be one text for two moments.
    func testSecondsStayWhenTheyAreNotZero() throws {
        XCTAssertEqual(model.dateText(try local(2026, 3, 9, 16, 0, 30)), "2026-03-09T16:00:30")
        XCTAssertEqual(model.dateText(try local(2026, 3, 9, 23, 59, 59)), "2026-03-09T23:59:59")
        // "Now" is never on the second, and no form shows a part of one.
        XCTAssertEqual(model.dateText(try local(2026, 3, 9, 16, 0, 30) + 0.4), "2026-03-09T16:00:30")
        XCTAssertEqual(model.dateText(try local(2026, 3, 9, 16, 0) + 0.4), "2026-03-09T16:00")
    }

    /// The model passes back what it read, as `occurrence` or a new `start`. In the night the clocks go back a local
    /// time alone is two moments: there the offset must stay. New York, so the test meets that night wherever it runs.
    func testEveryMomentReadsBackAsItself() throws {
        let zone = ProcessInfo.processInfo.environment["TZ"]
        setenv("TZ", "America/New_York", 1)
        NSTimeZone.resetSystemTimeZone()
        defer {
            if let zone { setenv("TZ", zone, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        XCTAssertEqual(TimeZone.current.identifier, "America/New_York")
        let model = EventKitManager(fields: nil, forModel: true)

        // 2026-11-01: 01:30 comes twice, at 05:30 and at 06:30 UTC.
        let first = Date(timeIntervalSince1970: 1_793_511_000)
        let texts = [first, first + 3600].map(model.dateText)
        XCTAssertEqual(Set(texts), ["2026-11-01T01:30", "2026-11-01T01:30:00-05:00"])
        // The night before and the one the clocks go forward, a quarter of an hour at a time.
        for night in [first - 6 * 3600, Date(timeIntervalSince1970: 1_772_946_000)] {
            for step in 0..<48 {
                let moment = night + Double(step) * 900
                let text = model.dateText(moment)
                XCTAssertEqual(DateParsing.parse(text), moment, text)
            }
        }
    }

    /// Midnight and 23:59:59 said nothing a day doesn't, in 50 tokens.
    func testAllDayEventForTheModelHasDays() throws {
        let start = try local(2026, 6, 22)
        let end = try local(2026, 6, 23, 23, 59, 59)
        let record = model.eventToDict(event(from: start, to: end, allDay: true))
        XCTAssertEqual(record["startDate"] as? String, "2026-06-22")
        XCTAssertEqual(record["endDate"] as? String, "2026-06-23", "the last day, not the day after")
        XCTAssertEqual(record["allDay"] as? Bool, true)
        XCTAssertEqual(record["weekday"] as? String, "monday")
        // Passed back, the days are the same event's.
        XCTAssertEqual(DateParsing.parse("2026-06-22"), start)

        // An all-day occurrence's slot is its day's midnight in UTC: the evening before in New York, yet the 22nd.
        let slot = Date(timeIntervalSince1970: 1_782_086_400)
        for zone in ["America/New_York", "Europe/Berlin", "Pacific/Auckland", "UTC"] {
            let zone = try XCTUnwrap(TimeZone(identifier: zone))
            XCTAssertEqual(EventKitManager.day(ofAllDay: slot, in: zone), "2026-06-22", zone.identifier)
        }
        // Any other moment is on its local day.
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(EventKitManager.day(ofAllDay: slot + 4 * 3600, in: newYork), "2026-06-22")
        XCTAssertEqual(EventKitManager.day(ofAllDay: slot + 3 * 3600, in: newYork), "2026-06-21")

        let whole = script.eventToDict(event(from: start, to: end, allDay: true))
        XCTAssertEqual((whole["startDate"] as? String)?.hasPrefix("2026-06-22T00:00:00"), true)
        XCTAssertEqual((whole["endDate"] as? String)?.hasPrefix("2026-06-23T23:59:59"), true)
    }

    func testTimedEventForTheModelHasMomentsAndNoFlagThatIsFalse() throws {
        let standup = event(from: try local(2026, 6, 22, 9, 30), to: try local(2026, 6, 22, 10, 0))
        let record = model.eventToDict(standup)
        XCTAssertEqual(record["startDate"] as? String, "2026-06-22T09:30")
        XCTAssertEqual(record["endDate"] as? String, "2026-06-22T10:00", "whole: a time alone would mean today")
        for flag in ["allDay", "hasRecurrenceRules", "isDetached"] {
            XCTAssertNil(record[flag], flag)
            XCTAssertEqual(script.eventToDict(standup)[flag] as? Bool, false, flag)
        }
    }

    func testSlotForTheModelHasShortMoments() throws {
        let slot = TimeSlot(start: try local(2026, 6, 22, 8, 0), end: try local(2026, 6, 22, 9, 0))
        let record = model.slotDict(slot)
        XCTAssertEqual(record["startDate"] as? String, "2026-06-22T08:00")
        XCTAssertEqual(record["endDate"] as? String, "2026-06-22T09:00")
    }

    // MARK: - Flags

    /// Three flags and `busy` were a tenth of a listing and the same in nearly every record.
    func testWhatHoldsForMostRecordsIsLeftOut() throws {
        let record: [String: Any] = [
            "title": "Standup", "allDay": false, "hasRecurrenceRules": false, "isDetached": false,
            "availability": "busy", "completed": false, "priority": 0,
        ]
        let lighter = model.lighter(record, nameOf: "calendar")
        // A priority of 0 is a value, not a flag.
        XCTAssertEqual(Set(lighter.keys), ["title", "priority"])
        XCTAssertEqual(lighter["priority"] as? Int, 0)
    }

    func testWhatSetsARecordApartStays() throws {
        let record: [String: Any] = [
            "allDay": true, "hasRecurrenceRules": true, "isDetached": true, "availability": "free", "completed": true,
        ]
        let lighter = model.lighter(record, nameOf: "calendar")
        XCTAssertEqual(Set(lighter.keys), Set(record.keys))
        XCTAssertEqual(lighter["availability"] as? String, "free")
    }

    func testAFieldTheCallerNamedStays() throws {
        let fields = try FieldSelection.parse("allDay,availability", as: EventFields.self)
        let asked = EventKitManager(fields: fields, forModel: true)
        let lighter = asked.lighter(["allDay": false, "availability": "busy", "isDetached": false], nameOf: "calendar")
        XCTAssertEqual(lighter["allDay"] as? Bool, false)
        XCTAssertEqual(lighter["availability"] as? String, "busy")
        XCTAssertNil(lighter["isDetached"])
    }

    // MARK: - Calendars

    /// The colour and the account's protocol were a third of the list.
    func testCalendarForTheModelIsWhatItIsPickedBy() throws {
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = "Work"
        let record = model.calendarDict(calendar, type: "event", defaultID: nil)
        XCTAssertEqual(Set(record.keys), ["id", "title", "type", "source"])
        XCTAssertEqual(record["title"] as? String, "Work")
        XCTAssertEqual(record["id"] as? String, calendar.calendarIdentifier)

        let whole = script.calendarDict(calendar, type: "event", defaultID: nil)
        XCTAssertEqual(whole["allowsModifications"] as? Bool, true, "or the model's record would have to say")
    }

    func testCalendarForTheModelSaysWhenNewThingsGoToIt() throws {
        let calendar = EKCalendar(for: .event, eventStore: store)
        let record = model.calendarDict(calendar, type: "event", defaultID: calendar.calendarIdentifier)
        XCTAssertEqual(record["isDefault"] as? Bool, true)
    }

    func testCalendarFieldsTheCallerNamedAreAsAScriptGetsThem() throws {
        let fields = try FieldSelection.parse("title,color,isDefault", as: CalendarFields.self)
        let record = EventKitManager(fields: fields, forModel: true)
            .calendarDict(EKCalendar(for: .event, eventStore: store), type: "event", defaultID: nil)
        XCTAssertEqual(Set(record.keys), ["title", "color", "isDefault"])
        XCTAssertEqual(record["isDefault"] as? Bool, false)
    }

    // MARK: - The end of a range

    /// `to` 2026-03-31 is searched to the start of April 1. Shown as that moment, a model said it went through April 1.
    func testARangeThatEndsWithADayNamesItsLastDayForTheModel() throws {
        let start = try local(2026, 3, 30, 9)
        XCTAssertEqual(model.rangeEndText(try local(2026, 4, 1), from: start), "2026-03-31")
        XCTAssertEqual(model.rangeEndText(try local(2027, 1, 1), from: start), "2026-12-31")
        // Any other moment is itself.
        XCTAssertEqual(model.rangeEndText(try local(2026, 3, 31, 17), from: start), "2026-03-31T17:00")
        // So is the end of a range with nothing in it: the day before would be before its start.
        let midnight = try local(2026, 4, 1)
        XCTAssertEqual(model.rangeEndText(midnight, from: midnight), "2026-04-01T00:00")
        // A script gets the moment, in the one form its dates have.
        XCTAssertEqual(script.rangeEndText(midnight, from: start), script.dateText(midnight))
    }

    /// EventKit is asked for both ends of a range, so what starts at the moment it is searched to is left out here.
    func testWhatStartsAtTheEndOfARangeIsNotInIt() throws {
        let end = try local(2026, 4, 1)
        let nextDay = event(from: end, to: try local(2026, 4, 1, 23, 59, 59), allDay: true)
        let lastMinute = event(from: try local(2026, 3, 31, 23, 59), to: try local(2026, 4, 1, 0, 30))
        XCTAssertFalse(EventKitManager.starts(nextDay, before: end))
        XCTAssertTrue(EventKitManager.starts(lastMinute, before: end))

        // `free` keeps a meeting that starts where its search ends: with `--buffer` the minutes before it are taken.
        // The next day's all-day event is not in the search.
        let atTheEnd = event(from: end, to: try local(2026, 4, 1, 1))
        XCTAssertTrue(EventKitManager.takesTime(atTheEnd, inSearchUntil: end))
        XCTAssertFalse(EventKitManager.takesTime(nextDay, inSearchUntil: end))
        XCTAssertTrue(EventKitManager.takesTime(lastMinute, inSearchUntil: end))
    }

    // MARK: - A calendar by its title

    private func calendars(_ titles: [String]) -> [EKCalendar] {
        titles.map { title in
            let calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = title
            return calendar
        }
    }

    private func lookup(_ title: String, among calendars: [EKCalendar], reminders: Bool = false) -> (
        found: EKCalendar?, error: String?
    ) {
        switch EventKitManager.calendar(titled: title, among: calendars, isReminderList: reminders) {
        case .success(let calendar): return (calendar, nil)
        case .failure(let output): return (nil, output.toDictionary()["error"] as? String)
        }
    }

    /// A record shows its calendar by title, and that is what comes back.
    func testTheOnlyCalendarWithATitleIsFoundByIt() throws {
        let all = calendars(["Work", "Home", "Birthdays"])
        XCTAssertTrue(lookup("Home", among: all).found === all[1])
        XCTAssertTrue(lookup("work", among: all).found === all[0], "whatever its case")
        XCTAssertTrue(lookup("BIRTHDAYS", among: all).found === all[2])
    }

    /// Either pick could read or write the wrong calendar.
    func testATitleOfSeveralCalendarsIsRefusedWithTheirIDs() throws {
        let all = calendars(["Birthdays", "Work", "birthdays"])
        let result = lookup("Birthdays", among: all)
        XCTAssertNil(result.found)
        let error = try XCTUnwrap(result.error)
        XCTAssertTrue(error.hasPrefix("2 calendars are titled 'Birthdays'"), error)
        for calendar in [all[0], all[2]] {
            XCTAssertTrue(error.contains(calendar.calendarIdentifier), error)
        }
        XCTAssertFalse(error.contains(all[1].calendarIdentifier), error)
    }

    func testATitleNoCalendarHasSaysWhereTheCalendarsAre() throws {
        let all = calendars(["Work"])
        let missing = try XCTUnwrap(lookup("Wrok", among: all).error)
        XCTAssertTrue(missing.contains("'Wrok'"), missing)
        XCTAssertTrue(missing.contains("ek-cli calendar list"), missing)
        // Part of a title is not the title.
        XCTAssertNotNil(lookup("Wor", among: all).error)

        let list = try XCTUnwrap(lookup("Groceries", among: [], reminders: true).error)
        XCTAssertTrue(list.contains("calendar list --type reminder"), list)
    }

    /// A record shows the model a calendar by its title, and it passes back what it was shown. An alias of that name
    /// would send the call to the calendar the alias stands for: another one.
    func testAnAliasThatIsAlsoAnotherCalendarsTitleIsRefusedForTheModel() throws {
        let all = calendars(["Home", "Personal", "Work"])
        let home = all[0].calendarIdentifier
        func clash(_ alias: String, in manager: EventKitManager? = nil) -> String? {
            (manager ?? model).titleClash(ofAlias: alias, for: home, among: all)?.toDictionary()["error"] as? String
        }

        let error = try XCTUnwrap(clash("Personal"))
        XCTAssertTrue(error.contains("'Personal'"), error)
        XCTAssertTrue(error.contains(home), error)
        XCTAssertTrue(error.contains(all[1].calendarIdentifier), error)
        XCTAssertFalse(error.contains(all[2].calendarIdentifier), error)
        XCTAssertNotNil(clash("personal"), "a title is found whatever its case")

        // The alias is the title of its own calendar, or of none.
        XCTAssertNil(clash("Home"))
        XCTAssertNil(clash("h"))
        // Not an alias: the name came through as it was passed.
        XCTAssertNil(clash(home))
        // On a command line the alias wins, as it always has: whoever typed it set it.
        XCTAssertNil(clash("Personal", in: script))

        // An alias may stand for a title. Its own calendar is then found by that title, and is not another one.
        XCTAssertNil(model.titleClash(ofAlias: "work", for: "Work", among: all))
        XCTAssertNotNil(model.titleClash(ofAlias: "Personal", for: "Home", among: all))
    }

    /// `--calendar "$UNSET"` must fail, and not write to a calendar that happens to have no title.
    func testAnEmptyOrIDShapedValueIsNeverATitle() throws {
        for value in ["", "CA513B39-1659-4359-8FE9-0C2A3DCEF153"] {
            let result = lookup(value, among: calendars([value, "Work"]))
            XCTAssertNil(result.found, value)
            XCTAssertNotNil(result.error, value)
        }
    }
}
