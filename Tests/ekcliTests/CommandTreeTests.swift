import ArgumentParser
import Foundation
import XCTest
import ekcliCore

@testable import ekcli

/// Every command without subcommands, with the path that reaches it.
func leafCommands(
    under parent: ParsableCommand.Type, path: [String] = []
) -> [(path: String, type: ParsableCommand.Type)] {
    // `subcommands` includes the ones in `groupedSubcommands`.
    parent.configuration.subcommands.flatMap { command -> [(path: String, type: ParsableCommand.Type)] in
        // An alias is a second path to a command, shown here ("add|create") so it can't keep an old name alive unseen.
        let names = [command._commandName] + command.configuration.aliases
        let commandPath = path + [names.joined(separator: "|")]
        if command.configuration.subcommands.isEmpty {
            return [(path: commandPath.joined(separator: " "), type: command)]
        }
        return leafCommands(under: command, path: commandPath)
    }
}

/// The 1.x command paths that moved when the CLI went noun first, old -> new. Written out here rather than read from
/// the sources, so the tests don't check a table against itself.
let movedCommandPaths: [String: String] = [
    "list calendars": "calendar list",
    "calendars": "calendar list",
    "list events": "event list",
    "events": "event list",
    "list reminders": "reminder list",
    "reminders": "reminder list",
    "show event": "event show",
    "show reminder": "reminder show",
    "add event": "event add",
    "add reminder": "reminder add",
    "update event": "event update",
    "update reminder": "reminder update",
    "delete event": "event delete",
    "delete reminder": "reminder delete",
    "complete reminder": "reminder complete",
    "calendar create": "calendar add",
]

/// The 2.0 command paths renamed since, old -> new. Written out here for the same reason.
let renamedCommandPaths: [String: String] = [
    "init": "install",
    "mcp init": "mcp install",
]

/// The `ek-cli` built together with the tests, next to their bundle.
let builtProgram = Bundle(for: CommandTreeTests.self).bundleURL
    .deletingLastPathComponent()
    .appendingPathComponent("ek-cli")

/// The shape of the command tree: which struct answers at which path, and what root help says about it. Nothing here
/// runs a command, which would read real Calendar data.
final class CommandTreeTests: XCTestCase {
    // MARK: - Tree

    /// Type names are strings so a struct mounted under the wrong noun (`event show` -> `ShowReminder`) fails too.
    func testCommandTreeIsNounFirst() {
        let expected = [
            "event list": "ListEvents",
            "event show": "ShowEvent",
            "event add": "AddEvent",
            "event update": "UpdateEvent",
            "event delete": "DeleteEvent",
            "reminder list": "ListReminders",
            "reminder show": "ShowReminder",
            "reminder add": "AddReminder",
            "reminder update": "UpdateReminder",
            "reminder delete": "DeleteReminder",
            "reminder complete": "CompleteReminder",
            "calendar list": "ListCalendars",
            "calendar add": "AddCalendar",
            "calendar update": "UpdateCalendar",
            "calendar delete": "DeleteCalendar",
            "alias set": "AliasSet",
            "alias remove": "AliasRemove",
            "alias list": "AliasList",
            "today": "Today",
            "tomorrow": "Tomorrow",
            "next": "Next",
            "free": "Free",
            "install": "InstallCommand",
            "uninstall": "UninstallCommand",
            "mcp install": "MCPInstallCommand",
            "mcp uninstall": "MCPUninstallCommand",
        ]
        let leaves = leafCommands(under: Ekcli.self).map { ($0.path, String(describing: $0.type)) }
        let actual = Dictionary(leaves, uniquingKeysWith: { "\($0) and \($1)" })

        let missing = expected.filter { actual[$0.key] != $0.value }
        let unexpected = actual.filter { expected[$0.key] != $0.value }
        XCTAssertEqual(
            actual, expected,
            "\nMissing: \(describe(missing))\nUnexpected: \(describe(unexpected))")
    }

