import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// `event_save`, `reminder_save` and `calendar_save`: a call with the ID
/// updates, one without it creates, and neither is taken for the other.
final class MCPMergedSaveTests: MCPToolTestCase {
    // MARK: - save: a new one or an existing one

    func testSaveWithoutAnIDCreates() throws {
        let event = try commandLine("event_save", Self.newEvent)
        XCTAssertEqual(
            event, ["event", "add", "--title=t", "--start=s", "--end=e", "--agent-stamp", "--format=json-sparse", "--"])
        XCTAssertNotNil(try Ekcli.parseAsRoot(event) as? AddEvent)

        let reminder = try commandLine("reminder_save", ["title": "t", "list": "L"])
        XCTAssertEqual(
            reminder, ["reminder", "add", "--list=L", "--title=t", "--agent-stamp", "--format=json-sparse", "--"])
        XCTAssertNotNil(try Ekcli.parseAsRoot(reminder) as? AddReminder)

        let calendar = try commandLine("calendar_save", ["title": "t"])
        XCTAssertEqual(calendar, ["calendar", "add", "--title=t", "--format=json-sparse", "--"])
        XCTAssertNotNil(try Ekcli.parseAsRoot(calendar) as? AddCalendar)
    }

    func testSaveWithAnIDUpdates() throws {
        let event = try commandLine("event_save", ["title": "t", "event_id": "ID"])
        XCTAssertEqual(event, ["event", "update", "--title=t", "--agent-stamp", "--format=json-sparse", "--", "ID"])
        let update = try XCTUnwrap(try Ekcli.parseAsRoot(event) as? UpdateEvent)
        XCTAssertEqual(update.eventID, "ID")
        // What makes a new event is no reason to touch an existing one.
        XCTAssertNil(update.start)
        XCTAssertNil(update.end)

        let reminder = try commandLine("reminder_save", ["reminder_id": "ID", "completed": "true"])
        XCTAssertEqual(
            reminder, ["reminder", "update", "--completed=true", "--agent-stamp", "--format=json-sparse", "--", "ID"])
        XCTAssertEqual(try XCTUnwrap(try Ekcli.parseAsRoot(reminder) as? UpdateReminder).reminderID, "ID")

        let calendar = try commandLine("calendar_save", ["calendar_id": "ID", "color": "#FF0000"])
        XCTAssertEqual(calendar, ["calendar", "update", "--color=#FF0000", "--format=json-sparse", "--", "ID"])
        XCTAssertEqual(try XCTUnwrap(try Ekcli.parseAsRoot(calendar) as? UpdateCalendar).calendarID, "ID")
    }

    /// An ID never makes a second event, even with everything a new one needs.
    func testAnIDAlwaysMeansAnUpdate() throws {
        let argv = try commandLine("event_save", Self.newEvent.merging(["event_id": "ID"]) { $1 })
        XCTAssertEqual(Array(argv.prefix(2)), ["event", "update"])
        XCTAssertEqual(argv.last, "ID")
        // A number is an ID too, as it is for every other tool.
        XCTAssertEqual(
            try commandLine("reminder_save", ["reminder_id": .int(7), "title": "t"]),
            ["reminder", "update", "--title=t", "--agent-stamp", "--format=json-sparse", "--", "7"])
    }

    func testNullIDIsAnIDLeftOut() throws {
        for save in Self.saves {
            var arguments: [String: Value] = save.noun == "event" ? Self.newEvent : ["title": "t"]
            if save.noun == "reminder" { arguments["list"] = "L" }
            arguments[save.id] = .null
            XCTAssertEqual(Array(try commandLine(save.tool, arguments).prefix(2)), [save.noun, "add"], save.tool)
        }
    }

    /// A new one made by a slip can't be taken back by calling again.
    func testEmptyIDIsRefusedInsteadOfCreating() throws {
        for save in Self.saves {
            for empty in ["", " ", "\t"] {
                var arguments: [String: Value] = save.noun == "event" ? Self.newEvent : ["title": "t"]
                if save.noun == "reminder" { arguments["list"] = "L" }
                arguments[save.id] = .string(empty)
                try assertRefused(save.tool, arguments, naming: save.id, "empty")
            }
        }
    }

    /// Only an empty string is a slip. Any other value is an ID that won't be found, or not text: neither may create.
    func testIDThatIsNotTextNeverCreates() throws {
        for save in Self.saves {
            var arguments: [String: Value] = save.noun == "event" ? Self.newEvent : ["title": "t"]
            for id: Value in [.array([]), .object([:]), .array(["ID"])] {
                arguments[save.id] = id
                try assertRefused(save.tool, arguments, naming: save.id)
            }
            arguments[save.id] = false
            let argv = try commandLine(save.tool, arguments)
            XCTAssertEqual(Array(argv.prefix(2)), [save.noun, "update"], save.tool)
            XCTAssertEqual(argv.last, "false", save.tool)
        }
    }

