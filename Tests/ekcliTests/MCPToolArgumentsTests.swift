import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// The command line a tool call becomes, or its refusal. No command runs: it would read or change real Calendar data.
final class MCPToolArgumentsTests: MCPToolTestCase {
    // MARK: - Shape

    func testOptionsThenFlagsThenPositionalsInDeclaredOrder() throws {
        try assertCommandLine(
            "event_save",
            [
                "all_day": true, "notes": "n", "geocode": true, "location": "l", "end": "e", "start": "s",
                "title": "t",
            ],
            [
                "event", "add", "--title=t", "--start=s", "--end=e", "--location=l", "--notes=n", "--geocode",
                "--all-day", "--agent-stamp", "--format=json-sparse", "--",
            ])
        try assertCommandLine(
            "alias_set", ["id": "ID", "name": "work"], ["alias", "set", "--format=json-sparse", "--", "work", "ID"])
        try assertCommandLine("alias_list", [:], ["alias", "list", "--format=json-sparse", "--"])
    }

    func testValuesThatLookLikeOptionsStayValues() throws {
        let add = try commandLine("event_save", Self.newEvent.merging(["title": "-x"]) { $1 })
        XCTAssertTrue(add.contains("--title=-x"), "event_save.title: \(add)")
        XCTAssertEqual(try XCTUnwrap(try Ekcli.parseAsRoot(add) as? AddEvent).title, "-x")

        let delete = try commandLine("delete", ["kind": "event", "id": "--span=all"])
        XCTAssertEqual(delete, ["event", "delete", "--format=json-sparse", "--", "--span=all"])
        let parsed = try XCTUnwrap(try Ekcli.parseAsRoot(delete) as? DeleteEvent)
        XCTAssertEqual(parsed.eventID, "--span=all", "delete.id")
        XCTAssertEqual(parsed.span, .this, "delete.span")
    }

    // MARK: - Values

    func testScalarsBecomeText() throws {
        let searches: [(value: Value, token: String)] = [
            (.string("a b"), "--search=a b"), (.int(7), "--search=7"), (.double(2.5), "--search=2.5"),
        ]
        for (value, token) in searches {
            try assertCommandLine("next", ["search": value], ["next", token, "--format=json-sparse", "--"])
        }
        try assertCommandLine(
            "reminder_show", ["reminder_id": .int(7)], ["reminder", "show", "--format=json-sparse", "--", "7"])
    }

    func testNullOptionIsLeftOut() throws {
        try assertCommandLine(
            "event_show", ["event_id": "ID", "occurrence": .null],
            ["event", "show", "--format=json-sparse", "--", "ID"])
    }

    /// `--notes=` parses as an option without a value; `alarms` takes the next token even if it looks like an option.
    func testEmptyValueIsATokenOfItsOwn() throws {
        for (property, option) in [("notes", "--notes"), ("alarms", "--alarms")] {
            let argv = try commandLine("event_save", ["event_id": "ID", property: ""])
            XCTAssertEqual(
                argv, ["event", "update", option, "", "--agent-stamp", "--format=json-sparse", "--", "ID"],
                "event_save.\(property)")
            let parsed = try XCTUnwrap(
                try Ekcli.parseAsRoot(argv) as? UpdateEvent, "event_save.\(property): \(argv)")
            XCTAssertEqual(
                property == "notes" ? parsed.notes : parsed.alarms, "", "event_save.\(property) after parsing")
            XCTAssertEqual(parsed.outputFormat.format, .sparseJSON, "event_save.\(property): format")
            XCTAssertEqual(parsed.eventID, "ID", "event_save.\(property): event_id")
        }
    }

    /// A combining character would join the `=` in front of it into one character the parser doesn't see as `=`.
    func testValueStartingWithACombiningCharacterIsATokenOfItsOwn() throws {
        for title in ["\u{301}clair", "\u{FE0F} Lunch"] {
            let argv = try commandLine("event_save", ["event_id": "ID", "title": .string(title)])
            XCTAssertEqual(
                argv, ["event", "update", "--title", title, "--agent-stamp", "--format=json-sparse", "--", "ID"])
            let parsed = try XCTUnwrap(try Ekcli.parseAsRoot(argv) as? UpdateEvent, "\(argv)")
            XCTAssertEqual(parsed.title, title)
            XCTAssertEqual(parsed.eventID, "ID")
        }
    }

    // MARK: - Refused

    func testUnknownPropertyIsRefused() throws {
        try assertRefused("next", ["bogus": "x"], naming: "bogus")
        // Not even as null: the name is wrong whatever its value.
        try assertRefused("next", ["bogus": .null], naming: "bogus")
        // Options of the command that the tool doesn't have.
        try assertRefused("next", ["format": "csv"], naming: "format")
        try assertRefused("next", ["time_format": "compact"], naming: "time_format")
    }

    func testMissingRequiredPropertyIsRefused() throws {
        for value: Value? in [nil, .null] {
            for property in ["title", "start", "end"] {
                var arguments = Self.newEvent
                arguments[property] = value
                try assertRefused("event_save", arguments, naming: property)
            }
            var arguments: [String: Value] = [:]
            arguments["event_id"] = value
            try assertRefused("event_show", arguments, naming: "event_id")
        }
    }

    func testListsAndObjectsAreRefused() throws {
        for value: Value in [["x"], ["key": "x"]] {
            try assertRefused("event_save", Self.newEvent.merging(["notes": value]) { $1 }, naming: "notes")
            try assertRefused("event_show", ["event_id": value], naming: "event_id")
        }
    }

    /// An argument of a program ends at the first NUL, so the rest of the value would be dropped.
    func testNULIsRefused() throws {
        let value: Value = "a\u{0}b"
        try assertRefused("event_save", Self.newEvent.merging(["notes": value]) { $1 }, naming: "notes")
        try assertRefused("event_show", ["event_id": value], naming: "event_id")
    }
}