    /// A default would run a command when only the noun was typed; `ek-cli` and `ek-cli event` print their help.
    func testNoCommandHasADefaultSubcommand() {
        let commands: [ParsableCommand.Type] = [Ekcli.self] + Ekcli.configuration.subcommands
        for command in commands {
            XCTAssertNil(command.configuration.defaultSubcommand, "\(command._commandName) has a default")
        }
    }

    /// `ek-cli mcp` runs by itself although it has a subcommand, which the tree of leaves above doesn't show.
    func testMCPServesByItselfAndHasInstall() throws {
        XCTAssertTrue(try Ekcli.parseAsRoot(["mcp"]) is MCPCommand)
        let install = try Ekcli.parseAsRoot(["mcp", "install", "--agent", "claude-desktop", "--dry-run"])
        XCTAssertEqual(String(describing: type(of: install)), "MCPInstallCommand")
    }

    func testUninstallTakesAnAgentAndADryRun() throws {
        let uninstall = try Ekcli.parseAsRoot(["uninstall", "--agent", "claude", "--dry-run"])
        XCTAssertEqual(String(describing: type(of: uninstall)), "UninstallCommand")
        XCTAssertNoThrow(
            try Ekcli.parseAsRoot(["uninstall", "--agent", "claude", "--scope", "project", "--dry-run"]))
    }

    func testMCPUninstallTakesAnAgentAndADryRun() throws {
        let uninstall = try Ekcli.parseAsRoot(["mcp", "uninstall", "--agent", "claude-desktop", "--dry-run"])
        XCTAssertEqual(String(describing: type(of: uninstall)), "MCPUninstallCommand")
    }

    // MARK: - Root help

    /// The four shortcuts are about events, which their names don't say, so root help gives them their own heading.
    func testRootHelpListsShortcutsInTheirOwnGroup() {
        let configuration = Ekcli.configuration
        XCTAssertEqual(
            configuration.ungroupedSubcommands.map { $0._commandName },
            ["event", "reminder", "calendar", "alias", "install", "uninstall", "mcp"])
        XCTAssertEqual(configuration.groupedSubcommands.map(\.name), ["Event shortcut"])
        XCTAssertEqual(
            configuration.groupedSubcommands.flatMap(\.subcommands).map { $0._commandName },
            ["today", "tomorrow", "next", "free"])
    }

    // MARK: - 1.x paths

    func testMovedCommandsTableIsComplete() {
        XCTAssertEqual(Ekcli.movedCommands, movedCommandPaths)
    }

    /// Without the hint the parser blames whatever it trips over first:
    /// `ek-cli add event --title x` says "Unknown option '--title'".
    func testEveryOldPathIsAnsweredWithItsNewPath() {
        for (old, new) in movedCommandPaths {
            let words = old.components(separatedBy: " ")
            for arguments in [words, words + ["--calendar", "work"]] {
                guard let error = Ekcli.movedError(for: arguments) else {
                    XCTFail("no hint for \(arguments)")
                    continue
                }
                let message = Ekcli.fullMessage(for: error)
                XCTAssertTrue(
                    message.contains("`ekctl \(old)` is now `ek-cli \(new)`"),
                    "wrong hint for \(arguments):\n\(message)")
                XCTAssertTrue(
                    message.contains("Coming from ekctl"),
                    "hint for \(arguments) doesn't point at the README:\n\(message)")
                XCTAssertEqual(Ekcli.exitCode(for: error).rawValue, 64, "\(arguments)")
            }
        }
    }

    /// A key that is also a live path would make that command unreachable.
    func testMovedCommandsPointAtCommandsThatExist() {
        let paths = Set(leafCommands(under: Ekcli.self).map(\.path))
        for (old, new) in Ekcli.movedCommands {
            XCTAssertTrue(paths.contains(new), "'\(old)' points at '\(new)', which is not a command")
            XCTAssertFalse(paths.contains(old), "'\(old)' is listed as moved but is still a command")
        }
    }

