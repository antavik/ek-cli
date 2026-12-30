import XCTest

@testable import ekcliCore

/// `calendar list --type` narrows the listing to one kind and requests only that store's permission.
final class CalendarTypeOptionTests: XCTestCase {
    /// The public `--type` words, listed in help and the README; an entry's `type` prints them too, so none is plural.
    func testVocabularyIsPinned() {
        XCTAssertEqual(AccessScope.allCases.map(\.rawValue), ["event", "reminder", "all"])
    }

    func testEachScopeCoversOnlyItsStores() {
        XCTAssertTrue(AccessScope.events.includesEvents)
        XCTAssertFalse(AccessScope.events.includesReminders)
        XCTAssertTrue(AccessScope.reminders.includesReminders)
        XCTAssertFalse(AccessScope.reminders.includesEvents)
        XCTAssertTrue(AccessScope.all.includesEvents)
        XCTAssertTrue(AccessScope.all.includesReminders)
    }
}
