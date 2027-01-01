import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// The tools of the real command tree. Building them only reads the parser's description of the commands.
func commandTools() throws -> [CommandTool] {
    try CommandTool.all(dumpHelp: Ekcli._dumpHelp())
}

extension CommandTool {
    /// Property name -> schema. Without the object a tool fails instead of passing every per-property check vacuously.
    func properties() throws -> [String: Value] {
        try XCTUnwrap(
            tool.inputSchema.objectValue?["properties"]?.objectValue, "\(tool.name): inputSchema has no properties")
    }

    var requiredProperties: [String] {
        (tool.inputSchema.objectValue?["required"]?.arrayValue ?? []).compactMap(\.stringValue)
    }
}

/// Which tools the command tree gives, what they say about themselves, and that the parser accepts every property they
/// declare. Command lines are only parsed here; running one would read real Calendar data.
final class MCPToolsTests: XCTestCase {
    // MARK: - Tools

    /// Commands sharing a tool, each by its name as a tool of its own. Written out, not read from `CommandTool.merges`.
    private static let sharedTools = [
        "event_add": "event_save", "event_update": "event_save",
        "reminder_add": "reminder_save", "reminder_update": "reminder_save",
        "calendar_add": "calendar_save", "calendar_update": "calendar_save",
        "event_delete": "delete", "reminder_delete": "delete", "calendar_delete": "delete",
    ]

    func testEveryCommandExceptSetupServerAndShortcutsHasATool() throws {
        let expected = Set(exposedCommands().map { Self.sharedTools[$0.name] ?? $0.name })
        let actual = try commandTools().map(\.tool.name)
        XCTAssertEqual(actual.sorted(), expected.sorted())
        XCTAssertEqual(actual.count, 14)
        // And no command is reached by two tools.
        let reached = try commandTools().flatMap { $0.members.isEmpty ? [$0.path] : $0.members.map(\.path) }
        XCTAssertEqual(reached.map { $0.joined(separator: "_") }.sorted(), exposedCommands().map(\.name).sorted())
    }

    /// Setup changes the user's agents and clients, which no client may ask for. Checked by name, so a renamed setup
    /// command that slips past the filter is named here.
    func testNoToolSetsEkcliUp() throws {
        let names = try commandTools().map(\.tool.name)
        XCTAssertFalse(names.isEmpty, "no tools; the check would pass vacuously")
        let setup = names.filter {
            ["install", "uninstall", "init"].contains($0) || $0.hasPrefix("install_")
                || $0.hasPrefix("uninstall_") || $0.hasPrefix("mcp_")
        }
        XCTAssertEqual(setup, [])
    }

    /// Not derived from the verbs: a client may run a read-only tool without asking, so a new name is a decision.
    func testExactlyTheReadingToolsAreMarkedReadOnly() throws {
        let readOnly: Set = [
            "event_list", "event_show", "reminder_list", "reminder_show", "calendar_list", "alias_list",
            "next", "free",
        ]
        for tool in try commandTools() {
            XCTAssertEqual(
                tool.tool.annotations.readOnlyHint, readOnly.contains(tool.tool.name) ? true : nil,
                "\(tool.tool.name): readOnlyHint")
        }
    }

    // MARK: - Schemas

    func testPropertyNamesAreSnakeCaseAndLeaveOutWhatIsNotExposed() throws {
        let hidden: Set = ["format", "time_format", "help", "version", "no_geocode", "agent_stamp"]
        for tool in try commandTools() {
            for name in try tool.properties().keys {
                XCTAssertFalse(hidden.contains(name), "\(tool.tool.name).\(name) should not be exposed")
                XCTAssertNotNil(
                    name.range(of: "^[a-z][a-z0-9_]*$", options: .regularExpression),
                    "\(tool.tool.name).\(name) is not a snake_case name")
            }
        }
    }

    func testSchemasUseOnlyTheAgreedKeywords() throws {
        for tool in try commandTools() {
            let name = tool.tool.name
            let schema = try XCTUnwrap(tool.tool.inputSchema.objectValue, "\(name): inputSchema is not an object")
            XCTAssertEqual(schema["type"], "object", "\(name): inputSchema type")
            XCTAssertEqual(
                Set(schema.keys).subtracting(["type", "properties", "required"]), [], "\(name): extra schema keywords")
            for (property, value) in try tool.properties() {
                let keywords = try XCTUnwrap(value.objectValue, "\(name).\(property): schema is not an object")
                XCTAssertEqual(
                    Set(keywords.keys).subtracting(["type", "description", "enum"]), [],
                    "\(name).\(property): extra keywords")
                XCTAssertTrue(
                    ["string", "boolean", "integer"].contains(keywords["type"]),
                    "\(name).\(property): type is \(String(describing: keywords["type"]))")
            }
        }
    }

