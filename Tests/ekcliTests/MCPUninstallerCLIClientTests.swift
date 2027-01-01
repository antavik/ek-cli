import Foundation
import XCTest

@testable import ekcliCore

/// Uninstall for the clients whose own program removes the entry: Claude Code and Codex.
final class MCPUninstallerCLIClientTests: MCPInstallerTestCase {
    private let claude = MCPClient.agent(.claude)
    private let codex = MCPClient.agent(.codex)

    private let claudeRemove = ["mcp", "remove", "--scope", "user", "ek-cli"]
    private let codexRemove = ["mcp", "remove", "ek-cli"]
    private let codexGet = ["mcp", "get", "ek-cli", "--json"]
    private var claudeConfig: URL { home.appendingPathComponent(".claude.json") }

    private typealias Answers = [(label: String, result: ProcessResult?)]

    // MARK: - Helpers

    /// The row, checked for what holds for every row of these two clients.
    private func uninstall(
        _ client: MCPClient, lenient: Bool = false, dryRun: Bool, _ label: String, line: UInt = #line
    ) throws -> MCPInstallResult {
        let results = installer().uninstall(clients: [client], lenient: lenient, dryRun: dryRun)
        XCTAssertEqual(results.map(\.client), [client], label, line: line)
        let row = try XCTUnwrap(results.first, label, line: line)
        XCTAssertNil(row.path, "\(label): ek-cli edits no file", line: line)
        XCTAssertNil(row.backupPath, "\(label): ek-cli makes no backup", line: line)
        if row.action == .failed {
            XCTAssertNil(row.note, "\(label): a failed row has only its error", line: line)
        } else {
            XCTAssertNil(row.error, label, line: line)
        }
        return row
    }

    /// A dry run and then a real one. Both report the same, write nothing and run only `calls`, though a remove would
    /// work.
    private func assertLeftAlone(
        _ client: MCPClient, lenient: Bool = false, _ action: MCPInstallResult.Action, error: String? = nil,
        errorParts: [String] = [], note: String? = nil, calls: [[String]] = [], _ label: String, line: UInt = #line
    ) throws {
        clis.allowsRemove = true
        for dryRun in [true, false] {
            let label = "\(label), dry run \(dryRun)"
            let earlier = clis.calls.count
            try assertNothingWritten(label, line: line) {
                let row = try uninstall(client, lenient: lenient, dryRun: dryRun, label, line: line)
                XCTAssertEqual(row.action, action, "\(label): \(row.error ?? "")", line: line)
                XCTAssertEqual(row.note, note, label, line: line)
                if let error { XCTAssertEqual(row.error, error, label, line: line) }
                if !errorParts.isEmpty { assertError(of: row, contains: errorParts, label, line: line) }
            }
            XCTAssertEqual(clis.calls.dropFirst(earlier).map(\.arguments), calls, label, line: line)
        }
    }

    /// A dry run that only looks, then a real one that has the program remove the entry, once. `extra` is the note's
    /// part about what else the entry had.
    private func assertRemoved(
        _ client: MCPClient, extra: String? = nil, _ label: String, line: UInt = #line
    ) throws {
        clis.allowsRemove = true
        let isCodex = client == codex
        try assertNothingWritten("\(label), dry run", line: line) {
            let row = try uninstall(client, dryRun: true, "\(label), dry run", line: line)
            XCTAssertEqual(row.action, .wouldUninstall, "\(label): \(row.error ?? "")", line: line)
            XCTAssertEqual(row.note, extra, "\(label), dry run", line: line)
        }
        let looks = isCodex ? [codexGet] : []
        XCTAssertEqual(clis.calls.map(\.arguments), looks, "\(label), dry run", line: line)

        let row = try uninstall(client, dryRun: false, label, line: line)

        XCTAssertEqual(row.action, .uninstalled, "\(label): \(row.error ?? "")", line: line)
        let restart = "Restart \(client.displayName) to unload the server."
        XCTAssertEqual(row.note, [restart, extra].compactMap { $0 }.joined(separator: " "), label, line: line)
        XCTAssertEqual(
            clis.calls.dropFirst(looks.count).map(\.arguments),
            isCodex ? [codexGet, codexRemove, codexGet] : [claudeRemove], label, line: line)
        let program = bin.appendingPathComponent(isCodex ? "codex" : "claude").path
        XCTAssertEqual(Set(clis.calls.map(\.program)), [program], label, line: line)
    }

