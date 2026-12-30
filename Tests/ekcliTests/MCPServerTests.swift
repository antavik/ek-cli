import Foundation
import XCTest

@testable import ekcli
@testable import ekcliCore

/// `ek-cli mcp` as a client sees it, and how a command's output becomes the text of a tool result.
final class MCPServerTests: XCTestCase {
    // MARK: - Session

    /// Of the two calls that start a command, one uses a date `event list` rejects before it asks for Calendar
    /// access, and the other lists the aliases of an empty home. So this reads no Calendar data.
    func testASessionOverStandardInputAndOutput() throws {
        let session = try MCPSession(home: temporaryHome())
        defer { session.stop() }

        try initialize(session)
        try session.send("notifications/initialized")
        try session.send("tools/list", id: 2, params: [:])
        let badProperty: [String: Any] = ["bogus": 1, "from": "не дата"]
        try session.send("tools/call", id: 3, params: ["name": "event_list", "arguments": badProperty])
        try session.send("tools/call", id: 4, params: ["name": "event_list", "arguments": ["from": "не дата"]])
        try session.send("tools/call", id: 5, params: ["name": "alias_list", "arguments": [String: Any]()])
        try session.send("tools/call", id: 6, params: ["name": "now", "arguments": [String: Any]()])
        try session.send("tools/call", id: 7, params: ["name": "now", "arguments": ["calendar": "work"]])
        try session.send("tools/call", id: 8, params: ["name": "event_show", "arguments": ["event_id": "qkzmpw"]])
        checkTools(try session.result(of: 2, "tools/list"))

        let refused = try session.result(of: 3, "tools/call with an unknown property")
        XCTAssertEqual(refused["isError"] as? Bool, true)
        let refusal = try text(of: refused)
        XCTAssertTrue(refusal.contains("bogus"), "doesn't name the property: \(refusal)")

        let failed = try session.result(of: 4, "tools/call with a bad date")
        XCTAssertEqual(failed["isError"] as? Bool, true)
        try checkDateError(try text(of: failed))

        let succeeded = try session.result(of: 5, "tools/call that succeeds")
        XCTAssertNotEqual(succeeded["isError"] as? Bool, true, "\(succeeded)")
        let listed = try JSONSerialization.jsonObject(with: Data(try text(of: succeeded).utf8)) as? [String: Any]
        XCTAssertEqual(listed?["count"] as? Int, 0, "the home of this test has no alias: \(succeeded)")

        let clock = try session.result(of: 6, "tools/call of now")
        XCTAssertNotEqual(clock["isError"] as? Bool, true, "\(clock)")
        let now = try JSONSerialization.jsonObject(with: Data(try text(of: clock).utf8)) as? [String: String]
        XCTAssertEqual(now.map { Set($0.keys) }, ["status", "now", "weekday", "timeZone"])
        // The day this test runs, a minute's slack either side of midnight aside.
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let days = [Date().addingTimeInterval(-60), Date()].map { day.string(from: $0) }
        XCTAssertTrue(days.contains(String((now?["now"] ?? "").prefix(10))), "\(now ?? [:]) is not one of \(days)")

        let mistaken = try session.result(of: 7, "tools/call of now with a property")
        XCTAssertEqual(mistaken["isError"] as? Bool, true)
        XCTAssertEqual(try text(of: mistaken), "`now` takes no properties.")

        // A handle of an earlier run: refused here, before any command starts.
        let stale = try session.result(of: 8, "tools/call with a handle the server never showed")
        XCTAssertEqual(stale["isError"] as? Bool, true)
        XCTAssertEqual(
            try text(of: stale), "No event is known as qkzmpw. Call `event_list` and use an `id` from its answer.")

        XCTAssertEqual(try session.finish(), 0, "exit status after stdin was closed")
        XCTAssertEqual(session.strayOutput, [], "only protocol messages belong on stdout")
    }

    /// Returns once the server has answered, which it does as the program it is going to stay.
    private func initialize(_ session: MCPSession) throws {
        let client: [String: Any] = ["name": "ek-cli-tests", "version": "1"]
        try session.send(
            "initialize", id: 1,
            params: ["protocolVersion": "2025-11-25", "capabilities": [String: Any](), "clientInfo": client])
        checkInitialize(try session.result(of: 1, "initialize"))
    }