    /// Old words are fine as option values; a bare old verb (`list`) has no single new path, so the parser answers it.
    func testCurrentCommandLinesGetNoHint() {
        let commandLines: [[String]] = [
            [],
            ["--version"],
            ["--help"],
            ["today"],
            ["event", "list"],
            ["event", "list", "--calendar", "events"],
            ["reminder", "list", "--list", "reminders"],
            ["calendar", "list"],
            ["calendar", "add", "--title", "create"],
            ["calendar", "delete", "X"],
            ["alias", "list"],
            ["list"],
            ["help", "event"],
            ["install", "--agent", "claude"],
            ["uninstall"],
            ["mcp", "install", "--dry-run"],
            ["mcp", "uninstall"],
            ["mcp"],
        ]
        for arguments in commandLines {
            if let error = Ekcli.movedError(for: arguments) {
                XCTFail("unexpected hint for \(arguments): \(Ekcli.fullMessage(for: error))")
            }
        }
    }

    /// The tests above call `movedError` themselves and would pass if the entry point didn't; only running the program
    /// shows it does. The old path stops it before any command runs, hint or not, so this reads no Calendar data.
    func testProgramAnswersAnOldPathWithTheHint() throws {
        let program = Process()
        program.executableURL = builtProgram
        program.arguments = ["list", "events", "--calendar", "work"]
        let output = Pipe()
        let errors = Pipe()
        program.standardOutput = output
        program.standardError = errors
        try program.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        program.waitUntilExit()

        XCTAssertEqual(program.terminationStatus, 64)
        XCTAssertTrue(printed.isEmpty, "nothing belongs on stdout")
        XCTAssertTrue(
            complaint.contains("`ekctl list events` is now `ek-cli event list`"),
            "stderr doesn't carry the hint:\n\(complaint)")
    }

    // MARK: - Renamed 2.0 paths

    func testRenamedCommandsTableIsComplete() {
        XCTAssertEqual(Ekcli.renamedCommands, renamedCommandPaths)
    }

    /// These were ek-cli's own names, so the hint says nothing about ekctl or about moving from it.
    func testEveryRenamedPathIsAnsweredWithItsNewPath() {
        for (old, new) in renamedCommandPaths {
            let words = old.components(separatedBy: " ")
            for arguments in [words, words + ["--agent", "claude"], words + ["--dry-run"]] {
                guard let error = Ekcli.movedError(for: arguments) else {
                    XCTFail("no hint for \(arguments)")
                    continue
                }
                // The whole message: nothing about ekctl or the README belongs in it.
                XCTAssertEqual(Ekcli.message(for: error), "`ek-cli \(old)` is now `ek-cli \(new)`.", "\(arguments)")
                XCTAssertEqual(Ekcli.exitCode(for: error).rawValue, 64, "\(arguments)")
            }
        }
    }

    func testRenamedCommandsPointAtCommandsThatExist() {
        let paths = Set(leafCommands(under: Ekcli.self).map(\.path))
        for (old, new) in renamedCommandPaths {
            XCTAssertTrue(paths.contains(new), "'\(old)' points at '\(new)', which is not a command")
            XCTAssertFalse(paths.contains(old), "'\(old)' is listed as renamed but is still a command")
        }
    }

