import EventKit
import XCTest

@testable import ekcliCore

/// `--search` must only look at fields the record returns, or a caller could learn hidden notes or a hidden location
/// by probing with searches. In-memory EventKit objects need no permission, so nothing here reads a real calendar.
final class SearchFieldsTests: XCTestCase {
    private let store = EKEventStore()

    private func eventMatches(_ needle: String, _ include: Set<Detail> = []) -> Bool {
        let event = EKEvent(eventStore: store)
        event.title = "Standup"
        event.location = "Room 301"
        event.notes = "passcode 4242"
        return EventFilter.matchesSearch(
            needle, in: EventKitManager(include: include, fields: nil).searchFields(of: event))
    }

    private func reminderMatches(_ needle: String, _ include: Set<Detail> = []) -> Bool {
        let reminder = EKReminder(eventStore: store)
        reminder.title = "Call dentist"
        reminder.location = "Room 301"
        reminder.notes = "passcode 4242"
        return EventFilter.matchesSearch(
            needle, in: EventKitManager(include: include, fields: nil).searchFields(of: reminder))
    }

    func testEventSearchSeesOnlyReturnedFields() {
        XCTAssertTrue(eventMatches("standup"), "the title is always searched")
        XCTAssertFalse(eventMatches("passcode"), "hidden notes must not be searchable")
        XCTAssertFalse(eventMatches("room"), "a hidden location must not be searchable")

        XCTAssertTrue(eventMatches("passcode", [.notes]))
        XCTAssertFalse(eventMatches("room", [.notes]))
        XCTAssertTrue(eventMatches("room", [.location]))
    }

    /// Details that carry no searchable text must not widen the search.
    func testOtherDetailsDoNotWidenEventSearch() {
        let others: Set<Detail> = [.url, .attendees, .organizer, .alarms, .recurrence]
        XCTAssertFalse(eventMatches("passcode", others))
        XCTAssertFalse(eventMatches("room", others))
    }

    func testReminderSearchSeesOnlyReturnedFields() {
        XCTAssertTrue(reminderMatches("dentist"), "the title is always searched")
        XCTAssertFalse(reminderMatches("passcode"), "hidden notes must not be searchable")
        XCTAssertTrue(reminderMatches("passcode", [.notes]))
        XCTAssertFalse(
            reminderMatches("room", Set(Detail.allCases)),
            "a reminder record never carries a location, so it is never searched")
    }
}
