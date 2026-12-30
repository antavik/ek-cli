import XCTest

@testable import ekcliCore

/// `calendar delete` also removes the calendar's events, so it must refuse without `--yes` or a `--dry-run` preview.
final class DeleteGuardTests: XCTestCase {
    func testRefusesWithoutYesOrDryRunAndNamesBothFlags() throws {
        let message = try XCTUnwrap(
            DeleteGuard.calendarDeleteRefusal(yes: false, dryRun: false),
            "an unconfirmed calendar delete must be refused")
        XCTAssertTrue(message.contains("--yes"), "refusal should say how to confirm: \(message)")
        XCTAssertTrue(message.contains("--dry-run"), "refusal should offer a preview: \(message)")
    }

    func testProceedsWhenConfirmedOrDryRun() {
        XCTAssertNil(
            DeleteGuard.calendarDeleteRefusal(yes: true, dryRun: false),
            "--yes confirms the delete")
        XCTAssertNil(
            DeleteGuard.calendarDeleteRefusal(yes: false, dryRun: true),
            "--dry-run only previews, so it needs no confirmation")
        XCTAssertNil(
            DeleteGuard.calendarDeleteRefusal(yes: true, dryRun: true),
            "--dry-run with --yes is allowed")
    }
}
