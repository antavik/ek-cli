import ArgumentParser
import XCTest

@testable import ekcliCore

/// `reminder list` returns open reminders unless `--completed` asks for more, so a caller asking "what's on my list?"
/// doesn't get years of done items.
final class ReminderCompletionTests: XCTestCase {
    func testDefaultsToOpen() throws {
        XCTAssertEqual(try ReminderCompletionOptions.parse([]).completed, .open)
    }

    /// `false` and `true` keep their old meaning.
    func testEachWordSelectsItsCase() throws {
        let cases: [(String, ReminderCompletion)] = [
            ("false", .open),
            ("true", .completed),
            ("all", .all),
        ]
        for (word, expected) in cases {
            XCTAssertEqual(
                try ReminderCompletionOptions.parse(["--completed", word]).completed, expected,
                "--completed \(word)")
        }
    }
}
