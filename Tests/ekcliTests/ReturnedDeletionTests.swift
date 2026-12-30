import XCTest

@testable import ekcliCore

/// The decision behind `updateEvent`'s re-cancel loop. A wrong `true` deletes a live occurrence, so the function must
/// only answer yes for slots the before-snapshot observed as missing.
final class ReturnedDeletionTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let tolerance: TimeInterval = 3 * 3600

    private func isReturned(
        _ original: TimeInterval,
        previous: [TimeInterval],
        lowest: TimeInterval = 0,
        highest: TimeInterval = .infinity,
        observedUntil: TimeInterval
    ) -> Bool {
        EventKitManager.isReturnedDeletion(
            original: original, previous: previous, lowest: lowest, highest: highest,
            observedUntil: observedUntil, tolerance: tolerance)
    }

    func testGapInsideObservedRangeIsReturnedDeletion() {
        // Days 0, 1 and 3 existed before; day 2 had been deleted and is back.
        XCTAssertTrue(
            isReturned(
                2 * day, previous: [0, day, 3 * day], highest: 3 * day, observedUntil: 10 * day))
    }

    func testSlotMatchingPreviousWithinToleranceIsKept() {
        // An hour off a known slot (a slot moved into a DST gap) is the same slot.
        XCTAssertFalse(
            isReturned(
                day + 3600, previous: [0, day, 3 * day], highest: 3 * day, observedUntil: 10 * day))
        XCTAssertFalse(
            isReturned(
                day - tolerance, previous: [0, day, 3 * day], highest: 3 * day, observedUntil: 10 * day))
    }

    func testSlotBeforeLowestIsKept() {
        XCTAssertFalse(
            isReturned(
                5 * day - tolerance - 1, previous: [5 * day, 7 * day], lowest: 5 * day,
                highest: 7 * day, observedUntil: 20 * day))
    }

    func testSlotAfterFiniteHighestIsKept() {
        // A changed end may legitimately add slots past the old last one.
        XCTAssertFalse(
            isReturned(
                3 * day + tolerance + 1, previous: [0, day, 3 * day], highest: 3 * day,
                observedUntil: 20 * day))
        XCTAssertFalse(
            isReturned(
                5 * day, previous: [0, day, 3 * day], highest: 3 * day, observedUntil: 20 * day))
    }

    /// With an unchanged rule `highest` is infinite; a slot beyond the before-snapshot's window was never observed.
    func testUnobservedSlotBeyondSnapshotWindowIsKeptWhenHighestIsInfinite() {
        let previous: [TimeInterval] = (0...10).map { TimeInterval($0) * day }
        XCTAssertFalse(isReturned(12 * day, previous: previous, observedUntil: 10 * day))
    }

    func testObservedUntilBoundary() {
        let previous: [TimeInterval] = [0, day]
        let observedUntil = 10 * day
        XCTAssertTrue(isReturned(observedUntil - tolerance, previous: previous, observedUntil: observedUntil))
        XCTAssertFalse(isReturned(observedUntil - tolerance + 1, previous: previous, observedUntil: observedUntil))
    }

    func testMissingSlotInsideObservedWindowIsReturnedWhenHighestIsInfinite() {
        XCTAssertTrue(
            isReturned(
                4 * day, previous: [0, day, 2 * day, 3 * day, 5 * day], observedUntil: 10 * day))
    }
}
