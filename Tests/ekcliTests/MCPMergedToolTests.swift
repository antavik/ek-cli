import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// The tools that stand for several commands: which they are, and what their schemas and descriptions say.
final class MCPMergedToolTests: MCPToolTestCase {
    // MARK: - Which tools

    /// Written out here, not read from `CommandTool.merges`: which commands share a tool is a decision.
    func testMergedToolsStandForTheseCommands() throws {
        let expected = [
            "delete": ["event delete", "reminder delete", "calendar delete"],
            "event_save": ["event update", "event add"],
            "reminder_save": ["reminder update", "reminder add"],
            "calendar_save": ["calendar update", "calendar add"],
        ]
        let merged = try commandTools().filter { !$0.members.isEmpty }
        XCTAssertEqual(
            Dictionary(
                uniqueKeysWithValues: merged.map { ($0.tool.name, $0.members.map { $0.path.joined(separator: " ") }) }),
            expected)
    }

    // MARK: - Schema

    func testRequiredIsWhatEveryCommandBehindTheToolRequires() throws {
        XCTAssertEqual(Set(try tool("delete").requiredProperties), ["kind", "id"])
        for save in Self.saves {
            XCTAssertEqual(try tool(save.tool).requiredProperties, [], save.tool)
            XCTAssertNil(try XCTUnwrap(tool(save.tool).tool.inputSchema.objectValue)["required"], save.tool)
        }
    }

    func testDeleteProperties() throws {
        let properties = try tool("delete").properties()
        XCTAssertEqual(
            Set(properties.keys), ["kind", "id", "dry_run", "yes", "span", "occurrence"])
        XCTAssertEqual(
            properties["kind"],
            [
                "type": "string", "enum": ["event", "reminder", "calendar"],
                "description": "What `id` names. A reminder list counts as a calendar.",
            ])
        XCTAssertEqual(properties["id"], ["type": "string", "description": "The ID of what to delete."])
        XCTAssertEqual(properties["dry_run"]?.objectValue?["type"], "boolean")
        XCTAssertEqual(properties["yes"]?.objectValue?["type"], "boolean")
        XCTAssertEqual(properties["span"]?.objectValue?["enum"], ["this", "future", "all"])
    }

    func testSaveHasEveryPropertyOfBothCommands() throws {
        let event = Set(try tool("event_save").properties().keys)
        XCTAssertTrue(event.isSuperset(of: ["event_id", "title", "start", "end", "span", "occurrence", "add_alarms"]))
        XCTAssertEqual(event.count, 26)
        XCTAssertEqual(
            Set(try tool("reminder_save").properties().keys),
            ["reminder_id", "list", "title", "due", "priority", "notes", "completed"])
        XCTAssertEqual(Set(try tool("calendar_save").properties().keys), ["calendar_id", "title", "color"])
    }

    // MARK: - Wording

    func testDescriptions() throws {
        XCTAssertEqual(
            try tool("delete").tool.description,
            """
            Delete an event, a reminder, or a calendar with everything in it.

            Call it with `dry_run` first to see what would be deleted. Deleting a calendar also deletes every event \
            or reminder in it and can't be undone, so it is refused unless `yes` is given.
            """)
        XCTAssertEqual(
            try tool("event_save").tool.description,
            """
            Create a calendar event, or update the one `event_id` names.

            A new event needs `title`, `start` and `end`. An update changes only what you pass.
            """)
        XCTAssertEqual(
            try tool("reminder_save").tool.description,
            """
            Create a reminder, or update the one `reminder_id` names.

            A new reminder needs `list` and `title`. An update changes only what you pass.
            """)
        XCTAssertEqual(
            try tool("calendar_save").tool.description,
            """
            Create an event calendar, or update the calendar or reminder list `calendar_id` names.

            A new calendar needs `title`. An update changes only what you pass.
            """)
    }

    /// The schema can't require them, since an update needs none of them.
    func testDescriptionNamesWhatANewOneNeeds() throws {
        for save in Self.saves {
            let saved = try tool(save.tool)
            let description = try XCTUnwrap(saved.tool.description)
            let needed = try XCTUnwrap(saved.members.last).requiredProperties
            XCTAssertFalse(needed.isEmpty, save.tool)
            for property in needed {
                XCTAssertTrue(description.contains("`\(property)`"), "\(save.tool) doesn't name \(property)")
            }
        }
    }

    func testPropertyOfOnlySomeCommandsSaysWhich() throws {
        let expected: [String: [String: String]] = [
            "delete": [
                "yes": "Confirm the deletion. Required unless `dry_run` is given. Only for a calendar.",
                "occurrence": try XCTUnwrap(description("event_show", "occurrence")) + " Only for an event.",
                // Every kind takes it.
                "dry_run": "Show what would be deleted without deleting anything.",
            ],
            "event_save": [
                "add_alarms": "Alarms to add, keeping the existing ones (same format as `alarms`). An alarm already "
                    + "on the event isn't added twice. Only with `event_id`.",
                "span": "For a recurring event: this (just the occurrence), future (it and every later one), or all "
                    + "(the whole series). Default: this. Only with `event_id`.",
            ],
            "reminder_save": [
                "list": "The reminder list ID, alias or title. Only for a new reminder.",
                "completed": "Mark as completed (true/false). Only with `reminder_id`.",
            ],
        ]
        try assertDescriptions(expected)
        XCTAssertEqual(try description("event_save", "occurrence")?.hasSuffix(" Only with `event_id`."), true)
    }

    func testWordingWhereTheCommandsDiffer() throws {
        let dates = "local time (2026-02-01 or 2026-02-01T09:30) or a shorthand (today, fri, +2h)"
        let offsets =
            "comma-separated offsets before the start, in minutes or with a unit (10, 15m, 1.5h, 2d, 1w); "
            + "+30m is after it; 'none' for no alarms"
        let expected: [String: [String: String]] = [
            "delete": ["id": "The ID of what to delete."],
            "event_save": [
                "event_id": "The ID of the event to update. Leave it out to create a new event.",
                "title": "New title.", "notes": "New notes.", "url": "New URL.",
                "availability": "New availability.",
                "start": "New start date in \(dates).", "end": "New end date in \(dates).",
                "all_day": "Mark as all-day event (true/false).",
                "alarms": "Alarms relative to the start, replacing any existing ones: \(offsets).",
                "calendar": "Calendar ID, alias or title. A new event goes to the calendar Calendar.app uses for new "
                    + "events when none is named. An existing event is moved to it; a recurring series can only move "
                    + "as a whole: pass `span` all.",
            ],
            "reminder_save": [
                "reminder_id": "The ID of the reminder to update. Leave it out to create a new reminder.",
                "title": "New title.", "notes": "New notes.", "due": "New due date in \(dates).",
                "priority": "New priority (0=none, 1=high, 5=medium, 9=low).",
            ],
            "calendar_save": [
                "calendar_id": "The ID of the calendar or reminder list to update. Leave it out to create a new "
                    + "event calendar.",
                "title": "New title.", "color": "Color hex code (e.g. #FF0000).",
            ],
        ]
        try assertDescriptions(expected)

        // Nothing else differs: a new difference needs a look at which text the tool should have.
        for (name, texts) in expected {
            let merged = try tool(name)
            for (property, schema) in try merged.properties() {
                let said = Set(
                    try merged.members.compactMap { try $0.properties()[property]?.objectValue?["description"] })
                guard said.count > 1 else { continue }
                XCTAssertNotNil(texts[property], "\(name).\(property) differs: \(said), tool says \(schema)")
            }
        }
    }
}