    /// As above, shown by the program itself. The home is a temp one: a program without the hint would install there.
    func testProgramAnswersARenamedPathWithTheHint() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ek-cli-renamed-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }

        let result = try XCTUnwrap(
            ProcessRunner.run(
                builtProgram, arguments: ["init", "--agent", "claude"],
                environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": home.path], timeout: 30),
            "didn't start, or didn't end in time")
        let complaint = try XCTUnwrap(String(bytes: result.stderr, encoding: .utf8))

        XCTAssertEqual(result.status, 64)
        XCTAssertTrue(result.stdout.isEmpty, "nothing belongs on stdout")
        XCTAssertTrue(
            complaint.contains("`ek-cli init` is now `ek-cli install`."),
            "stderr doesn't carry the hint:\n\(complaint)")
    }

    // MARK: - Stale paths in the sources

    /// Error messages, help and comments that name an old path send people (and
    /// agents, which paste the suggestion) to a command that is gone.
    func testSourcesNameNoOldCommandPath() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // ekcliTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try FileManager.default.subpathsOfDirectory(atPath: sources.path)
            .filter { $0.hasSuffix(".swift") }
            .sorted()
        for target in ["ekcli/", "ekcliCore/"] {
            XCTAssertTrue(
                files.contains { $0.hasPrefix(target) },
                "no Swift files found under Sources/\(target); the check would pass vacuously")
        }

        for name in files {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            let mentions = try oldPathMentions(in: text)
            XCTAssertTrue(
                mentions.isEmpty,
                "Sources/\(name) names \(mentions.count) old command path(s):\n"
                    + mentions.map { "  …\($0)…" }.joined(separator: "\n"))
        }
    }

    /// With clean sources the check above can't show it still detects anything, so its scanner is pinned on samples.
    func testOldPathScannerCatchesMentionsAndIgnoresLookalikes() throws {
        let stale = [
            "\"Run `ek-cli list calendars` to find one.\"",
            "/// `update event --alarms 1h` parsed to `[]`",
            "    // left unset, as it always was on `add\n    // event`: scripts pass",
            "(the startDate shown by list events)",
            "ek-cli calendar create --title X",
            "ek-cli events --calendar work",
            "ekctl events --calendar work",
            "Run `ek-cli init --agent claude`",
            "register it with `ek-cli mcp init`",
            "see `mcp init` for that",
        ]
        for sample in stale {
            XCTAssertEqual(try oldPathMentions(in: sample).count, 1, "should be flagged once: \(sample)")
        }

        let fine = [
            "\"list events\": \"event list\",",
            "\"calendar create\": \"calendar add\",",
            "\"events\": \"event list\",",
            "\"`ekctl \\(old)` is now `ek-cli \\(new)`. Other defaults changed in 2.0 too",
            "\"Failed to update event: \\(error)\"",
            "\"Failed to delete reminder: \\(error)\"",
            "func createCalendar(title: String)",
            "`ek-cli event list` and `calendar add`",
            "ek-cli event list --calendar work",
            "\"init\": \"install\",",
            "\"mcp init\": \"mcp install\",",
            "`ek-cli install` and `ek-cli mcp install`",
            "a bare `init` is the Swift initializer",
            "self.init(rawValue:)",
            "\"`ek-cli \\(old)` is now `ek-cli \\(new)`.\"",
        ]
        for sample in fine {
            XCTAssertEqual(try oldPathMentions(in: sample), [], "should not be flagged: \(sample)")
        }
    }
}

// MARK: - Helpers

extension CommandTreeTests {
    private func describe(_ commands: [String: String]) -> String {
        commands.map { "\($0.key) -> \($0.value)" }.sorted().joined(separator: ", ")
    }

    /// Each place `source` names an old path, with some text around it. Comment markers and line breaks are removed
    /// first, so a path wrapped across two comment lines is still found.
    private func oldPathMentions(in source: String) throws -> [String] {
        let text = source.components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: "^\\s*(?:///?)?", with: "", options: .regularExpression) }
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        let oldPaths = Array(movedCommandPaths.keys) + Array(renamedCommandPaths.keys)
        let twoWord = oldPaths.filter { $0.contains(" ") }.sorted()
        // Not after a backtick alone: `init` is also the Swift initializer.
        let oneWord = oldPaths.filter { !$0.contains(" ") }.sorted()
        let listPaths = twoWord.filter { $0.hasPrefix("list ") }
        let pattern = [
            "(?:(?:ek-cli|ekctl) |`)(?:\(twoWord.joined(separator: "|")))",
            "\\b(?:ek-cli|ekctl) (?:\(oneWord.joined(separator: "|")))\\b",
            // Unlike "update event", "list events" isn't used as plain English here, so it counts without a prefix.
            // A quoted "list events" is a lookup key for the old path, not a mention of it.
            "(?<!\")(?:\(listPaths.joined(separator: "|")))",
        ].joined(separator: "|")

        let regex = try NSRegularExpression(pattern: pattern)
        let whole = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map {
            let start = max(0, $0.range.location - 30)
            let end = min(whole.length, $0.range.location + $0.range.length + 30)
            return whole.substring(with: NSRange(location: start, length: end - start))
        }
    }
}
