import ArgumentParser
import MCP
import XCTest

@testable import ekcli

/// What the tests of the tools share. Nothing here runs a command.
class MCPToolTestCase: XCTestCase {
    static let newEvent: [String: Value] = ["title": "t", "start": "s", "end": "e"]
    static let kinds = ["event", "reminder", "calendar"]
    static let saves = [
        (tool: "event_save", id: "event_id", noun: "event"),
        (tool: "reminder_save", id: "reminder_id", noun: "reminder"),
        (tool: "calendar_save", id: "calendar_id", noun: "calendar"),
    ]

    func tool(_ name: String) throws -> CommandTool {
        try XCTUnwrap(commandTools().first { $0.tool.name == name }, "no tool \(name)")
    }

    func commandLine(_ name: String, _ arguments: [String: Value]) throws -> [String] {
        try tool(name).commandLine(arguments)
    }

    func description(_ tool: String, _ property: String) throws -> String? {
        try self.tool(tool).properties()[property]?.objectValue?["description"]?.stringValue
    }

    func assertDescriptions(
        _ expected: [String: [String: String]], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for (tool, texts) in expected {
            for (property, text) in texts {
                XCTAssertEqual(try description(tool, property), text, "\(tool).\(property)", file: file, line: line)
            }
        }
    }

    func assertCommandLine(
        _ name: String, _ arguments: [String: Value], _ expected: [String], file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(try commandLine(name, arguments), expected, "\(name) \(arguments)", file: file, line: line)
    }

    /// Refused before anything could run, with a message that has every one of `words`.
    func assertRefused(
        _ name: String, _ arguments: [String: Value], naming words: String..., file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let tool = try tool(name)
        XCTAssertThrowsError(try tool.commandLine(arguments), "\(name) \(arguments)", file: file, line: line) { error in
            let message = (error as? ToolArgumentError)?.message
            XCTAssertNotNil(message, "not a ToolArgumentError: \(error)", file: file, line: line)
            for word in words {
                XCTAssertTrue(
                    message?.contains(word) == true, "no \"\(word)\" in: \(message ?? "")", file: file, line: line)
            }
        }
    }
}
