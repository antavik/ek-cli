import ArgumentParser
import MCP
import XCTest

@testable import ekcli
@testable import ekcliCore

/// The line an agent's change leaves in the notes, which `ek-cli mcp` asks for in every call that can write notes.
final class AgentStampTests: MCPToolTestCase {
    // MARK: - The line

    func testLineIsTheTimeInUTCToTheSecond() {
        XCTAssertEqual(AgentStamp(at: Date(timeIntervalSince1970: 0)).line, "By agent 1970-01-01T00:00:00Z")
        XCTAssertEqual(
            AgentStamp(at: Date(timeIntervalSince1970: 1_798_243_199.9)).line, "By agent 2026-12-25T23:59:59Z")
    }

    func testNotesEndWithTheLineAndKeepWhatTheCallLeftAlone() {
        let stamp = AgentStamp(at: Date(timeIntervalSince1970: 0))
        let line = stamp.line
        func notes(_ new: String?, over current: String?, _ stamp: AgentStamp?) -> String? {
            AgentStamp.notes(new: new, current: current, stamp: stamp)
        }
        // Typed at the command line: the notes as passed, without the line.
        XCTAssertNil(notes(nil, over: "a", nil))
        XCTAssertEqual(notes("x", over: "a", nil), "x")
        XCTAssertEqual(notes("", over: "a", nil), "")
        // A call that passes no notes must not cost the ones that are there.
        XCTAssertEqual(notes(nil, over: "a", stamp), "a\n\(line)")
        XCTAssertEqual(notes("x", over: "a", stamp), "x\n\(line)")
        // No line break where there is nothing before the line.
        XCTAssertEqual(notes(nil, over: nil, stamp), line)
        XCTAssertEqual(notes(nil, over: "", stamp), line)
        XCTAssertEqual(notes("", over: "a", stamp), line)
        // A second change keeps the line of the first.
        XCTAssertEqual(
            notes(nil, over: "a\nBy agent 1969-12-31T00:00:00Z", stamp), "a\nBy agent 1969-12-31T00:00:00Z\n\(line)")
    }

    // MARK: - The command line

    func testTheFlagAsksForTheLine() throws {
        let served = try commandLine("event_save", Self.newEvent)
        XCTAssertNotNil(try XCTUnwrap(try Ekcli.parseAsRoot(served) as? AddEvent).agent.stamp)
        let typed = served.filter { $0 != "--agent-stamp" }
        XCTAssertNil(try XCTUnwrap(try Ekcli.parseAsRoot(typed) as? AddEvent).agent.stamp)
    }

    /// A command that takes notes and not the flag would let an agent write them unmarked. Read from the tools, so a
    /// new command is covered. Also a call that passes no notes asks: the change is an agent's all the same.
    func testExactlyTheCallsThatCanWriteNotesAskForTheLine() throws {
        var asking: [String] = []
        for command in try commandTools().flatMap({ $0.members.isEmpty ? [$0] : $0.members }) {
            let required = Dictionary(uniqueKeysWithValues: command.requiredProperties.map { ($0, Value.string("x")) })
            let asks = try command.commandLine(required).contains("--agent-stamp")
            XCTAssertEqual(asks, try command.properties()["notes"] != nil, command.tool.name)
            if asks { asking.append(command.tool.name) }
        }
        XCTAssertEqual(asking.sorted(), ["event_add", "event_update", "reminder_add", "reminder_update"])
    }
}
