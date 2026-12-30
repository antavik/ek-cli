import MCP
import XCTest

@testable import ekcli

/// How one argument of the help dump becomes a property. Cases the real commands lack are in dumps written by hand.
final class MCPToolDefinitionTests: MCPToolTestCase {
    // MARK: - Arguments that can't be a property

    /// A property holds one value; the rest would be lost without a word.
    func testRepeatingArgumentIsRefused() {
        assertNoTools(option("agent", isRepeating: true), naming: "agent")
        XCTAssertNoThrow(try tools(option("agent")))
    }

    func testTwoArgumentsWithOnePropertyNameAreRefused() {
        assertNoTools(option("dry-run"), option("dry_run"), naming: "dry_run")
        let positional = #"{"kind": "positional", "valueName": "event-id", \#(Self.shown)}"#
        assertNoTools(option("event-id"), positional, naming: "event_id")
    }

    // MARK: - Defaults

    func testDefaultIsAddedToTheDescription() throws {
        XCTAssertEqual(
            try description("free", "duration"), "Minimum length of a usable slot, in minutes. Default: 30.")
        XCTAssertEqual(
            try description(option("size", help: "How big.", defaultValue: "3")), "How big. Default: 3.")
    }

    func testDefaultIsNotRepeatedWhenTheHelpNamesIt() throws {
        for help in ["How big. Defaults to three.", "How big (default: 3)."] {
            XCTAssertEqual(try description(option("size", help: help, defaultValue: "3")), help)
        }
    }

    /// The help dump gives `--geocode` the default "--no-geocode", which isn't a property of the tool.
    func testFlagNeverShowsADefault() throws {
        XCTAssertFalse(try XCTUnwrap(description("event_save", "geocode")).contains("Default:"))
        XCTAssertEqual(
            try description(option("size", kind: "flag", help: "Go big.", defaultValue: "--no-size")), "Go big.")
    }

    // MARK: - Required

    func testRequiredIsLeftOutWhenNothingIsRequired() throws {
        let tools = try commandTools()
        let next = try XCTUnwrap(tools.first { $0.tool.name == "next" })
        XCTAssertNil(try XCTUnwrap(next.tool.inputSchema.objectValue)["required"])
        // A model that must name calendars lists them first, then copies every ID.
        let free = try XCTUnwrap(tools.first { $0.tool.name == "free" })
        XCTAssertEqual(free.requiredProperties, [])

        let set = try XCTUnwrap(tools.first { $0.tool.name == "alias_set" })
        XCTAssertEqual(set.requiredProperties, ["name", "id"])
    }

    // MARK: - Instructions

    func testInstructionsAreShortAndAskForAPreview() {
        XCTAssertLessThan(CommandTool.instructions.count, 4096)
        XCTAssertTrue(CommandTool.instructions.contains("dry_run"))
        XCTAssertTrue(CommandTool.instructions.contains("`now`"))
        // An error or a warning of a command may name a command that has no tool of its own.
        XCTAssertTrue(CommandTool.instructions.contains("`event update` mean `event_save`"))
        // The model must not take the line in the notes for its own to write.
        XCTAssertTrue(CommandTool.instructions.contains("`By agent <UTC time>`"))
    }

    // MARK: - Helpers

    private static let shown = #""shouldDisplay": true, "isOptional": true, "isRepeating": false"#

    /// One option or flag as the help dump writes it.
    private func option(
        _ name: String, kind: String = "option", help: String = "Help.", defaultValue: String? = nil,
        isRepeating: Bool = false
    ) -> String {
        let defaultField = defaultValue.map { #", "defaultValue": "\#($0)""# } ?? ""
        return #"""
            {"kind": "\#(kind)", "names": [{"kind": "long", "name": "\#(name)"}], "abstract": "\#(help)",
             "shouldDisplay": true, "isOptional": true, "isRepeating": \#(isRepeating)\#(defaultField)}
            """#
    }

    /// The tools of a program with one command, `demo`, that has `arguments`.
    private func tools(_ arguments: String...) throws -> [CommandTool] {
        try tools(arguments)
    }

    private func tools(_ arguments: [String]) throws -> [CommandTool] {
        try CommandTool.all(
            dumpHelp: #"""
                {"serializationVersion": 0, "command": {"commandName": "ek-cli", "subcommands": [
                 {"commandName": "demo", "abstract": "A demo.", "arguments": [\#(arguments.joined(separator: ","))]}]}}
                """#)
    }

    /// Checks for the name too: a dump that can't be decoded also throws.
    private func assertNoTools(
        _ arguments: String..., naming property: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try tools(arguments), file: file, line: line) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("demo: ") && error.localizedDescription.contains(property),
                "not named in: \(error)", file: file, line: line)
        }
    }

    /// The description of the only property of `demo`.
    private func description(_ argument: String) throws -> String? {
        let properties = try XCTUnwrap(tools(argument).first).properties()
        return properties.values.first?.objectValue?["description"]?.stringValue
    }
}

/// A flag with a `--no-` twin is one boolean whose false passes nothing.
final class MCPToolInvertedFlagTests: XCTestCase {
    private func dump(defaultValue: String) -> String {
        func flag(_ name: String) -> String {
            """
            {"kind": "flag", "shouldDisplay": true, "isOptional": true, "isRepeating": false,
             "names": [{"kind": "long", "name": "\(name)"}], "defaultValue": "\(defaultValue)"}
            """
        }
        return """
            {"serializationVersion": 0, "command": {"commandName": "ek-cli", "subcommands": [
              {"commandName": "sync", "arguments": [\(flag("push")), \(flag("no-push"))]}]}}
            """
    }

    func testFlagThatIsOffByDefaultKeepsOneProperty() throws {
        let tool = try XCTUnwrap(CommandTool.all(dumpHelp: dump(defaultValue: "--no-push")).first)
        XCTAssertEqual(try tool.commandLine(["push": true]), ["sync", "--push", "--format=json-sparse", "--"])
        XCTAssertEqual(try tool.commandLine(["push": false]), ["sync", "--format=json-sparse", "--"])
        XCTAssertThrowsError(try tool.commandLine(["no_push": true]))
    }

    /// False could not turn it off, so the tool would do the opposite of what it was told.
    func testFlagThatIsOnByDefaultIsRefused() {
        XCTAssertThrowsError(try CommandTool.all(dumpHelp: dump(defaultValue: "--push")))
    }
}
