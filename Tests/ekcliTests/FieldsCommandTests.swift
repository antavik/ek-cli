import ArgumentParser
import Foundation
import XCTest

@testable import ekcli

/// `--fields` on the command line: which commands take it, which names each one lists, and which combinations are
/// refused. Command lines are only parsed here: running one would read real Calendar data.
final class FieldsCommandTests: XCTestCase {
    /// Written out rather than read from the sources, so the tests don't check a list against itself.
    private static let eventNames = [
        "id", "title", "calendar", "calendar.id", "calendar.title", "calendar.calendarType", "calendar.source",
        "startDate", "endDate", "weekday", "allDay", "occurrenceDate", "isDetached", "hasRecurrenceRules",
        "availability", "myStatus",
    ]
    private static let reminderNames = [
        "id", "title", "list", "list.id", "list.title", "completed", "priority", "dueDate", "completionDate",
    ]
    private static let calendarNames = [
        "id", "title", "type", "source", "calendarType", "color", "allowsModifications", "isDefault",
    ]
    private static let slotNames = ["startDate", "endDate", "durationMinutes", "weekday"]

    private static let namesByPath: [String: [String]] = [
        "event list": eventNames,
        "event show": eventNames,
        "event add": eventNames,
        "event update": eventNames,
        "event delete": eventNames,
        "today": eventNames,
        "tomorrow": eventNames,
        "next": eventNames,
        "reminder list": reminderNames,
        "reminder show": reminderNames,
        "reminder add": reminderNames,
        "reminder update": reminderNames,
        "reminder delete": reminderNames,
        "reminder complete": reminderNames,
        "calendar list": calendarNames,
        "calendar delete": calendarNames,
        "free": slotNames,
    ]

    // MARK: - Scope

    func testExactlyTheCommandsThatReturnRecordsTakeFields() {
        // With its value placeholder, so help that only mentions the option in passing doesn't count.
        let paths = leafCommands(under: Ekcli.self).filter { help(for: $0.type).contains("--fields <") }.map(\.path)
        XCTAssertEqual(Set(paths), Set(Self.namesByPath.keys))
    }

    func testHelpListsTheFieldNamesOfTheCommandsKind() {
        for (path, type) in leafCommands(under: Ekcli.self) {
            guard let names = Self.namesByPath[path] else { continue }
            // From "list of: " to the full stop, so an added name fails too.
            XCTAssertTrue(
                help(for: type).contains("list of: " + names.joined(separator: ", ") + "."),
                "`\(path) --help` doesn't list exactly its fields")
        }
    }

