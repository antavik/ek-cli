import MCP
import XCTest

@testable import ekcli

/// Where a tool says less than the help it is built from, and that the list of
/// tools stays small: a client sends all of it to its model with every request.
final class MCPToolWordingTests: MCPToolTestCase {
    /// The form the records show a date in, so that a model sends back what it read.
    private static let dates = "local time (2026-02-01 or 2026-02-01T09:30) or a shorthand (today, fri, +2h)"

    // MARK: - Shared formats

    func testDateFormatsAreSaidBriefly() throws {
        // What the help adds around the formats is kept.
        XCTAssertEqual(
            try description("event_list", "from"), "Start date in \(Self.dates). Defaults to the start of today.")
        XCTAssertEqual(
            try description("event_save", "recurrence_end_date"),
            "End the recurrence on this date, in \(Self.dates). On update, 'none' makes it open-ended.")

        let dateProperties = [
            "event_list": ["from", "to"], "event_save": ["start", "end", "recurrence_end_date"],
            "reminder_save": ["due"], "free": ["from", "to"],
        ]
        for (tool, properties) in dateProperties {
            for property in properties {
                let text = try XCTUnwrap(description(tool, property), "\(tool).\(property)")
                XCTAssertTrue(text.contains(Self.dates), "\(tool).\(property): \(text)")
            }
        }
    }

    func testAlarmFormatIsSaidBriefly() throws {
        let offsets =
            "comma-separated offsets before the start, in minutes or with a unit (10, 15m, 1.5h, 2d, 1w); "
            + "+30m is after it; 'none' for no alarms"
        // The tool's own text, for an update, is pinned by `MCPMergedToolTests`.
        // This is the command behind it that replaces no alarms.
        let add = try XCTUnwrap(tool("event_save").members.last)
        XCTAssertEqual(
            try add.properties()["alarms"]?.objectValue?["description"],
            .string("Alarms relative to the start: \(offsets)."))
    }

    // MARK: - Options every command shares

    /// `fields` says the same wherever it is. `include` names the details the tool's records can have: a reminder has
    /// two of an event's seven, and a model asked for the other five.
    func testFieldsAndIncludeOfEveryToolThatReads() throws {
        func said(_ property: String) throws -> [String: String] {
            try commandTools().reduce(into: [:]) { said, tool in
                said[tool.tool.name] = try tool.properties()[property]?.objectValue?["description"]?.stringValue
            }
        }
        let fields = "Comma-separated fields to keep in each record. Default: all."
        let ofEvents =
            "Comma-separated details to add to each record: location, notes, url, attendees, organizer, alarms, "
            + "recurrence."
        let ofReminders = "Comma-separated details to add to each record: notes, url."
        XCTAssertEqual(
            try said("include"),
            [
                "event_list": ofEvents, "event_show": ofEvents, "next": ofEvents,
                "reminder_list": ofReminders, "reminder_show": ofReminders,
            ])
        XCTAssertEqual(
            try said("fields"),
            Dictionary(
                uniqueKeysWithValues: [
                    "calendar_list", "event_list", "event_show", "next", "free", "reminder_list", "reminder_show",
                ].map { ($0, fields) }))
    }

    /// A tool that changes something answers with the one record it changed,
    /// so the two options would be read with every request for nothing.
    func testOnlyToolsThatReadShapeTheirRecords() throws {
        for tool in try commandTools() {
            let name = tool.tool.name
            let properties = try tool.properties()
            let offered = CommandTool.recordOptions.intersection(properties.keys)
            if tool.tool.annotations.readOnlyHint != true {
                XCTAssertEqual(offered, [], "\(name) changes something")
            }
            guard offered.isEmpty else { continue }
            // Nor is a model told about an option it can't pass.
            for (property, schema) in properties {
                let text = schema.objectValue?["description"]?.stringValue ?? ""
                for option in CommandTool.recordOptions {
                    XCTAssertFalse(text.contains("`\(option)`"), "\(name).\(property): \(text)")
                }
            }
        }
        // A call that passes one anyway is told so: dropping it would hide the slip.
        let calls: [String: [String: Value]] = [
            "event_save": ["event_id": "ID"], "reminder_save": ["reminder_id": "ID"],
            "delete": ["kind": "event", "id": "ID"],
        ]
        for (name, arguments) in calls {
            let call = arguments.merging(["fields": "id"]) { $1 }
            XCTAssertThrowsError(try tool(name).commandLine(call), name) { error in
                XCTAssertTrue("\(error)".contains("no property fields"), "\(error)")
            }
        }
    }

    /// An entry nothing uses any more would be kept up for no one.
    func testEveryRewordingIsUsed() throws {
        let tools = try commandTools()
        let properties = try tools.flatMap { try $0.properties() }
        let descriptions = properties.compactMap { $0.value.objectValue?["description"]?.stringValue }
        for (help, brief) in ToolWording.phrases {
            XCTAssertTrue(descriptions.contains { $0.contains(brief) }, "no description says: \(brief)")
            XCTAssertFalse(descriptions.contains { $0.contains(help) }, "still in a description: \(help)")
        }
    }

    // MARK: - Rules for every description

    func testValuesOfAnEnumAreNotRepeated() throws {
        XCTAssertEqual(try description("event_list", "availability"), "Filter events by EventKit availability.")
        let availability = try XCTUnwrap(tool("event_save").properties()["availability"]?.objectValue)
        XCTAssertEqual(availability["enum"], ["busy", "free", "tentative", "unavailable"])
        // Values the help explains one by one stay.
        XCTAssertEqual(
            try description("delete", "span"),
            "For a recurring event: this (just the occurrence), future (it and every later one), or all "
                + "(the whole series). Default: this. Only for an event.")
    }

    /// A client has `dry_run`, not `--dry-run`.
    func testOptionsAreNamedAsProperties() throws {
        XCTAssertEqual(
            try description("event_list", "days"), "How many days to list when `to` is omitted (default: 7).")
        XCTAssertEqual(
            try description("event_list", "to")?.hasSuffix("Defaults to `days` after the start."), true)

        for tool in try commandTools() {
            var texts = [tool.tool.description ?? ""]
            texts += try tool.properties().values.compactMap { $0.objectValue?["description"]?.stringValue }
            for text in texts {
                XCTAssertFalse(text.contains("--"), "\(tool.tool.name) names an option: \(text)")
            }
        }
    }

    // MARK: - Size

    /// The help as written made 30 KB, for one tool a command. Raise the limit only for a new tool, command or option,
    /// not for longer wording. The last raise, by 300 bytes, was for `now`.
    func testListOfToolsStaysSmall() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let size = try encoder.encode([NowTool.tool] + commandTools().map(\.tool)).count
        XCTAssertLessThan(size, 16_400, "the list of tools is \(size) bytes")
    }
}
