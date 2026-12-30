import EventKit
import XCTest

@testable import ekcliCore

/// `--fields` on real records: each one carries the named basic fields plus whatever `--include` adds, and nothing
/// else. In-memory EventKit objects need no permission, so these tests never touch the user's calendars.
final class RecordFieldsTests: XCTestCase {
    private static let note = "SECRET-NOTE passcode 4242"

    private let store = EKEventStore()
    private let slot = TimeSlot(
        start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_003_600))

    private func event() -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.title = "Standup"
        event.notes = Self.note
        event.location = "SECRET-PLACE 1 Hidden Lane"
        event.url = URL(string: "https://secret.example/join?pwd=abc")
        event.startDate = slot.start
        event.endDate = slot.end
        return event
    }

    private func reminder(completed: Bool = false) -> EKReminder {
        let reminder = EKReminder(eventStore: store)
        reminder.title = "Call dentist"
        reminder.notes = Self.note
        reminder.url = URL(string: "https://secret.example/r")
        reminder.isCompleted = completed
        return reminder
    }

    private func manager(
        _ fields: String, as kind: any RecordFields.Type, include: Set<Detail> = []
    ) throws -> EventKitManager {
        EventKitManager(include: include, fields: try FieldSelection.parse(fields, as: kind))
    }

    private func eventRecord(_ fields: String, include: Set<Detail> = []) throws -> [String: Any] {
        try manager(fields, as: EventFields.self, include: include).eventToDict(event())
    }

    private func reminderRecord(_ fields: String, include: Set<Detail> = []) throws -> [String: Any] {
        try manager(fields, as: ReminderFields.self, include: include).reminderToDict(reminder())
    }

    // MARK: - Vocabulary against the builders

    /// A field added to a record but not to the names could never be selected.
    func testNamesMatchTheKeysOfFullRecords() {
        let manager = EventKitManager(fields: nil)
        XCTAssertEqual(paths(in: manager.eventToDict(event()), nested: "calendar"), Set(EventFields.names))
        // An open reminder has no `completionDate`.
        XCTAssertEqual(
            paths(in: manager.reminderToDict(reminder(completed: true)), nested: "list"), Set(ReminderFields.names))
        let calendar = EKCalendar(for: .event, eventStore: store)
        XCTAssertEqual(
            Set(manager.calendarDict(calendar, type: "event", defaultID: nil).keys), Set(CalendarFields.names))
        XCTAssertEqual(Set(manager.slotDict(slot).keys), Set(SlotFields.names))
    }

    // MARK: - Events

    func testEventCarriesOnlyTheNamedFields() throws {
        let record = try eventRecord("startDate,endDate")
        XCTAssertEqual(Set(record.keys), ["startDate", "endDate"])

        let data = try JSONSerialization.data(withJSONObject: record)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        for hidden in ["Standup", "SECRET-NOTE", "SECRET-PLACE", "secret.example"] {
            XCTAssertFalse(json.contains(hidden), "narrowed record leaks \(hidden): \(json)")
        }
    }

    /// `--fields` chooses basic fields only. The builder mixes basic and detail fields, so every detail is checked.
    func testEveryIncludedDetailSurvivesTheNamedEventFields() throws {
        let record = try eventRecord("startDate", include: Set(Detail.allCases))
        XCTAssertEqual(
            Set(record.keys),
            [
                "startDate", "location", "travelTimeMinutes", "notes", "url", "hasAlarms", "alarms",
                "recurrenceRules", "attendees", "organizer",
            ])
        XCTAssertEqual(record["notes"] as? String, Self.note)

        // Named in `--fields` instead, each of those keys is answered with its `--include`.
        for key in record.keys where key != "startDate" {
            XCTAssertThrowsError(try FieldSelection.parse(key, as: EventFields.self), key) { error in
                XCTAssertTrue("\(error)".contains("--include "), "\(key): \(error)")
            }
        }
    }

    func testSubFieldKeepsOnlyThatPartOfTheCalendar() throws {
        let record = try eventRecord("calendar.id")
        XCTAssertEqual(Set(record.keys), ["calendar"])
        let calendar = try XCTUnwrap(record["calendar"] as? [String: Any])
        XCTAssertEqual(Set(calendar.keys), ["id"])
    }

    /// Pins the decision, not the read: EventKit allows no in-memory attendee or read-counting `EKEvent` subclass.
    func testAttendeesAreNeededOnlyForMyStatusOrTheAttendeesDetail() throws {
        XCTAssertTrue(EventKitManager(fields: nil).readsAttendees)
        XCTAssertTrue(try manager("myStatus", as: EventFields.self).readsAttendees)
        XCTAssertFalse(try manager("id", as: EventFields.self).readsAttendees)
        XCTAssertTrue(try manager("id", as: EventFields.self, include: [.attendees]).readsAttendees)
    }

    // MARK: - Reminders, calendars and slots

    func testReminderCarriesOnlyTheNamedFieldsAndDetails() throws {
        XCTAssertEqual(Set(try reminderRecord("title,dueDate").keys), ["title", "dueDate"])
        XCTAssertEqual(Set(try reminderRecord("title", include: [.url]).keys), ["title", "url"])
        // Completed, so its `completionDate` must not ride along with `dueDate`.
        let record = try manager("dueDate", as: ReminderFields.self, include: [.notes, .url])
            .reminderToDict(reminder(completed: true))
        XCTAssertEqual(Set(record.keys), ["dueDate", "notes", "url"])
    }

    /// The full record leaves the key out, but a caller that names a field can rely on it being there.
    func testCompletionDateOfAnOpenReminderIsNullWhenNamed() throws {
        let record = try reminderRecord("completionDate")
        XCTAssertEqual(Set(record.keys), ["completionDate"])
        XCTAssertTrue(record["completionDate"] is NSNull)
    }

    func testCalendarCarriesOnlyTheNamedFields() throws {
        let record = try manager("id,title", as: CalendarFields.self)
            .calendarDict(EKCalendar(for: .event, eventStore: store), type: "event", defaultID: nil)
        XCTAssertEqual(Set(record.keys), ["id", "title"])
    }

    func testSlotCarriesOnlyTheNamedFields() throws {
        let record = try manager("startDate,endDate", as: SlotFields.self).slotDict(slot)
        XCTAssertEqual(Set(record.keys), ["startDate", "endDate"])
    }

    func testSlotRecordDescribesTheSlot() throws {
        let record = EventKitManager(fields: nil).slotDict(slot)
        XCTAssertEqual(record["durationMinutes"] as? Int, 60)
        let start = try XCTUnwrap(record["startDate"] as? String)
        let end = try XCTUnwrap(record["endDate"] as? String)
        XCTAssertLessThan(start, end, "same day and offset, so the strings order like the times")
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let weekday = Calendar.current.component(.weekday, from: slot.start)
        XCTAssertEqual(record["weekday"] as? String, weekdays[weekday - 1])
    }

    // MARK: - Search

    /// The command line refuses such a search; this is the backstop.
    func testEventSearchSkipsATitleTheRecordLeavesOut() throws {
        func matches(_ needle: String, _ fields: String, _ include: Set<Detail> = []) throws -> Bool {
            let manager = try manager(fields, as: EventFields.self, include: include)
            return EventFilter.matchesSearch(needle, in: manager.searchFields(of: event()))
        }
        XCTAssertTrue(try matches("standup", "title"))
        XCTAssertFalse(try matches("standup", "startDate"))
        XCTAssertFalse(try matches("standup", "startDate", [.notes]))
        XCTAssertTrue(try matches("passcode", "startDate", [.notes]), "included notes stay searchable")
    }

    func testReminderSearchSkipsATitleTheRecordLeavesOut() throws {
        func matches(_ needle: String, _ fields: String, _ include: Set<Detail> = []) throws -> Bool {
            let manager = try manager(fields, as: ReminderFields.self, include: include)
            return EventFilter.matchesSearch(needle, in: manager.searchFields(of: reminder()))
        }
        XCTAssertTrue(try matches("dentist", "title"))
        XCTAssertFalse(try matches("dentist", "dueDate"))
        XCTAssertFalse(try matches("dentist", "dueDate", [.notes]))
        XCTAssertTrue(try matches("passcode", "dueDate", [.notes]), "included notes stay searchable")
    }

    // MARK: - Helpers

    /// The record's keys, plus `parent.key` for each key of its nested object.
    private func paths(in record: [String: Any], nested parent: String) -> Set<String> {
        let nested = record[parent] as? [String: Any] ?? [:]
        return Set(record.keys).union(nested.keys.map { "\(parent).\($0)" })
    }
}