    /// Parsing can't show that a command hands its `--fields` on: one that forgot would accept the option and still
    /// print whole records. The two `nil`s are `calendar add` and `calendar update`, which don't take it.
    func testEveryCommandPassesItsFieldsOn() throws {
        let text = try source("Sources/ekcli/Ekcli.swift")
        let passedOn = try count(#"EventKitManager\([^)]*fields: selection\.fields\s*\)"#, in: text)
        let none = try count(#"EventKitManager\([^)]*fields: nil\s*\)"#, in: text)
        XCTAssertEqual(passedOn, Self.namesByPath.count)
        XCTAssertEqual(none, 2)
        // Every manager is one or the other, however its arguments are written.
        XCTAssertEqual(try count(#"EventKitManager\("#, in: text), passedOn + none)
    }

    /// A narrowed record leaves the title out, and a message that quoted it would put it back. So every success
    /// message is one plain string: no interpolation, nothing appended.
    func testSuccessMessagesQuoteNothingFromTheItem() throws {
        let text = try source("Sources/ekcliCore/EventKitManager.swift")
        // A dictionary entry, a subscript, or the `message` variable.
        let site = #"(?:"message"\]?\s*[:=]|\bmessage(?:: String)?\s*\+?=(?!=))\s*"#
        // A literal, or the `message` variable a literal was assigned to, with no `+` after it, even on the next line.
        let plain = site + #"(?:"[^"\\\n]*"|message)[ \t]*(?:,|\]|\n(?!\s*\+))"#
        let sites = try count(site, in: text)
        XCTAssertGreaterThan(sites, 10)
        XCTAssertEqual(try count(plain, in: text), sites, "a success message is more than one plain string")
    }

    // MARK: - Accepted

    func testValidCommandLinesAreAccepted() {
        let commandLines: [[String]] = [
            ["event", "list", "--fields", "startDate,endDate"],
            ["event", "list", "--fields", "startDate", "--include", "location"],
            ["event", "list", "--search", "x"],
            ["event", "list", "--search", "x", "--fields", "title,startDate"],
            // An empty search filters nothing, so it needs no title.
            ["event", "list", "--search", "", "--fields", "startDate"],
            ["reminder", "list", "--list", "l", "--search", "x", "--fields", "title,dueDate"],
            ["calendar", "list", "--fields", "id,title"],
            ["free", "--calendar", "c", "--fields", "startDate,endDate"],
            ["today", "--search", "x", "--fields", "title"],
            ["tomorrow", "--search", "x", "--fields", "title"],
            ["next", "--search", "x", "--fields", "title"],
            // Each flag alone is fine on a delete; only the pair is refused.
            ["event", "delete", "ID", "--fields", "id"],
            ["event", "delete", "ID", "--dry-run"],
            ["reminder", "delete", "ID", "--fields", "id"],
            ["reminder", "delete", "ID", "--dry-run"],
            ["calendar", "delete", "ID", "--fields", "id"],
            ["calendar", "delete", "ID", "--dry-run"],
        ]
        for arguments in commandLines {
            XCTAssertNoThrow(try Ekcli.parseAsRoot(arguments), "\(arguments)")
        }
    }

    /// What the README says of a repeated `--fields`.
    func testRepeatedFieldsKeepsOnlyTheLast() throws {
        let command = try XCTUnwrap(
            try Ekcli.parseAsRoot(["event", "list", "--fields", "title", "--fields", "startDate"]) as? ListEvents)
        XCTAssertEqual(command.selection.fields?.names, ["startDate"])
    }

    // MARK: - Rejected

    func testUnknownFieldIsRejected() {
        assertRejected(["event", "list", "--fields", "bogus"], mentioning: ["'bogus'", "hasRecurrenceRules"])
    }

    /// Searching a title the record leaves out would reveal it by probing.
    func testSearchWithoutTheTitleFieldIsRejected() {
        let commandLines: [[String]] = [
            ["event", "list", "--search", "x", "--fields", "startDate"],
            ["today", "--search", "x", "--fields", "startDate"],
            ["tomorrow", "--search", "x", "--fields", "startDate"],
            ["next", "--search", "x", "--fields", "startDate"],
            ["reminder", "list", "--list", "l", "--search", "x", "--fields", "dueDate"],
            // Only the title itself counts, not another field with "title" in its name.
            ["event", "list", "--search", "x", "--fields", "calendar.title"],
            ["reminder", "list", "--list", "l", "--search", "x", "--fields", "list.title"],
            // A searchable detail doesn't lift the rule.
            ["event", "list", "--search", "x", "--include", "notes", "--fields", "startDate"],
        ]
        for arguments in commandLines {
            assertRejected(arguments, mentioning: ["--search", "title"])
        }
    }

    /// The preview is what the user confirms, so it must show the whole record.
    func testNarrowedDeletePreviewIsRejected() {
        for noun in ["event", "reminder", "calendar"] {
            assertRejected(
                [noun, "delete", "ID", "--dry-run", "--fields", "id"], mentioning: ["--dry-run", "--fields"])
        }
    }

    // MARK: - Helpers

    private func count(_ pattern: String, in text: String) throws -> Int {
        try NSRegularExpression(pattern: pattern)
            .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // ekcliTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Help on one line, so that where it wraps doesn't matter.
    private func help(for command: ParsableCommand.Type) -> String {
        Ekcli.helpMessage(for: command)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    /// Checks the short message: the full one appends the usage, where every option name appears whatever went wrong.
    private func assertRejected(
        _ arguments: [String], mentioning texts: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try Ekcli.parseAsRoot(arguments), "\(arguments)", file: file, line: line) { error in
            XCTAssertEqual(Ekcli.exitCode(for: error), .validationFailure, "\(arguments)", file: file, line: line)
            let message = Ekcli.message(for: error)
            for text in texts {
                XCTAssertTrue(
                    message.contains(text), "\(arguments): no \"\(text)\" in: \(message)", file: file, line: line)
            }
        }
    }
}