    /// What the round trip below can't tell: whole numbers the command takes as text and checks itself, so "x" parses.
    func testWholeNumbersTheCommandReadsAsTextAreIntegers() throws {
        func type(_ tool: String, _ property: String) throws -> Value? {
            try XCTUnwrap(commandTools().first { $0.tool.name == tool }).properties()[property]?.objectValue?["type"]
        }
        for (tool, property) in [
            ("reminder_save", "priority"), ("event_save", "travel_time"), ("event_save", "recurrence_interval"),
            ("event_save", "recurrence_end_count"),
        ] {
            XCTAssertEqual(try type(tool, property), "integer", "\(tool).\(property)")
        }
        // A choice of false, true or all, which a boolean could not make.
        XCTAssertEqual(try type("reminder_list", "completed"), "string")

        // A name that no tool has any more would type nothing.
        let properties = Set(try commandTools().flatMap { try $0.properties().keys })
        let typed = CommandTool.integerProperties.union(CommandTool.booleanProperties)
        XCTAssertEqual(typed.subtracting(properties), [])
    }

    // MARK: - Descriptions

    func testDescriptionsStopBeforeTheExamples() throws {
        var descriptions: [String: String] = [:]
        for tool in try commandTools() {
            let description = try XCTUnwrap(tool.tool.description, "\(tool.tool.name): no description")
            XCTAssertFalse(
                description.components(separatedBy: "\n").contains { $0.hasPrefix("Examples:") },
                "\(tool.tool.name): the description still has its examples:\n\(description)")
            descriptions[tool.tool.name] = description
        }
        // A command that has examples keeps the text above them.
        XCTAssertEqual(
            descriptions["free"],
            """
            Find open time slots in your calendars.

            Reports the gaps between your commitments, in chronological order. An event blocks its time unless it is \
            marked free, cancelled, an invitation you declined, or an all-day event of a calendar without a free/busy \
            setting, such as holidays.
            """)
    }

    // MARK: - Round trip

    /// Samples for one tool's property, where its name alone doesn't decide.
    private static let samplesByToolAndProperty: [String: Value] = [
        // Slots have no `id`.
        "free.fields": "weekday"
    ]

    /// Samples for a property that is the same in every tool that has it.
    private static let samplesByProperty: [String: Value] = [
        // Lists with a vocabulary of their own; `notes` is a detail of events and reminders alike.
        "include": "notes",
        "fields": "id",
    ]

    /// Properties the parser refuses on their own.
    private static let companions: [String: String] = [
        "geocode": "location"  // there is no address to look up without one
    ]

    /// The parser also runs `validate()` here, so a sample it refuses fails too. Samples have the schema's type: an
    /// `Int` or `Bool` option typed as text gets "x", which the parser refuses. A tool standing for several commands
    /// is tried for each through the tool itself, so the call must also reach the right one.
    func testParserAcceptsEveryPropertyOfEveryTool() throws {
        let types = Dictionary(uniqueKeysWithValues: exposedCommands().map { ($0.name, String(describing: $0.type)) })
        for tool in try commandTools() {
            for command in tool.members.isEmpty ? [tool] : tool.members {
                let name = command.path.joined(separator: "_")
                // `delete` is told its kind; a save is told by the ID, which only an update requires.
                let selecting: [String: Value] = tool.tool.name == "delete" ? ["kind": .string(command.path[0])] : [:]
                let properties = try command.properties()
                let required = command.requiredProperties
                // nil is the call with nothing but the required properties.
                for property in [nil] + properties.keys.sorted().map(Optional.some) {
                    let label = "\(tool.tool.name): \(name).\(property ?? "(required only)")"
                    let companion = property.flatMap { Self.companions[$0] }
                    let names = Set(required + [property, companion].compactMap { $0 })
                    let samples = names.map { ($0, sample(tool: name, property: $0, schema: properties[$0])) }
                    let arguments = selecting.merging(Dictionary(uniqueKeysWithValues: samples)) { $1 }
                    do {
                        let argv = try tool.commandLine(arguments)
                        let parsed = try Ekcli.parseAsRoot(argv)
                        XCTAssertEqual(String(describing: type(of: parsed)), types[name], "\(label): \(argv)")
                        if let property, !required.contains(property) {
                            // Accepted because it was left out would prove nothing.
                            let option = "--" + property.replacingOccurrences(of: "_", with: "-")
                            let passed = argv.contains { $0 == option || $0.hasPrefix("\(option)=") }
                            XCTAssertTrue(passed, "\(label): no \(option) in \(argv)")
                        }
                    } catch {
                        XCTFail("\(label) with \(arguments): \(Ekcli.message(for: error))")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    /// The commands that become tools, each by its name as a tool of its own. From the command tree, not the parser's
    /// description that `CommandTool` reads. The shortcuts are written out: taking a tool from a client is a decision.
    private func exposedCommands() -> [(name: String, type: ParsableCommand.Type)] {
        leafCommands(under: Ekcli.self).compactMap { command in
            let words = command.path.components(separatedBy: " ")
            guard !["install", "uninstall", "mcp"].contains(words[0]) else { return nil }
            guard !["today", "tomorrow", "reminder complete"].contains(command.path) else { return nil }
            return (name: words.joined(separator: "_"), type: command.type)
        }
    }

    private func sample(tool: String, property: String, schema: Value?) -> Value {
        if let pinned = Self.samplesByToolAndProperty["\(tool).\(property)"] { return pinned }
        if let first = schema?.objectValue?["enum"]?.arrayValue?.first { return first }
        if schema?.objectValue?["type"] == "boolean" { return true }
        if schema?.objectValue?["type"] == "integer" { return 1 }
        return Self.samplesByProperty[property] ?? "x"
    }
}