    /// A real run whose remove is run, once, and doesn't lead to `uninstalled`.
    private func assertRemoveFails(
        _ client: MCPClient, errorStart: String = "", errorParts: [String], _ label: String, line: UInt = #line
    ) throws {
        clis.allowsRemove = true
        let row = try uninstall(client, dryRun: false, label, line: line)
        XCTAssertEqual(row.action, .failed, label, line: line)
        let error = row.error ?? ""
        XCTAssertTrue(error.hasPrefix(errorStart), "\(label): \(error)", line: line)
        assertError(of: row, contains: errorParts, label, line: line)
        XCTAssertEqual(
            clis.removes.map(\.arguments), [client == codex ? codexRemove : claudeRemove], label, line: line)
    }

    // MARK: - Both

    /// The entry decides, not the exit status.
    func testRemoveThatFailsAfterItsEffectIsUninstalled() throws {
        let answers: Answers = [
            ("status 1", FakeCLIs.result(1, stderr: "cannot refresh the cache")), ("no result", nil),
        ]
        for (label, result) in answers {
            try setUpClaude(entry: ownEntry)
            clis.onRemove = .effective(result)
            try assertRemoved(claude, "Claude Code, \(label)")

            try setUpCodex(entry: ownCommand)
            clis.onRemove = .effective(result)
            try assertRemoved(codex, "Codex, \(label)")
        }
    }

    // MARK: - Claude Code

