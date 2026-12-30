import MCP
import XCTest

@testable import ekcli

/// The short names a model gets for event and reminder IDs, and how calls and answers are translated between the two.
final class MCPHandlesTests: MCPToolTestCase {
    private static let series = "0F8A2C1E-7B3D-4E5F-9A6B-1C2D3E4F5A6B:7E1D9C3B-5A4F-4B2E-8D6C-0A9B8C7D6E5F"
    private static let occurrence = series + "/RID=820454400"
    private static let reminder = "3B9D2F6A-1C4E-4A7B-8E5D-6F0A1B2C3D4E"

    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
    }

    // MARK: - Handles

    func testHandleIsSixLettersAndAlwaysTheSame() {
        var handles = IDHandles()
        let handle = handles.handle(for: Self.series, .event)
        XCTAssertTrue(IDHandles.isHandle(handle), handle)
        XCTAssertEqual(handle.count, 6)
        XCTAssertEqual(handles.handle(for: Self.series, .event), handle)
        XCTAssertNotEqual(handles.handle(for: Self.occurrence, .event), handle)

        // Made from the ID alone: the same after the server has started again.
        var later = IDHandles()
        _ = later.handle(for: Self.reminder, .reminder)
        XCTAssertEqual(later.handle(for: Self.series, .event), handle)
    }

    func testNoIDLooksLikeAHandle() {
        let ids = [Self.series, Self.occurrence, Self.reminder]
        for id in ids + ["", "work", "ID", "abcde", "abcdefg", "Abcdef", "abc de", "abcde1"] {
            XCTAssertFalse(IDHandles.isHandle(id), id)
        }
    }

    /// 300 million handles are few enough for two of some 20,000 IDs to share one. The later one then keeps its ID.
    func testTwoIDsNeverShareAHandle() throws {
        var handles = IDHandles()
        var later: String?
        var number = 0
        while later == nil, number < 400_000 {
            let id = "ID-\(number)"
            if handles.handle(for: id, .event) == id { later = id }
            number += 1
        }
        let id = try XCTUnwrap(later, "no two of \(number) IDs began alike")
        XCTAssertEqual(handles.handle(for: id, .event), id, "still its ID the next time")
        XCTAssertEqual(try handles.id(for: id, .event), id, "which a call takes as it is")
        // The handle it would have had alone is the other one's.
        var alone = IDHandles()
        let earlier = try handles.id(for: alone.handle(for: id, .event), .event)
        XCTAssertNotEqual(earlier, id)
        XCTAssertTrue(earlier.hasPrefix("ID-"), earlier)
    }

    // MARK: - A call

    /// A property the server doesn't know of would pass a handle on to the command, which has never heard of it.
    func testEveryPropertyThatTakesTheIDOfARecordIsKnown() throws {
        var known: [String: String] = [:]
        for tool in try commandTools() {
            for command in tool.members.isEmpty ? [tool] : tool.members {
                let name = command.path.joined(separator: " ")
                let ids = try command.properties().keys.filter { $0 == "id" || $0.hasSuffix("_id") }
                if command.recordKind == nil {
                    XCTAssertTrue(["calendar", "alias", "free"].contains(command.path[0]), name)
                } else {
                    XCTAssertEqual(ids, [command.recordIDProperty].compactMap { $0 }, name)
                    known[name] = command.recordIDProperty
                }
            }
        }
        XCTAssertEqual(
            known,
            [
                "event show": "event_id", "event update": "event_id", "event delete": "id",
                "reminder show": "reminder_id", "reminder update": "reminder_id", "reminder delete": "id",
            ])
    }

    func testAHandleStandsForItsID() throws {
        var handles = IDHandles()
        let handle = handles.handle(for: Self.series, .event)
        XCTAssertEqual(try handles.id(for: handle, .event), Self.series)
        // A slip in copying it, not another record.
        XCTAssertEqual(try handles.id(for: " \(handle.uppercased()) ", .event), Self.series)
        // An ID from a script or from `--format json` works as it always did.
        for id in [Self.series, Self.occurrence, Self.reminder, "", "work"] {
            XCTAssertEqual(try handles.id(for: id, .event), id)
        }
    }

    /// From before the server started again, or made up: nothing may run for it. Nor for a reminder's where an
    /// event's is due, as with the wrong `kind` in `delete`.
    func testAHandleThatNamesNoSuchRecordIsRefused() throws {
        var handles = IDHandles()
        XCTAssertThrowsError(try handles.id(for: "qkzmpw", .event)) {
            XCTAssertEqual(
                ($0 as? ToolArgumentError)?.message,
                "No event is known as qkzmpw. Call `event_list` and use an `id` from its answer.")
        }
        XCTAssertThrowsError(try handles.id(for: "qkzmpw", .reminder)) {
            XCTAssertEqual(
                ($0 as? ToolArgumentError)?.message,
                "No reminder is known as qkzmpw. Call `reminder_list` and use an `id` from its answer.")
        }
        let handle = handles.handle(for: Self.reminder, .reminder)
        XCTAssertThrowsError(try handles.id(for: handle, .event)) {
            XCTAssertEqual(
                ($0 as? ToolArgumentError)?.message, "\(handle) is the `id` of a reminder, not of an event.")
        }
    }

    // MARK: - An answer

    func testRecordsOfAnAnswerAreNamedByHandle() throws {
        var handles = IDHandles()
        let answer = """
            {"count":2,"events":[{"id":"\(Self.series)","title":"Standup"},\
            {"calendar":{"id":"CAL-1","title":"Work"},"id":"\(Self.occurrence)","title":"Standup"}],\
            "status":"success"}
            """
        let shortened = try object(handles.shortening(answer, .event))
        let events = try XCTUnwrap(shortened["events"] as? [[String: Any]])
        XCTAssertEqual(try handles.id(for: try XCTUnwrap(events[0]["id"] as? String), .event), Self.series)
        XCTAssertEqual(try handles.id(for: try XCTUnwrap(events[1]["id"] as? String), .event), Self.occurrence)
        // A calendar keeps its ID: an alias is made from it.
        XCTAssertEqual((events[1]["calendar"] as? [String: String])?["id"], "CAL-1")
        XCTAssertEqual(shortened["count"] as? Int, 2)
    }

    /// Every place a command puts a record, as `EventKitManager` writes them.
    func testEveryKindOfAnswerIsCovered() throws {
        var handles = IDHandles()
        let handle = handles.handle(for: Self.series, .event)
        let answers = [
            #"{"event":{"id":"\#(Self.series)"},"status":"success"}"#,
            #"{"dryRun":true,"status":"success","wouldDelete":{"id":"\#(Self.series)"}}"#,
            #"{"deletedEvent":{"id":"\#(Self.series)"},"deletedEventID":"\#(Self.series)","status":"success"}"#,
            #"{"alsoAffected":[{"change":"deleted","id":"\#(Self.series)"}],"status":"success"}"#,
        ]
        for answer in answers {
            let shortened = handles.shortening(answer, .event, called: (Self.series, handle))
            XCTAssertFalse(shortened.contains(Self.series), shortened)
            XCTAssertTrue(shortened.contains(#""\#(handle)""#), shortened)
        }
        let reminders = #"{"count":1,"reminders":[{"id":"\#(Self.reminder)","list":{"id":"L-1"}}],"status":"success"}"#
        let shortened = try object(handles.shortening(reminders, .reminder))
        let record = try XCTUnwrap((shortened["reminders"] as? [[String: Any]])?.first)
        XCTAssertEqual(try handles.id(for: try XCTUnwrap(record["id"] as? String), .reminder), Self.reminder)
        XCTAssertEqual((record["list"] as? [String: String])?["id"], "L-1")
    }

    /// The model called by handle: a message naming an ID it has never seen would send it looking for that.
    func testAMessageNamesTheRecordAsTheCallDid() throws {
        var handles = IDHandles()
        let handle = handles.handle(for: Self.series, .event)
        let error = #"{"error":"Event not found with ID: \#(Self.series)","status":"error"}"#
        XCTAssertEqual(
            handles.shortening(error, .event, called: (Self.series, handle)),
            #"{"error":"Event not found with ID: \#(handle)","status":"error"}"#)

        // The text of a title or a note is the user's, and stays as it is.
        let answer = #"{"event":{"id":"\#(Self.series)","notes":"see \#(Self.series)"},"status":"success"}"#
        let event = try object(handles.shortening(answer, .event, called: (Self.series, handle)))["event"]
        XCTAssertEqual(event as? [String: String], ["id": handle, "notes": "see \(Self.series)"])
    }

    /// "Pass the ID of the one you mean" lists occurrences by IDs that begin with their series'. With only that part
    /// replaced, the ID would be one that neither the server nor the command knows.
    func testAMessageNamesAnOccurrenceOfTheSeriesWhole() throws {
        var handles = IDHandles()
        let handle = handles.handle(for: Self.series, .event)
        let error = """
            {"error":"2 occurrences match: \(Self.occurrence) (starts 2026-06-22T09:30); \
            \(Self.series) (starts 2026-06-22T09:30). Pass the ID of the one you mean.","status":"error"}
            """
        let message = try XCTUnwrap(
            try object(handles.shortening(error, .event, called: (Self.series, handle)))["error"] as? String)
        XCTAssertFalse(message.contains("RID="), message)
        let named = message.split(separator: " ").map(String.init).filter(IDHandles.isHandle)
        XCTAssertEqual(named.count, 2, message)
        XCTAssertEqual(try handles.id(for: named[0], .event), Self.occurrence)
        XCTAssertEqual(try handles.id(for: named[1], .event), Self.series)
    }

    /// An answer is printed again, so it must come out as the command printed it; other output is not read at all.
    func testAnAnswerIsOtherwisePrintedAsItWas() throws {
        var handles = IDHandles()
        let answers = [
            #"{"count":0,"events":[],"searchedFrom":"2026-06-22T00:00","status":"success"}"#,
            #"{"error":"Invalid --from date format. Got \"не дата\".","status":"error"}"#,
            #"{"event":{"alarms":[{"relativeOffsetMinutes":-15}],"allDay":true,"location":"1 Main St / Suite 2","#
                + #""title":"Tabs\tand \"quotes\" — ünïcode","url":"https://example.com/a?b=c&d=e"},"status":"success"}"#,
            #"{"count":1,"slots":[{"durationMinutes":60.5,"startDate":"2026-06-22T08:00"}],"#
                + #""status":"success"}"#,
            "Error: Missing expected argument '<event-id>'", "",
        ]
        for answer in answers {
            XCTAssertEqual(handles.shortening(answer, .event, called: (Self.series, "qkzmpw")), answer)
        }
    }

    // MARK: - The server

    /// A stub command: `event list` lists one event, anything else answers with the ID it got as its last argument.
    private func stub() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ek-cli-stub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("ek-cli")
        let text = """
            #!/bin/sh
            for last; do :; done
            if [ "$1 $2" = "event list" ]; then
              printf '{"count":1,"events":[{"id":"%s","title":"Standup"}],"status":"success"}\\n' '\(Self.series)'
            else
              printf '{"event":{"id":"%s","title":"Standup"},"status":"success"}\\n' "$last"
            fi
            """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    func testACallGoesOutByIDAndItsAnswerComesBackByHandle() async throws {
        let runner = ChildRunner(executable: try stub())
        let listed = try await runner.call(try tool("event_list"), [:])
        let events = try XCTUnwrap(try object(listed.text)["events"] as? [[String: String]])
        let handle = try XCTUnwrap(events.first?["id"])
        XCTAssertTrue(IDHandles.isHandle(handle), listed.text)

        // Had the handle gone out, the stub would have answered with it and not with the ID.
        let calls: [(tool: String, arguments: [String: Value])] = [
            ("event_show", ["event_id": .string(handle)]), ("event_save", ["event_id": .string(handle)]),
            ("delete", ["kind": "event", "id": .string(handle)]),
        ]
        for call in calls {
            let answer = try await runner.call(try tool(call.tool), call.arguments)
            XCTAssertEqual(
                answer.text, #"{"event":{"id":"\#(handle)","title":"Standup"},"status":"success"}"#, call.tool)
            XCTAssertFalse(answer.isError, call.tool)
        }
    }
}
