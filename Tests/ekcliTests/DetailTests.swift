import ArgumentParser
import XCTest

@testable import ekcliCore

/// Records leave out location, notes, attendees and the like unless `--include` names them.
final class DetailTests: XCTestCase {
    /// The case names are the public `--include` vocabulary; renaming one breaks callers.
    func testCaseNamesArePinned() {
        XCTAssertEqual(
            Detail.allCases.map(\.rawValue),
            ["location", "notes", "url", "attendees", "organizer", "alarms", "recurrence"])
    }

    /// A plain list is read through the option in `testIncludeOption`.
    func testParsesList() throws {
        let cases: [(value: String, details: Set<Detail>)] = [
            ("all", Set(Detail.allCases)),
            ("notes,all", Set(Detail.allCases)),
            (" Notes , URL ", [.notes, .url]),
            ("", []),
            ("   ", []),
            ("notes,,url", [.notes, .url]),
        ]
        for (value, details) in cases {
            XCTAssertEqual(try Detail.parseList(value), details, value.debugDescription)
        }
    }

    /// A typo must not silently drop a detail.
    func testUnknownNameIsRejectedAndNamed() {
        XCTAssertThrowsError(try Detail.parseList("notes,bogus")) { error in
            let message = String(describing: error)
            XCTAssertTrue(message.contains("bogus"), "error should name the rejected value: \(message)")
        }
        XCTAssertThrowsError(try Detail.parseList("all,bogus"), "`all` must not mask an unknown name")
    }

    func testIncludeOption() throws {
        XCTAssertEqual(try DetailOptions.parse([]).include, [], "brief by default")
        XCTAssertEqual(
            try DetailOptions.parse(["--include", "location,notes"]).include, [.location, .notes])
        XCTAssertThrowsError(try DetailOptions.parse(["--include", "bogus"]))
    }
}