    private func checkInitialize(_ result: [String: Any]) {
        let server = result["serverInfo"] as? [String: Any]
        XCTAssertEqual(server?["name"] as? String, "ek-cli")
        XCTAssertFalse((result["instructions"] as? String ?? "").isEmpty, "no instructions")
        let capabilities = result["capabilities"] as? [String: Any]
        XCTAssertNotNil(capabilities?["tools"], "no tools capability: \(result)")
    }

    private func checkTools(_ result: [String: Any]) {
        let tools = result["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(tools.count, 15)
        XCTAssertEqual(tools.first?["name"] as? String, "now", "a model needs the date before any other tool")
        func tool(_ name: String) -> [String: Any]? {
            tools.first { $0["name"] as? String == name }
        }
        let schema = tool("delete")?["inputSchema"] as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        let yes = properties?["yes"] as? [String: Any]
        XCTAssertEqual(yes?["type"] as? String, "boolean", "delete.yes")
        XCTAssertEqual(Set(schema?["required"] as? [String] ?? []), ["kind", "id"], "delete: required")
        let annotations = tool("event_list")?["annotations"] as? [String: Any]
        XCTAssertEqual(annotations?["readOnlyHint"] as? Bool, true, "event_list.readOnlyHint")
    }

    private func checkDateError(_ text: String) throws {
        XCTAssertFalse(text.contains("\n"), "not on one line: \(text)")
        XCTAssertTrue(text.hasPrefix("{\""), "not compact: \(text)")
        XCTAssertTrue(text.contains("не дата"), "the rejected date is missing or escaped: \(text)")
        let payload = try XCTUnwrap(
            try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "not a JSON object: \(text)")
        XCTAssertEqual(payload["status"] as? String, "error")
        let message = payload["error"] as? String ?? ""
        XCTAssertTrue(message.contains("--from"), "not the error about --from: \(text)")
    }

    private func text(of result: [String: Any]) throws -> String {
        let content = try XCTUnwrap(result["content"] as? [[String: Any]], "no content: \(result)")
        XCTAssertEqual(content.map { $0["type"] as? String }, ["text"])
        return try XCTUnwrap(content.first?["text"] as? String, "no text: \(result)")
    }

    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    // MARK: - Live

    /// The one test here that changes Calendar, in a calendar of its own that it removes again: see `LiveStore`.
    /// Only the server shows that the line an agent's change leaves in the notes reaches the store.
    func testLiveAnEventSavedThroughAToolCarriesTheAgentStamp() throws {
        try XCTSkipUnless(LiveStore.isEnabled, "needs EK_CLI_LIVE_TESTS=1: it writes to Calendar")
        try LiveStore.requireReady()
        try LiveStore.withScratch(.event) { calendar in
            let session = try MCPSession(home: nil)
            defer { session.stop() }
            try initialize(session)
            try session.send("notifications/initialized")

            let event: [String: Any] = [
                "calendar": calendar, "title": "ek-cli-test from an agent", "notes": "Agenda",
                "start": LiveDates.argument(LiveDates.monday(at: 10)),
                "end": LiveDates.argument(LiveDates.monday(at: 11)),
            ]
            try session.send("tools/call", id: 2, params: ["name": "event_save", "arguments": event])
            let saved = try session.result(of: 2, "event_save")
            XCTAssertNotEqual(saved["isError"] as? Bool, true, "\(saved)")

            let stored = try LiveStore.events(in: calendar)
            XCTAssertEqual(stored.map(\.title), ["ek-cli-test from an agent"])
            let notes = stored.first?.notes ?? ""
            let stamped = #"^Agenda\nBy agent \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$"#
            XCTAssertNotNil(notes.range(of: stamped, options: .regularExpression), "notes: \(notes)")
        }
    }

    // MARK: - Privacy responsibility

    /// No tool may be called here: ek-cli would ask for Calendar access in its own name, on the developer's screen.
    func testADisclaimedServerIsResponsibleForItself() throws {
        let session = try MCPSession(home: temporaryHome(), arguments: ["mcp", "--disclaim"])
        defer { session.stop() }
        try initialize(session)

        let server = session.processIdentifier
        XCTAssertEqual(
            try responsibleProcess(for: server), server, "macOS holds another process responsible for the server")
    }

    /// Shows that the test above sees the effect of `--disclaim`, and not something that is true of every server.
    func testAServerInheritsTheResponsibleProcessByDefault() throws {
        let inherited = try responsibleProcess(for: getpid())
        XCTAssertGreaterThan(inherited, 0, "macOS names no process responsible for the tests")

        let session = try MCPSession(home: temporaryHome())
        defer { session.stop() }
        try initialize(session)

        XCTAssertEqual(
            try responsibleProcess(for: session.processIdentifier), inherited,
            "the server doesn't share the responsible process of the tests that started it")
    }

    /// The path must not exist: a restart that works replaces the tests.
    func testARestartThatFailsReturnsTheReason() throws {
        let missing = try temporaryHome().appendingPathComponent("no-such-program").path
        let reason = MCPCommand.restartAsOwnProgram(executable: missing)
        let cause = String(cString: strerror(ENOENT))
        XCTAssertTrue(reason.contains(cause), "the reason is not \"\(cause)\": \"\(reason)\"")
    }

    /// The process whose name and permissions macOS uses for the privacy requests of `process`. Only a private
    /// function tells. A macOS without it fails the test, because `--disclaim` relies on its counterpart.
    private func responsibleProcess(for process: pid_t) throws -> pid_t {
        // RTLD_DEFAULT, a macro that Swift doesn't import.
        let everyLibrary = UnsafeMutableRawPointer(bitPattern: -2)
        let name = "responsibility_get_pid_responsible_for_pid"
        let symbol = try XCTUnwrap(dlsym(everyLibrary, name), "this macOS has no \(name)")
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)(process)
    }

