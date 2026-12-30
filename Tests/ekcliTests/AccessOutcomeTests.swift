import ArgumentParser
import XCTest

@testable import ekcliCore

/// What a command reports when macOS does not give it Calendar or Reminders, and how long it waits. The decision is
/// pure, so these tests never ask EventKit for anything.
final class AccessOutcomeTests: XCTestCase {
    private struct Case {
        let scope: AccessScope
        let events: StoreAccess?
        let reminders: StoreAccess?
        let message: String
        let exitCode: ExitCode
    }

    /// A refusal without a prompt: the wording may change, so only the store named and the one not to blame are pinned.
    private struct Refusal {
        let scope: AccessScope
        let events: StoreAccess?
        let reminders: StoreAccess?
        let named: String
        let absent: String?
    }

    private static let calendarDenied =
        "Permission denied for Calendar. Please grant access in System Settings > Privacy & Security > Calendars."
    private static let remindersDenied =
        "Permission denied for Reminders. Please grant access in System Settings > Privacy & Security > Reminders."
    private static let bothDenied =
        "Permission denied for both Calendar and Reminders. "
        + "Please grant access in System Settings > Privacy & Security."

    // MARK: - The command goes on

    /// Mixed-store commands degrade to the store they can read.
    func testAllGoesOnWhenOneStoreIsGrantedAndNoneFailed() {
        let answers: [(StoreAccess, StoreAccess)] = [
            (.granted, .granted),
            (.granted, .denied),
            (.denied, .granted),
            (.granted, .undetermined),
            (.undetermined, .granted),
        ]
        for (events, reminders) in answers {
            XCTAssertNil(
                AccessOutcome.failure(scope: .all, events: events, reminders: reminders),
                "events \(events), reminders \(reminders)")
        }
    }

    /// The needed store is granted: a store outside the scope has no say, whether it was never asked (nil) or answered
    /// with the one thing that stops a command by itself, an error.
    func testStoreOutsideTheScopeIsIgnored() {
        let others: [StoreAccess?] = [nil, .failed("boom")]
        for other in others {
            let answer = String(describing: other)
            XCTAssertNil(
                AccessOutcome.failure(scope: .events, events: .granted, reminders: other), "reminders \(answer)")
            XCTAssertNil(
                AccessOutcome.failure(scope: .reminders, events: other, reminders: .granted), "events \(answer)")
        }
    }

    // MARK: - The command stops

    func testAccessErrorIsReportedWithExitCodeOne() throws {
        try assertFailures([
            Case(
                scope: .events, events: .failed("boom"), reminders: nil,
                message: "Calendar access error: boom", exitCode: .failure),
            Case(
                scope: .reminders, events: nil, reminders: .failed("boom"),
                message: "Reminders access error: boom", exitCode: .failure),
        ])
    }

    /// Either store's error stops a mixed-store command, even with the other granted; Calendar's is reported first.
    func testAllReportsTheFirstAccessErrorBeforeAnythingElse() throws {
        let others: [StoreAccess] = [.granted, .denied, .undetermined]
        var cases = [
            Case(
                scope: .all, events: .failed("first"), reminders: .failed("second"),
                message: "Calendar access error: first", exitCode: .failure)
        ]
        for other in others {
            cases.append(
                Case(
                    scope: .all, events: .failed("boom"), reminders: other,
                    message: "Calendar access error: boom", exitCode: .failure))
            cases.append(
                Case(
                    scope: .all, events: other, reminders: .failed("boom"),
                    message: "Reminders access error: boom", exitCode: .failure))
        }
        try assertFailures(cases)
    }