    /// Told only what a new one takes, a model would drop the rest and create a second one.
    func testRefusalForANewOneNamesTheIDThatWasLeftOut() throws {
        try assertRefused("event_save", ["id": "E1", "title": "New"], naming: " id.", "without `event_id`")
        try assertRefused(
            "reminder_save", ["title": "Milk", "completed": true], naming: "completed", "without `reminder_id`")
        try assertRefused("calendar_save", ["id": "C1", "title": "t"], naming: " id.", "without `calendar_id`")
        try assertRefused("event_save", ["start": "s", "end": "e"], naming: "title", "without `event_id`")
    }

    /// A client that sends null for everything it doesn't set must still get through.
    func testNullPropertyOfTheOtherCommandIsLeftOut() throws {
        try assertCommandLine(
            "event_save", Self.newEvent.merging(["event_id": .null, "occurrence": .null, "span": .null]) { $1 },
            ["event", "add", "--title=t", "--start=s", "--end=e", "--agent-stamp", "--format=json-sparse", "--"])
        try assertCommandLine(
            "reminder_save", ["reminder_id": "ID", "list": .null, "title": "t"],
            ["reminder", "update", "--title=t", "--agent-stamp", "--format=json-sparse", "--", "ID"])
        // A name no command has is a slip, null or not.
        try assertRefused("event_save", Self.newEvent.merging(["bogus": .null]) { $1 }, naming: "bogus")
    }

    func testANewOneNeedsWhatItsCommandNeeds() throws {
        for property in ["title", "start", "end"] {
            var arguments = Self.newEvent
            arguments[property] = nil
            try assertRefused("event_save", arguments, naming: property, "a new event")
        }
        try assertRefused("reminder_save", ["title": "t"], naming: "list", "a new reminder")
        try assertRefused("reminder_save", ["list": "L"], naming: "title", "a new reminder")
        try assertRefused("calendar_save", [:], naming: "title", "a new calendar")
        try assertRefused("calendar_save", ["color": "#FF0000"], naming: "title", "a new calendar")
    }

    /// A change for an existing event that arrives without its ID must not become a new event.
    func testSaveRefusesWhatOnlyTheOtherCommandTakes() throws {
        for (property, value) in ["span": "all", "occurrence": "2026-03-16T09:00", "add_alarms": "10"] {
            try assertRefused(
                "event_save", Self.newEvent.merging([property: .string(value)]) { $1 }, naming: property,
                "a new event")
        }
        try assertRefused(
            "reminder_save", ["list": "L", "title": "t", "completed": "true"], naming: "completed", "a new reminder")
        try assertRefused("reminder_save", ["reminder_id": "ID", "list": "L"], naming: "list", "reminder_id")
        try assertRefused("event_save", ["event_id": "ID", "bogus": "x"], naming: "bogus")
        try assertRefused("event_save", Self.newEvent.merging(["bogus": "x"]) { $1 }, naming: "bogus")
    }

    /// `event add` has a flag and `event update` an option that takes true or false.
    func testAllDayIsABooleanForANewEventAndAnExistingOne() throws {
        let allDay = try XCTUnwrap(tool("event_save").properties()["all_day"]?.objectValue)
        XCTAssertEqual(allDay["type"], "boolean")

        let new = try commandLine("event_save", Self.newEvent.merging(["all_day": true]) { $1 })
        XCTAssertEqual(new.filter { $0.hasPrefix("--all-day") }, ["--all-day"])
        XCTAssertTrue(try XCTUnwrap(try Ekcli.parseAsRoot(new) as? AddEvent).allDay)
        let timed = try commandLine("event_save", Self.newEvent.merging(["all_day": false]) { $1 })
        XCTAssertEqual(timed.filter { $0.hasPrefix("--all-day") }, [])
        XCTAssertFalse(try XCTUnwrap(try Ekcli.parseAsRoot(timed) as? AddEvent).allDay)

        for value in [true, false] {
            let argv = try commandLine("event_save", ["event_id": "ID", "all_day": .bool(value)])
            XCTAssertEqual(
                argv, ["event", "update", "--all-day=\(value)", "--agent-stamp", "--format=json-sparse", "--", "ID"])
            XCTAssertEqual(try XCTUnwrap(try Ekcli.parseAsRoot(argv) as? UpdateEvent).allDay, value)
        }
    }
}