    // MARK: - Result text

    func testStdoutIsTheTextWithoutItsLastNewlineAndStderrIsIgnored() {
        let json = #"{"id":"CAL:UID/RID=953161200","title":"Обед / lunch"}"#
        for (status, isError) in [(Int32(0), false), (1, true)] {
            checkResultText(status: status, stdout: json + "\n", stderr: "a warning\n", gives: json, isError: isError)
        }
        // Only the one newline that ends the output is the command's own.
        checkResultText(status: 0, stdout: "\n", gives: "", isError: false)
        checkResultText(status: 0, stdout: " a\r\n\n", gives: " a\r\n", isError: false)
        checkResultText(status: 0, stdout: "{\"cut\":", gives: "{\"cut\":", isError: false)
    }

    /// The usage and the pointer to `--help` are for a terminal. Only a line
    /// that starts with `Usage:` begins them, not the word inside the message.
    func testWithoutStdoutTheTextIsTheErrorWithoutItsUsage() {
        let usage = "Usage: ek-cli event list [--from <from>]\n  See 'ek-cli event list --help' for more information.\n"
        let unknownOption = "Error: Unknown option '--x'"
        for (status, isError) in [(Int32(0), false), (64, true)] {
            checkResultText(
                status: status, stderr: "\(unknownOption)\n\(usage)", gives: unknownOption, isError: isError)
        }

        let severalLines = "Error: bad value\nHint. Usage: see below"
        checkResultText(status: 64, stderr: "\n\(severalLines)\n\n\(usage)", gives: severalLines, isError: true)
        checkResultText(status: 1, stderr: "  no usage here \n", gives: "no usage here", isError: true)
    }

    func testACommandThatPrintedNothingIsReportedWithItsStatus() {
        checkResultText(status: 3, gives: "ek-cli exited with status 3 and printed nothing.", isError: true)
    }

    func testACommandThatDidNotStartIsAnError() {
        let result = MCPCommand.resultText(nil)
        XCTAssertEqual(result.text, "ek-cli could not be started.")
        XCTAssertTrue(result.isError)
    }

    private func checkResultText(
        status: Int32, stdout: String = "", stderr: String = "", gives text: String, isError: Bool,
        line: UInt = #line
    ) {
        let result = MCPCommand.resultText(
            ProcessResult(status: status, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8)))
        XCTAssertEqual(result.text, text, "status \(status)", line: line)
        XCTAssertEqual(result.isError, isError, "isError for status \(status)", line: line)
    }
}
