import ArgumentParser
import Foundation

public enum StoreAccess: Equatable, Sendable {
    case granted
    case denied
    /// Refused with no decision on record: macOS never showed the prompt, so System Settings has no switch to turn on.
    case undetermined
    /// The request itself failed, with the reason macOS gave.
    case failed(String)
}

/// Decides what a command reports when macOS does not let it at Calendar or Reminders, and how long it waits for the
/// answer. Kept apart from `EventKitManager` so the rules can be tested without asking EventKit.
public enum AccessOutcome {
    public struct Failure: Equatable {
        public let message: String
        public let exitCode: ExitCode
    }

    /// Why the command must stop, or nil when it may go on. `events` and `reminders` are nil for a store the scope does
    /// not need; a needed store without an answer counts as denied, so a caller's slip never lets a command through.
    public static func failure(scope: AccessScope, events: StoreAccess?, reminders: StoreAccess?) -> Failure? {
        var asked: [(name: String, access: StoreAccess)] = []
        if scope.includesEvents { asked.append(("Calendar", events ?? .denied)) }
        if scope.includesReminders { asked.append(("Reminders", reminders ?? .denied)) }

        // An error stops the command even when the other store is granted.
        for case (let name, .failed(let reason)) in asked {
            return Failure(message: "\(name) access error: \(reason)", exitCode: .failure)
        }
        // Mixed-store commands degrade gracefully with one side granted, so only a full refusal is fatal.
        if asked.contains(where: { $0.access == .granted }) { return nil }

        let undetermined = asked.filter { $0.access == .undetermined }.map(\.name)
        let message = undetermined.isEmpty ? deniedMessage(scope) : refusedWithoutAskingMessage(undetermined)
        return Failure(message: message, exitCode: .permissionDenied)
    }

    /// Seconds to wait for macOS, from `EK_CLI_ACCESS_TIMEOUT`. Nil when that is not a finite number above 0: the
    /// command then waits without limit, which suits a person at a terminal who still has to read the dialog.
    public static func timeout(environment: [String: String]) -> TimeInterval? {
        guard let value = environment["EK_CLI_ACCESS_TIMEOUT"], let seconds = TimeInterval(value),
            seconds.isFinite, seconds > 0
        else { return nil }
        return seconds
    }

    public static let timedOutMessage =
        "macOS is asking for access to Calendar or Reminders. Allow it in the dialog, then try again."

    private static func deniedMessage(_ scope: AccessScope) -> String {
        switch scope {
        case .events:
            "Permission denied for Calendar. "
                + "Please grant access in System Settings > Privacy & Security > Calendars."
        case .reminders:
            "Permission denied for Reminders. "
                + "Please grant access in System Settings > Privacy & Security > Reminders."
        case .all:
            "Permission denied for both Calendar and Reminders. "
                + "Please grant access in System Settings > Privacy & Security."
        }
    }

    /// Points at the app that started ek-cli, not at System Settings, which has no switch for it.
    private static func refusedWithoutAskingMessage(_ stores: [String]) -> String {
        let names = stores.joined(separator: " and ")
        return "macOS refused access to \(names) without asking. "
            + "The app that started ek-cli does not declare that it uses \(names), so no prompt can be shown. "
            + "Run ek-cli from a terminal, or from an app that starts it as its own program."
    }
}
