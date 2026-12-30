import Foundation
import MCP
import XCTest

@testable import ekcli
@testable import ekcliCore

/// `now` tells a model the date and time. The session test in `MCPServerTests` shows the server offers and answers it.
final class MCPNowToolTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    /// 23:30 UTC on Saturday 26 December 2026.
    private static let lateSaturday = Date(timeIntervalSince1970: 1_798_327_800)

    /// A model called 27 December 2026 a Saturday. The day is the user's, not UTC's.
    func testClockIsInTheZoneOfTheCalendar() throws {
        let stockholm = NowTool.clock(now: Self.lateSaturday, calendar: try calendar("Europe/Stockholm"))
        XCTAssertEqual(
            stockholm as? [String: String],
            ["now": "2026-12-27T00:30", "weekday": "sunday", "timeZone": "Europe/Stockholm"])

        let losAngeles = NowTool.clock(now: Self.lateSaturday, calendar: try calendar("America/Los_Angeles"))
        XCTAssertEqual(losAngeles["now"] as? String, "2026-12-26T15:30")
        XCTAssertEqual(losAngeles["weekday"] as? String, "saturday")
    }

    /// The form a record has a moment in, and every date property takes: a model has one kind of date to read. The
    /// seconds and the offset said nothing a model used, and the date was in the answer twice.
    func testNowIsAMomentAsARecordShowsOne() throws {
        let clock = NowTool.clock(now: Self.lateSaturday + 42, calendar: try calendar("Asia/Kolkata"))
        let now = try XCTUnwrap(clock["now"] as? String)
        XCTAssertEqual(now, "2026-12-27T05:00", "to the minute, in a zone half an hour off")
        XCTAssertEqual(
            DateParsing.parse(now, now: Self.lateSaturday, calendar: try calendar("Asia/Kolkata")),
            Self.lateSaturday, "it reads back as the minute")
    }

    /// In the repeated hour a local time is two moments and reads back as the first: the offset stays, as in a record.
    func testNowKeepsTheOffsetInTheHourTheClocksRepeat() throws {
        let newYork = try calendar("America/New_York")
        // 01:30 on 2026-11-01, before and after the clocks went back.
        let first = Date(timeIntervalSince1970: 1_793_511_000)
        XCTAssertEqual(NowTool.clock(now: first, calendar: newYork)["now"] as? String, "2026-11-01T01:30")
        XCTAssertEqual(
            NowTool.clock(now: first + 3600, calendar: newYork)["now"] as? String, "2026-11-01T01:30:00-05:00")
    }

    func testResultIsOneLineOfJSONLikeEveryOtherTool() throws {
        let text = try NowTool.result([:], now: Self.lateSaturday, calendar: try calendar("Asia/Tokyo"))
        let expected =
            #"{"now":"2026-12-27T08:30","status":"success","timeZone":"Asia/Tokyo","weekday":"sunday"}"#
        XCTAssertEqual(text, expected)
    }

    /// A model that sends every property as null means none of them.
    func testNullPropertiesCountAsNone() throws {
        XCTAssertNoThrow(try NowTool.result(["calendar": .null]))
    }

    /// As every other tool does: an answer would read as if the property had counted.
    func testCallWithAPropertyIsRefused() {
        XCTAssertThrowsError(try NowTool.result(["calendar": "work"])) { error in
            XCTAssertEqual(error as? ToolArgumentError, ToolArgumentError(message: "`now` takes no properties."))
        }
    }

    /// `addTool` would replace a command's tool of the same name without a word.
    func testNoCommandHasAToolOfThisName() throws {
        XCTAssertFalse(try commandTools().map(\.tool.name).contains(NowTool.tool.name))
    }

    func testToolTakesNothingChangesNothingAndNamesNoOption() throws {
        let schema = try XCTUnwrap(NowTool.tool.inputSchema.objectValue)
        XCTAssertEqual(schema["properties"]?.objectValue?.isEmpty, true)
        XCTAssertNil(schema["required"])
        XCTAssertEqual(NowTool.tool.annotations.readOnlyHint, true)
        XCTAssertFalse(try XCTUnwrap(NowTool.tool.description).contains("--"))
    }
}
