import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// `delete`: the command a call reaches, and that the call is still checked as that command's own tool would check it.
final class MCPMergedDeleteTests: MCPToolTestCase {
    // MARK: - delete: the command of the kind

    func testDeleteReachesTheCommandOfItsKind() throws {
        for kind in Self.kinds {
            try assertCommandLine(
                "delete", ["kind": .string(kind), "id": "ID"], [kind, "delete", "--format=json-sparse", "--", "ID"])
        }
        try assertCommandLine(
            "delete",
            ["id": "ID", "span": "all", "kind": "event", "dry_run": true, "occurrence": "2026-03-16T09:00"],
            [
                "event", "delete", "--occurrence=2026-03-16T09:00", "--span=all", "--dry-run", "--format=json-sparse",
                "--", "ID",
            ])

        let argv = try commandLine("delete", ["kind": "calendar", "id": "ID", "yes": true])
        XCTAssertEqual(argv, ["calendar", "delete", "--yes", "--format=json-sparse", "--", "ID"])
        let parsed = try XCTUnwrap(try Ekcli.parseAsRoot(argv) as? DeleteCalendar)
        XCTAssertEqual(parsed.calendarID, "ID")
        XCTAssertTrue(parsed.yes)
        XCTAssertFalse(parsed.dryRun)
    }

    /// Guessing the kind could delete something else than was meant.
    func testDeleteWithoutAKindItKnowsIsRefused() throws {
        let values: [Value?] = [nil, .null, "", "events", "Event", "all", .int(1), .bool(true), ["event"]]
        for value in values {
            var arguments: [String: Value] = ["id": "ID", "dry_run": true]
            arguments["kind"] = value
            try assertRefused("delete", arguments, naming: "kind", "event, reminder, calendar")
        }
    }

    func testDeleteNeedsAnID() throws {
        for kind in Self.kinds {
            try assertRefused("delete", ["kind": .string(kind)], naming: "id")
            try assertRefused("delete", ["kind": .string(kind), "id": .null], naming: "id")
            // The names the commands have for it are not properties of the tool.
            try assertRefused("delete", ["kind": .string(kind), "id": "ID", "\(kind)_id": "ID"], naming: "\(kind)_id")
        }
    }

    /// Dropping the property instead would delete a calendar without the `span` its caller thought applied.
    func testDeleteRefusesAPropertyItsKindDoesNotTake() throws {
        for (kind, which) in ["reminder": "for a reminder", "calendar": "for a calendar"] {
            for property in ["span", "occurrence"] {
                try assertRefused(
                    "delete", ["kind": .string(kind), "id": "ID", property: "all"], naming: property, which)
            }
        }
    }

    // MARK: - delete: the flags that guard it

    /// A `dry_run` that was meant but not understood would delete for real.
    func testMisspelledDryRunIsRefusedForEveryKind() throws {
        for kind in Self.kinds {
            for name in ["dryrun", "dry-run", "dryRun", "DRY_RUN", "preview"] {
                try assertRefused("delete", ["kind": .string(kind), "id": "ID", name: true], naming: name)
            }
        }
    }

    func testDeleteFlagsTakeOnlyABoolean() throws {
        for kind in Self.kinds {
            for flag in ["dry_run", "yes"] {
                func call(_ value: Value) -> [String: Value] { ["kind": .string(kind), "id": "ID", flag: value] }

                try assertRefused("delete", call("true"), naming: flag)
                try assertRefused("delete", call(.int(1)), naming: flag)

                let unset = [kind, "delete", "--format=json-sparse", "--", "ID"]
                try assertCommandLine("delete", call(.null), unset)
                try assertCommandLine("delete", call(false), unset)

                let option = flag == "yes" ? "--yes" : "--dry-run"
                try assertCommandLine(
                    "delete", call(true), [kind, "delete", option, "--format=json-sparse", "--", "ID"])
            }
        }
    }

    func testAnIDThatLooksLikeAFlagConfirmsNothing() throws {
        for kind in Self.kinds {
            for id in ["--yes", "-y", "--dry-run"] {
                let argv = try commandLine("delete", ["kind": .string(kind), "id": .string(id)])
                XCTAssertEqual(argv, [kind, "delete", "--format=json-sparse", "--", id])
                let parsed: (id: String, flags: [Bool])
                switch try Ekcli.parseAsRoot(argv) {
                case let command as DeleteEvent: parsed = (command.eventID, [command.yes, command.dryRun])
                case let command as DeleteReminder: parsed = (command.reminderID, [command.yes, command.dryRun])
                case let command as DeleteCalendar: parsed = (command.calendarID, [command.yes, command.dryRun])
                case let command: return XCTFail("\(argv) is parsed as \(command)")
                }
                XCTAssertEqual(parsed.id, id)
                XCTAssertEqual(parsed.flags, [false, false], "\(argv)")
            }
        }
    }

    func testNullPropertyOfAnotherKindIsLeftOut() throws {
        try assertCommandLine(
            "delete", ["kind": "reminder", "id": "ID", "span": .null, "occurrence": .null, "yes": .null],
            ["reminder", "delete", "--format=json-sparse", "--", "ID"])
        try assertCommandLine(
            "delete", ["kind": "calendar", "id": "ID", "span": .null, "dry_run": .null],
            ["calendar", "delete", "--format=json-sparse", "--", "ID"])
        // A name no kind has is a slip, null or not: it may be a misspelled `dry_run`.
        for kind in Self.kinds {
            try assertRefused("delete", ["kind": .string(kind), "id": "ID", "dryrun": .null], naming: "dryrun")
        }
    }
}
