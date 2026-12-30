import XCTest

@testable import ekcliCore

/// Spans (`--from/--to`, `--days`) and series moves are capped at `DateRanges.maximumDays`, so a huge value can't keep
/// the chunked fetch loop running for ages or exhaust memory.
final class DateRangeLimitTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let from = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func exceeds(_ span: TimeInterval) -> Bool {
        DateRanges.exceedsMaximumSpan(from: from, to: from.addingTimeInterval(span))
    }

    func testSpanIsTooLongOnlyBeyondTheMaximumPlusOneDayOfSlack() {
        let cases: [(span: TimeInterval, tooLong: Bool)] = [
            (36_500 * day, false),
            (36_501 * day, false),
            (36_501 * day + 1, true),
            (200 * 365 * day, true),
            (0, false),
        ]
        for (span, tooLong) in cases {
            XCTAssertEqual(exceeds(span), tooLong, "a span of \(span) seconds")
        }
    }

    func testDistantPastToDistantFutureIsRejected() {
        XCTAssertTrue(DateRanges.exceedsMaximumSpan(from: Date.distantPast, to: Date.distantFuture))
    }
}
