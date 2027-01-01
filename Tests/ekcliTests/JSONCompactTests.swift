import XCTest

@testable import ekcliCore

/// JSON output is one line: no indentation and no spaces around `:` and `,`.
final class JSONCompactTests: XCTestCase {
    func testJSONIsOnOneLineWithSortedKeysAndEveryValueKept() throws {
        let record: [String: Any] = [
            // The `/` must come out as it is, not as `\/`: see `JSONSlashTests`.
            "id": "CAL:UID/RID=953161200",
            "title": "Обед \"lunch\"\n: 😀",
            "allDay": true,
            "notes": NSNull(),
            "count": 9_007_199_254_740_993 as Int64,
            "location": ["latitude": 37.33182],
            "alarms": [-900, 0.5],
        ]
        let output = CommandOutput.success(["events": [record, [:]]])
        let expected =
            #"{"events":[{"alarms":[-900,0.5],"allDay":true,"count":9007199254740993,"#
            + #""id":"CAL:UID/RID=953161200","location":{"latitude":37.33182},"notes":null,"#
            + #""title":"Обед \"lunch\"\n: 😀"},{}],"status":"success"}"#

        XCTAssertEqual(output.toJSON(), expected)
        XCTAssertEqual(output.format(.json), expected)
    }

    func testAnErrorIsOnOneLine() {
        XCTAssertEqual(CommandOutput.error("No such event").toJSON(), #"{"error":"No such event","status":"error"}"#)
    }

    // MARK: - --format json-pretty

    func testPrettyJSONIsTheSameValuesIndented() throws {
        let output = CommandOutput.success(["events": [["id": "CAL:UID/RID=1", "title": "Обед"]], "count": 1])
        let expected = """
            {
              "count" : 1,
              "events" : [
                {
                  "id" : "CAL:UID/RID=1",
                  "title" : "Обед"
                }
              ],
              "status" : "success"
            }
            """
        XCTAssertEqual(output.format(.prettyJSON), expected)
        XCTAssertNotEqual(output.format(.json), expected)
    }

    // MARK: - --format json-sparse

    func testSparseJSONLeavesOutNullAndEmptyListsBelowTheTopLevel() throws {
        let rule: [String: Any] = [
            "frequency": "daily", "interval": 1, "endDate": NSNull(), "daysOfTheWeek": ["mon"],
            "daysOfTheMonth": [Int](),
        ]
        let record: [String: Any] = [
            "id": "A", "title": "", "allDay": false, "travelTimeMinutes": 0,
            "location": NSNull(), "attendees": [[String: Any]](), "recurrenceRules": [rule],
            "calendar": ["id": "C", "source": NSNull()],
        ]
        let output = CommandOutput.success(["event": record, "events": [record], "count": 1])
        let sparse =
            #"{"allDay":false,"calendar":{"id":"C"},"id":"A","recurrenceRules":[{"daysOfTheWeek":["mon"],"#
            + #""frequency":"daily","interval":1}],"title":"","travelTimeMinutes":0}"#
        XCTAssertEqual(
            output.format(.sparseJSON), #"{"count":1,"event":\#(sparse),"events":[\#(sparse)],"status":"success"}"#)
    }

    /// A listing that found nothing must still say so.
    func testSparseJSONKeepsTheTopLevelAsItIs() throws {
        let output = CommandOutput.success(["events": [Any](), "count": 0, "configPath": NSNull()])
        XCTAssertEqual(output.format(.sparseJSON), #"{"configPath":null,"count":0,"events":[],"status":"success"}"#)
    }

    func testOneLineIsTheDefaultAndJSONPrettyIsAskedForByName() throws {
        XCTAssertEqual(try OutputFormatOptions.parse([]).format, .json)
        XCTAssertEqual(try OutputFormatOptions.parse(["--format", "json"]).format, .json)
        XCTAssertEqual(try OutputFormatOptions.parse(["--format", "json-pretty"]).format, .prettyJSON)
        XCTAssertThrowsError(try OutputFormatOptions.parse(["--pretty"]))
    }

    /// What `toJSON()` falls back to is written by hand, so it is checked too.
    func testAnOutputThatCannotBeSerializedIsStillCompactJSON() throws {
        let loneSurrogate = NSString(characters: [0x41, 0xD800, 0x42], length: 3) as String
        let json = CommandOutput.success(["title": loneSurrogate]).toJSON()

        XCTAssertFalse(json.contains("\n") || json.contains("\": ") || json.contains(", \""), json)
        let parsed = try XCTUnwrap(try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], json)
        XCTAssertEqual(parsed["status"] as? String, "error")
    }
}
