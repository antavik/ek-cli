import ArgumentParser
import XCTest

@testable import ekcliCore

/// `--fields` cuts a record down to the basic fields a caller names.
final class FieldsTests: XCTestCase {
    // MARK: - Parsing

    /// Trimmed, in any letter case, blank entries and repeats dropped.
    func testNamesAreReadIntoTheirCanonicalSpelling() throws {
        XCTAssertEqual(
            try FieldSelection.parse(" STARTDATE ,, calendar.ID,startDate", as: EventFields.self).names,
            ["startDate", "calendar.id"])
    }

    /// No name at all is more likely an unset shell variable than a wish for empty records.
    func testValueWithoutAnyNameIsRejected() {
        for value in ["", " ", ","] {
            assertRejected(value, as: EventFields.self, mentioning: ["at least one", "startDate"])
        }
    }

    func testUnknownNameIsRejectedWithTheValidOnes() {
        assertRejected("title,bogus", as: EventFields.self, mentioning: ["'bogus'", "hasRecurrenceRules"])
        // Unlike `--include`, there is no `all`: leaving `--fields` out means that.
        assertRejected("all", as: EventFields.self, mentioning: ["'all'"])
    }

    func testNameOfAnotherKindIsRejected() {
        assertRejected("calendar.id", as: CalendarFields.self, mentioning: ["'calendar.id'", "allowsModifications"])
        assertRejected("title", as: SlotFields.self, mentioning: ["'title'", "durationMinutes"])
    }

    func testDetailNamePointsAtInclude() {
        assertRejected("notes", as: EventFields.self, mentioning: ["'notes'", "--include notes"])
        assertRejected("notes", as: ReminderFields.self, mentioning: ["'notes'", "--include notes"])
    }

    /// A detail's key that isn't named after it gets the hint too.
    func testDetailKeyPointsAtItsDetail() {
        assertRejected("hasAlarms", as: EventFields.self, mentioning: ["'hasAlarms'", "--include alarms"])
        assertRejected("recurrencerules", as: EventFields.self, mentioning: ["--include recurrence"])
        assertRejected("travelTimeMinutes", as: EventFields.self, mentioning: ["--include location"])
        assertRejected("hasAlarms", as: ReminderFields.self, mentioning: ["'hasAlarms'"], butNot: "--include")
    }

    /// The hint would send the caller to an option that is missing or adds nothing.
    func testDetailTheKindLacksGetsNoIncludeHint() {
        assertRejected("notes", as: CalendarFields.self, mentioning: ["'notes'"], butNot: "--include")
        assertRejected("location", as: ReminderFields.self, mentioning: ["'location'"], butNot: "--include")
    }

    // MARK: - Narrowing

    func testOnlySelectedKeysAreKept() throws {
        try assertNarrowed(to: "title,startDate", gives: ["title": "Standup", "startDate": "09:00"])
    }

    func testParentKeepsTheWholeNestedObject() throws {
        let whole = ["calendar": ["id": "C1", "title": "Work", "source": "iCloud"]]
        try assertNarrowed(to: "calendar", gives: whole)
        try assertNarrowed(to: "calendar,calendar.id", gives: whole)
    }

    func testSubKeysKeepOnlyThemselves() throws {
        try assertNarrowed(to: "calendar.id", gives: ["calendar": ["id": "C1"]])
        try assertNarrowed(to: "calendar.id,calendar.title", gives: ["calendar": ["id": "C1", "title": "Work"]])
    }

    /// A caller that names a field can rely on its key being there.
    func testSelectedKeyMissingFromTheRecordIsNull() throws {
        try assertNarrowed(to: "title,myStatus", gives: ["title": "Standup", "myStatus": NSNull()])
    }

    func testSubKeyOfAMissingParentIsLeftOut() throws {
        let selection = try FieldSelection.parse("title,calendar.id", as: EventFields.self)
        XCTAssertEqual(selection.narrow(["title": "Standup"]) as NSDictionary, ["title": "Standup"])
    }

    // MARK: - Helpers

    private func assertRejected(
        _ value: String, as kind: any RecordFields.Type, mentioning texts: [String], butNot unwanted: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try FieldSelection.parse(value, as: kind), "'\(value)'", file: file, line: line) { error in
            guard let message = (error as? ValidationError)?.message else {
                return XCTFail("'\(value)': not a ValidationError: \(error)", file: file, line: line)
            }
            for text in texts {
                XCTAssertTrue(
                    message.contains(text), "'\(value)': no \"\(text)\" in: \(message)", file: file, line: line)
            }
            if let unwanted {
                XCTAssertFalse(
                    message.contains(unwanted), "'\(value)': \"\(unwanted)\" in: \(message)", file: file, line: line)
            }
        }
    }

    /// The record also carries `notes`, no basic field: a key the vocabulary doesn't know must never get through.
    private func assertNarrowed(
        to fields: String, gives expected: [String: Any], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let record: [String: Any] = [
            "id": "E1",
            "title": "Standup",
            "startDate": "09:00",
            "calendar": ["id": "C1", "title": "Work", "source": "iCloud"],
            "notes": "passcode 4242",
        ]
        let narrowed = try FieldSelection.parse(fields, as: EventFields.self).narrow(record)
        XCTAssertEqual(narrowed as NSDictionary, expected as NSDictionary, file: file, line: line)
    }
}
