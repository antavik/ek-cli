import XCTest

@testable import ekcliCore

/// `\/` is valid JSON, but ek-cli's output is also read as text: a detached occurrence's ID ends in `/RID=…`, and
/// copying `\/RID=…` gives a wrong ID. For JSON output, `JSONCompactTests` pins the whole line, such an ID included.
final class JSONSlashTests: XCTestCase {
    func testArrayCellsInCSVDoNotEscapeForwardSlashes() {
        let csv = CommandOutput.success([
            "events": [["id": "1", "attendees": [["email": "a@example.com", "url": "https://example.com/a/b"]]]]
        ]).format(.csv)
        XCTAssertTrue(csv.contains("https://example.com/a/b"), csv)
        XCTAssertFalse(csv.contains("\\/"), "forward slashes should not be escaped:\n\(csv)")
    }
}