    private var ownEntry: String { #"{"type": "stdio", "command": "\#(executable)", "args": ["mcp"]}"# }
    private let otherServer = #""web": {"type": "http", "url": "https://example.com/mcp"}"#

    /// A new home with `entry` in Claude Code's config, beside another server and a setting.
    private func setUpClaude(entry: String, isOnPath: Bool = true) throws {
        try resetSandbox()
        if isOnPath { try addProgram("claude") }
        try write(#"{"count": 3, "mcpServers": {\#(otherServer), "ek-cli": \#(entry)}}"#, to: claudeConfig)
    }

    /// The file answers, so the program isn't needed.
    func testClaudeConfigWithoutTheEntryIsAbsent() throws {
        let configs = [
            nil, "{}", #"{"mcpServers": {}}"#, #"{"mcpServers": {\#(otherServer)}}"#,
            #"{"projects": {"/work": {"mcpServers": {"ek-cli": \#(ownEntry)}}}}"#,
        ]
        for (config, isOnPath) in configs.flatMap({ [($0, true), ($0, false)] }) {
            try resetSandbox()
            if isOnPath { try addProgram("claude") }
            if let config { try write(config, to: claudeConfig) }
            try assertLeftAlone(claude, .absent, "\(config ?? "no file"), on PATH \(isOnPath)")
        }
    }

    func testClaudeConfigThatCannotBeReadFails() throws {
        for isOnPath in [true, false] {
            try setUpClaude(entry: ownEntry, isOnPath: isOnPath)
            environment["CLAUDE_CONFIG_DIR"] = "my-config"
            try assertLeftAlone(
                claude, .failed, errorParts: ["CLAUDE_CONFIG_DIR", "my-config"], "relative, on PATH \(isOnPath)")

            try setUpClaude(entry: "{", isOnPath: isOnPath)
            try assertLeftAlone(
                claude, .failed, error: "\(claudeConfig.path) is not valid JSON.", "invalid, on PATH \(isOnPath)")

            // Valid JSON of another shape may hide an entry, so it is not `absent` either.
            for config in ["[]", #"{"mcpServers": []}"#, #"{"mcpServers": {"ek-cli": "x"}}"#] {
                try resetSandbox()
                if isOnPath { try addProgram("claude") }
                try write(config, to: claudeConfig)
                try assertLeftAlone(
                    claude, .failed, errorParts: [claudeConfig.path], "\(config), on PATH \(isOnPath)")
            }
        }
    }

    func testClaudeEntryOfAnotherServerIsLeft() throws {
        let entries = [
            #"{"type": "http", "url": "http://localhost:8000/mcp"}"#,
            #"{"type": "http", "command": "\#(executable)", "args": ["mcp"]}"#,
            #"{"url": "http://localhost:8000/mcp", "command": "\#(executable)", "args": ["mcp"]}"#,
            #"{"type": "stdio", "command": "/usr/bin/python3", "args": ["mcp"]}"#,
            #"{"type": "stdio", "command": "\#(executable)", "args": ["serve"]}"#,
        ]
        for (entry, isOnPath) in entries.flatMap({ [($0, true), ($0, false)] }) {
            try setUpClaude(entry: entry, isOnPath: isOnPath)
            let expected =
                "Claude Code has an ek-cli entry in \(claudeConfig.path) that does not start ek-cli as an MCP server, "
                + "so ek-cli left it. To remove it, run `claude mcp remove --scope user ek-cli`."
            try assertLeftAlone(claude, .failed, error: expected, "\(entry), on PATH \(isOnPath)")
        }
    }

    /// `lenient` is about Codex alone: here the entry is known to be there.
    func testClaudeEntryWithoutTheProgramFails() throws {
        for lenient in [true, false] {
            try setUpClaude(entry: ownEntry, isOnPath: false)
            try assertLeftAlone(
                claude, lenient: lenient, .failed,
                error: "Claude Code is changed through its claude program, which isn't in any directory on PATH. "
                    + "Where it is, run: `claude mcp remove --scope user ek-cli`",
                "lenient \(lenient)")
        }
    }

    /// Also an ek-cli that isn't the one being run, such as one from before a move to Homebrew.
    func testClaudeEntryIsRemovedByTheProgram() throws {
        for command in [executable, "/usr/local/bin/ek-cli"] {
            try setUpClaude(entry: #"{"type": "stdio", "command": "\#(command)", "args": ["mcp"]}"#)
            try assertRemoved(claude, command)
            let left = try JSONSerialization.jsonObject(with: Data(contentsOf: claudeConfig)) as? NSDictionary
            let expected: NSDictionary = [
                "count": 3, "mcpServers": ["web": ["type": "http", "url": "https://example.com/mcp"]],
            ]
            XCTAssertEqual(left, expected, command)
        }
    }

    func testClaudeConfigDirectoryFromTheEnvironment() throws {
        try setUpClaude(entry: #"{"command": "/usr/bin/python3", "args": ["server.py"]}"#)
        let directory = root.appendingPathComponent("claude-config")
        environment["CLAUDE_CONFIG_DIR"] = directory.path
        // Not the file in use, so what it says doesn't matter.
        let unused = try text(at: claudeConfig)
        try assertLeftAlone(claude, .absent, "no file in the directory")

        try write(
            #"{"mcpServers": {"ek-cli": \#(ownEntry)}}"#, to: directory.appendingPathComponent(".claude.json"))
        try assertRemoved(claude, "entry in the directory")
        XCTAssertEqual(try text(at: claudeConfig), unused)
    }

    /// ek-cli doesn't take the entry out of the file itself either.
    func testClaudeRemoveWithoutEffectFails() throws {
        let answers: [(label: String, result: ProcessResult?, said: String)] = [
            ("status 0", FakeCLIs.result(0, stderr: "quokka"), "quokka"),
            ("status 1", FakeCLIs.result(1, stderr: "quokka"), "quokka"),
            ("silent", FakeCLIs.result(0), "claude exited with status 0"),
            ("no result", nil, "claude could not be started"),
        ]
        for (label, result, said) in answers {
            try setUpClaude(entry: ownEntry)
            clis.onRemove = .fixed(result)
            try assertNothingWritten(label) {
                try assertRemoveFails(
                    claude,
                    errorStart: "Claude Code still has the ek-cli entry after "
                        + "`claude mcp remove --scope user ek-cli`; run it by hand to see why. ",
                    errorParts: [said], label)
            }
        }
    }

    func testClaudeConfigThatCannotBeReadAfterTheRemoveFails() throws {
        try setUpClaude(entry: ownEntry)
        let config = claudeConfig.path
        clis.onRemove = .custom {
            _ = FileManager.default.createFile(atPath: config, contents: Data("{".utf8))
            return FakeCLIs.result(0)
        }
        try assertRemoveFails(claude, errorParts: ["\(config) is not valid JSON."], "invalid afterwards")
    }

    /// There is no backup, so the note says what is lost. A value can be a secret: only the keys are named.
    func testClaudeNoteNamesWhatElseTheEntryHad() throws {
        let cases: [(keys: String, note: String?)] = [
            (#""env": {"A": "b"}, "cwd": "/x""#, "The entry also had: cwd, env."),
            (#""env": {"TOKEN": "hunter2"}"#, "The entry also had: env."),
            (#""timeout": 0, "headers": ["a"], "always": false"#, "The entry also had: always, headers, timeout."),
            (#""env": {}, "cwd": "/x", "headers": []"#, "The entry also had: cwd."),
            (#""env": {}, "headers": [], "cwd": "", "timeout": null"#, nil),
        ]
        for (keys, note) in cases {
            try setUpClaude(
                entry: #"{"type": "stdio", "command": "\#(executable)", "args": ["mcp"], \#(keys)}"#)
            try assertRemoved(claude, extra: note, keys)
        }
    }
}

// MARK: - Codex

extension MCPUninstallerCLIClientTests {
    /// A new home with Codex and, unless nil, its entry.
    private func setUpCodex(entry: [String]?) throws {
        try resetSandbox()
        try addProgram("codex")
        clis.codexEntry = entry
    }

    private var ownCommand: [String] { [executable, "mcp"] }

    /// What `codex mcp get` prints for an entry with this transport.
    private func codexAnswer(_ transport: String) -> ProcessResult {
        FakeCLIs.result(0, stdout: #"{"name": "ek-cli", "enabled": true, "transport": \#(transport)}"#)
    }

    /// Anything but an entry or a clear "no such server".
    private var unreadableAnswers: Answers {
        [
            ("other error", FakeCLIs.result(1, stderr: "Error: config.toml is invalid")),
            ("not JSON", FakeCLIs.result(0, stdout: "ek-cli: enabled")),
            ("not started", nil),
        ]
    }

    /// Only the program can tell. With `--agent all` that is no failure, and worth a note only if Codex is there.
    func testCodexWithoutTheProgram() throws {
        let advice =
            "Codex's codex program isn't in any directory on PATH, so ek-cli can't tell whether Codex has an entry. "
            + "Where it is, run: `codex mcp remove ek-cli`"
        let cases: [(made: String?, codexHome: String?, hasDirectory: Bool)] = [
            (nil, nil, false), ("home/.codex", nil, true), ("codex-home", "codex-home", true),
            ("home/.codex", "codex-home", false),
        ]
        for (made, codexHome, hasDirectory) in cases {
            try resetSandbox()
            if let made { try makeDirectory(root.appendingPathComponent(made)) }
            environment["CODEX_HOME"] = codexHome.map { root.appendingPathComponent($0).path }
            let label = "directory \(made ?? "none"), CODEX_HOME \(codexHome ?? "unset")"
            try assertLeftAlone(
                codex, lenient: true, .skipped, note: hasDirectory ? advice : nil, "\(label), lenient")
            try assertLeftAlone(codex, lenient: false, .failed, error: advice, label)
        }
    }

    func testCodexWithoutTheEntryIsAbsent() throws {
        for lenient in [true, false] {
            try setUpCodex(entry: nil)
            try assertLeftAlone(codex, lenient: lenient, .absent, calls: [codexGet], "lenient \(lenient)")
        }
    }

    /// `lenient` doesn't excuse a Codex that was asked.
    func testCodexAnswerThatIsNotUnderstoodFails() throws {
        for (label, result) in unreadableAnswers {
            for lenient in [true, false] {
                try setUpCodex(entry: ownCommand)
                clis.onGet = .fixed(result)
                try assertLeftAlone(
                    codex, lenient: lenient, .failed, errorParts: ["Cannot tell whether Codex already has an ek-cli"],
                    calls: [codexGet], "\(label), lenient \(lenient)")
            }
        }
    }

    func testRelativeCodexHomeFails() throws {
        try setUpCodex(entry: ownCommand)
        environment["CODEX_HOME"] = "my-codex"
        try assertLeftAlone(codex, .failed, errorParts: ["CODEX_HOME", "my-codex"], "relative")
    }

    func testCodexEntryOfAnotherServerIsLeft() throws {
        let expected =
            "Codex has an ek-cli entry that does not start ek-cli as an MCP server, so ek-cli left it. To remove it, "
            + "run `codex mcp remove ek-cli`."
        for entry in [["/usr/bin/python3", "mcp"], [executable, "serve"]] {
            try setUpCodex(entry: entry)
            try assertLeftAlone(codex, .failed, error: expected, calls: [codexGet], "\(entry)")
        }
        try setUpCodex(entry: nil)
        clis.onGet = .fixed(codexAnswer(#"{"type": "streamable_http", "url": "http://localhost:8000/mcp"}"#))
        try assertLeftAlone(codex, .failed, error: expected, calls: [codexGet], "server at a URL")
    }

    func testCodexEntryIsRemovedByTheProgram() throws {
        for command in [executable, "/usr/local/bin/ek-cli"] {
            try setUpCodex(entry: [command, "mcp"])
            try assertRemoved(codex, command)
            XCTAssertNil(clis.codexEntry, command)
        }
    }

    /// Whichever entry is there afterwards: one from a project's config can be another server.
    func testCodexEntryThatIsStillThereFails() throws {
        let quokka = FakeCLIs.result(1, stderr: "quokka")
        let cases: [(label: String, onRemove: FakeCLIs.Answer, after: FakeCLIs.Answer?, said: String)] = [
            ("status 0", .fixed(FakeCLIs.result(0)), nil, "codex exited with status 0"),
            ("status 1", .fixed(quokka), nil, "quokka"),
            ("no result", .fixed(nil), nil, "codex could not be started"),
            (
                "same entry from elsewhere", .effective(quokka),
                .fixed(codexAnswer(#"{"type": "stdio", "command": "\#(executable)", "args": ["mcp"]}"#)), "quokka"
            ),
            (
                "other entry from elsewhere", .effective(quokka),
                .fixed(codexAnswer(#"{"type": "stdio", "command": "/usr/bin/python3", "args": ["a.py"]}"#)), "quokka"
            ),
        ]
        for (label, onRemove, after, said) in cases {
            try setUpCodex(entry: ownCommand)
            clis.onRemove = onRemove
            clis.onGetAfterRemove = after
            try assertRemoveFails(
                codex,
                errorStart: "Codex still has an ek-cli entry after `codex mcp remove ek-cli`. It may come from a "
                    + "project or profile config, which that command does not change. ",
                errorParts: [said], label)
            XCTAssertEqual(clis.calls.map(\.arguments), [codexGet, codexRemove, codexGet], label)
        }
    }

    func testCodexAnswerAfterTheRemoveThatIsNotUnderstoodFails() throws {
        for (label, result) in unreadableAnswers {
            try setUpCodex(entry: ownCommand)
            clis.onGetAfterRemove = .fixed(result)
            try assertRemoveFails(codex, errorStart: "Cannot tell whether Codex", errorParts: [], label)
        }
    }

    func testCodexNoteNamesTheEnvironment() throws {
        let cases: [(environment: [String: String]?, note: String?)] = [
            (["A": "b"], "The entry also had: env."), ([:], nil), (nil, nil),
        ]
        for (environment, note) in cases {
            try setUpCodex(entry: ownCommand)
            clis.codexEnv = environment
            try assertRemoved(codex, extra: note, "\(environment.map { "\($0)" } ?? "null")")
        }
    }
}