    func testDenialNamesTheSettingsPaneWithExitCodeTwo() throws {
        try assertFailures([
            Case(
                scope: .events, events: .denied, reminders: nil,
                message: Self.calendarDenied, exitCode: .permissionDenied),
            Case(
                scope: .reminders, events: nil, reminders: .denied,
                message: Self.remindersDenied, exitCode: .permissionDenied),
            Case(
                scope: .all, events: .denied, reminders: .denied,
                message: Self.bothDenied, exitCode: .permissionDenied),
        ])
        XCTAssertEqual(ExitCode.permissionDenied.rawValue, 2, "scripts rely on the number")
    }

    /// The message must not point to System Settings: it has no switch to turn on when macOS never showed a prompt.
    func testRefusalWithoutAPromptNamesTheUndeterminedStores() throws {
        let refusals: [Refusal] = [
            Refusal(scope: .events, events: .undetermined, reminders: nil, named: "Calendar", absent: "Reminders"),
            Refusal(scope: .reminders, events: nil, reminders: .undetermined, named: "Reminders", absent: "Calendar"),
            Refusal(scope: .all, events: .undetermined, reminders: .denied, named: "Calendar", absent: "Reminders"),
            Refusal(scope: .all, events: .denied, reminders: .undetermined, named: "Reminders", absent: "Calendar"),
            Refusal(
                scope: .all, events: .undetermined, reminders: .undetermined,
                named: "Calendar and Reminders", absent: nil),
        ]
        for refusal in refusals {
            let row = describe(refusal.scope, refusal.events, refusal.reminders)
            let named = refusal.named
            let failure = try XCTUnwrap(
                AccessOutcome.failure(scope: refusal.scope, events: refusal.events, reminders: refusal.reminders),
                row)
            XCTAssertEqual(failure.exitCode, .permissionDenied, row)
            XCTAssertTrue(failure.message.contains("without asking"), "\(row): \(failure.message)")
            XCTAssertTrue(failure.message.contains(named), "\(row) should name \(named): \(failure.message)")
            XCTAssertFalse(failure.message.contains("System Settings"), "\(row): \(failure.message)")
            if let absent = refusal.absent {
                XCTAssertFalse(
                    failure.message.contains(absent), "\(row) should not name \(absent): \(failure.message)")
            }
        }
    }

    // MARK: - The deadline

    func testTimeoutReadsAPositiveNumberOfSeconds() {
        XCTAssertEqual(AccessOutcome.timeout(environment: ["EK_CLI_ACCESS_TIMEOUT": "30"]), 30)
        XCTAssertEqual(AccessOutcome.timeout(environment: ["EK_CLI_ACCESS_TIMEOUT": "2.5"]), 2.5)
    }

    /// Without a usable value the command waits without a limit.
    func testTimeoutIsNilWhenMissingOrUnusable() {
        XCTAssertNil(AccessOutcome.timeout(environment: [:]), "missing")
        for value in ["0", "-1", "abc", "inf", "nan", ""] {
            XCTAssertNil(AccessOutcome.timeout(environment: ["EK_CLI_ACCESS_TIMEOUT": value]), "\"\(value)\"")
        }
    }

    func testTimedOutMessageSaysToTryAgain() {
        XCTAssertTrue(
            AccessOutcome.timedOutMessage.lowercased().contains("try again"), AccessOutcome.timedOutMessage)
    }

    // MARK: - Helpers

    private func assertFailures(_ cases: [Case], file: StaticString = #filePath, line: UInt = #line) throws {
        for expected in cases {
            let row = describe(expected.scope, expected.events, expected.reminders)
            let failure = try XCTUnwrap(
                AccessOutcome.failure(scope: expected.scope, events: expected.events, reminders: expected.reminders),
                row, file: file, line: line)
            XCTAssertEqual(failure.message, expected.message, row, file: file, line: line)
            XCTAssertEqual(failure.exitCode, expected.exitCode, row, file: file, line: line)
        }
    }

    private func describe(_ scope: AccessScope, _ events: StoreAccess?, _ reminders: StoreAccess?) -> String {
        "scope \(scope), events \(String(describing: events)), reminders \(String(describing: reminders))"
    }
}
