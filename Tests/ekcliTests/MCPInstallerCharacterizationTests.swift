import Foundation
import XCTest

@testable import ekcliCore

/// What install decides about an existing entry, and where its errors point, in the cases the other installer tests leave
/// open. Claude Code, Codex and OpenCode each have their own rule for an entry that counts as ek-cli's, and sharing the
/// lookup between install and uninstall must not merge them.
final class MCPInstallerCharacterizationTests: MCPInstallerTestCase {
    private let byHand = "add the server by hand"

    /// The entry's keys that start this ek-cli, for a client that has the program and its arguments apart.
    private var matchingKeys: String { #""command": "\#(executable)", "args": ["mcp"]"# }
    /// The same for OpenCode, which has them in one array.
    private var matchingArray: String { #""command": ["\#(executable)", "mcp"]"# }

    private var claudeDesktopConfig: URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    private func assertUnchanged(_ client: MCPClient, _ label: String, line: UInt = #line) throws {
        try assertNothingWritten(label, line: line) {
            let row = try install(client, line: line)
            XCTAssertEqual(row.action, .unchanged, "\(label): \(row.error ?? "")", line: line)
        }
        XCTAssertEqual(clis.adds, [], label, line: line)
    }

    /// Returns the error, which says that there is a different entry.
    private func differentEntryError(_ client: MCPClient, _ label: String, line: UInt = #line) throws -> String {
        var error = ""
        try assertNothingWritten(label, line: line) {
            let row = try install(client, line: line)
            XCTAssertEqual(row.action, .failed, label, line: line)
            assertError(of: row, contains: ["already has a different ek-cli entry"], label, line: line)
            error = row.error ?? ""
        }
        XCTAssertEqual(clis.adds, [], label, line: line)
        return error
    }

    // MARK: - Claude Code

    private func setUpClaude(entry: String) throws {
        try resetSandbox()
        try addProgram("claude")
        try write(#"{"mcpServers": {"ek-cli": \#(entry)}}"#, to: clis.claudeConfig)
    }

    /// Only `type` tells a server at a URL from a program here. OpenCode and the config-file clients look at `url`.
    func testClaudeEntryWithAURLButNoTypeIsUnchanged() throws {
        try setUpClaude(entry: #"{"url": "http://localhost:8000/mcp", \#(matchingKeys)}"#)
        try assertUnchanged(.agent(.claude), "url without a type")
    }

    func testDifferentClaudeEntryErrorNamesTheFile() throws {
        try setUpClaude(entry: #"{"type": "http", \#(matchingKeys)}"#)
        let error = try differentEntryError(.agent(.claude), "type http")
        XCTAssertTrue(error.contains(clis.claudeConfig.path), error)
    }

    // MARK: - Codex

    /// Not even `type` or `url` counts, as long as the command and the arguments match.
    func testCodexTransportIsJudgedOnlyByCommandAndArguments() throws {
        let otherKeys = [
            #""type": "stdio", "env": {"TZ": "UTC"}, "cwd": "/tmp""#,
            #""type": "streamable_http""#,
            #""url": "http://localhost:8000/mcp""#,
        ]
        for keys in otherKeys {
            try resetSandbox()
            try addProgram("codex")
            clis.onGet = .fixed(
                FakeCLIs.result(0, stdout: #"{"name": "ek-cli", "transport": {\#(keys), \#(matchingKeys)}}"#))
            try assertUnchanged(.agent(.codex), keys)
        }
    }

    // MARK: - OpenCode

    private func opencodeFile(_ name: String) -> URL { clis.opencodeDirectory.appendingPathComponent(name) }

    private func setUpOpenCode(_ files: [String: String]) throws {
        try resetSandbox()
        try addProgram("opencode")
        for (name, config) in files { try write(config, to: opencodeFile(name)) }
    }

    /// `entry` in each of the two places it can be in.
    private func opencodeConfigs(entry: String) -> [String] {
        [#"{"mcp": {"servers": {"ek-cli": \#(entry)}}}"#, #"{"mcp": {"ek-cli": \#(entry)}}"#]
    }

    func testOpenCodeEntryWithoutTypeLocalIsUnchanged() throws {
        for entry in ["{\(matchingArray)}", #"{"type": "stdio", \#(matchingArray)}"#] {
            for config in opencodeConfigs(entry: entry) {
                try setUpOpenCode(["opencode.json": config])
                try assertUnchanged(.agent(.opencode), config)
            }
        }
    }

    /// Either of `type` and `url` is enough to make it a server at a URL.
    func testOpenCodeRemoteEntryWithAMatchingCommandIsDifferent() throws {
        let entries = [
            #"{"type": "remote", \#(matchingArray)}"#,
            #"{"type": "local", "url": "http://localhost:8000/mcp", \#(matchingArray)}"#,
            #"{"url": "http://localhost:8000/mcp", \#(matchingArray)}"#,
        ]
        for config in entries.flatMap(opencodeConfigs) {
            try setUpOpenCode(["opencode.json": config])
            let error = try differentEntryError(.agent(.opencode), config)
            XCTAssertTrue(error.contains(opencodeFile("opencode.json").path), "\(config): \(error)")
        }
    }

    func testOpenCodeValueThatIsNotAnObjectIsADifferentEntry() throws {
        for config in [#""ek-cli mcp""#, #"["ek-cli", "mcp"]"#, "null"].flatMap(opencodeConfigs) {
            try setUpOpenCode(["opencode.json": config])
            let error = try differentEntryError(.agent(.opencode), config)
            XCTAssertTrue(error.contains(opencodeFile("opencode.json").path), "\(config): \(error)")
        }
    }

    /// The file named is the one with the entry that differs, not the first one that has an entry.
    func testDifferentOpenCodeEntryErrorNamesItsOwnFile() throws {
        let same = "{\(matchingArray)}"
        let old = #"{"command": ["/old/ek-cli", "mcp"]}"#
        for (sameConfig, oldConfig) in zip(opencodeConfigs(entry: same), opencodeConfigs(entry: old)) {
            for (name, other) in [("opencode.json", "opencode.jsonc"), ("opencode.jsonc", "opencode.json")] {
                let label = "\(name) differs: \(oldConfig)"
                try setUpOpenCode([name: oldConfig, other: sameConfig])
                let error = try differentEntryError(.agent(.opencode), label)
                // One path begins with the other, so the longer one has to be looked for as well.
                XCTAssertTrue(error.contains(opencodeFile("opencode.json").path), "\(label): \(error)")
                XCTAssertEqual(
                    error.contains(opencodeFile("opencode.jsonc").path), name == "opencode.jsonc",
                    "\(label): \(error)")
            }
        }
    }

    func testMatchingOpenCodeEntriesInBothPlacesOfOneFileAreUnchanged() throws {
        let entry = #"{"type": "local", \#(matchingArray)}"#
        try setUpOpenCode(["opencode.json": #"{"mcp": {"servers": {"ek-cli": \#(entry)}, "ek-cli": \#(entry)}}"#])
        try assertUnchanged(.agent(.opencode), "both places")
    }

    // MARK: - Commands for a different entry

    /// Claude Code refuses to add a server whose name is taken, so its entry has to go first.
    func testOnlyClaudeIsToldToRemoveTheDifferentEntryFirst() throws {
        try setUpClaude(entry: #"{"command": "/old/ek-cli", "args": ["mcp"]}"#)
        let claude = try differentEntryError(.agent(.claude), "claude")
        let remove = try XCTUnwrap(claude.range(of: "claude mcp remove --scope user ek-cli"), claude)
        let add = try XCTUnwrap(claude.range(of: "claude mcp add-json --scope user ek-cli "), claude)
        XCTAssertLessThan(remove.lowerBound, add.lowerBound, "the order to run them in: \(claude)")

        try resetSandbox()
        try addProgram("codex")
        clis.codexEntry = ["/old/ek-cli", "mcp"]
        let codex = try differentEntryError(.agent(.codex), "codex")
        XCTAssertTrue(codex.contains("codex mcp add ek-cli -- \(executable) mcp"), codex)
        XCTAssertFalse(codex.contains("mcp remove"), codex)

        try setUpOpenCode(["opencode.json": #"{"mcp": {"ek-cli": {"command": ["/old/ek-cli", "mcp"]}}}"#])
        let opencode = try differentEntryError(.agent(.opencode), "opencode")
        XCTAssertTrue(opencode.contains("opencode mcp add --global ek-cli -- \(executable) mcp"), opencode)
        XCTAssertFalse(opencode.contains("mcp remove"), opencode)
    }

    // MARK: - Config files

    /// The error of a failed install, which a dry run gives in the same words.
    private func claudeDesktopError(_ label: String, line: UInt = #line) throws -> String {
        var errors: [String] = []
        for dryRun in [true, false] {
            try assertNothingWritten("\(label), dry run \(dryRun)", line: line) {
                let row = try install(.claudeDesktop, dryRun: dryRun, line: line)
                XCTAssertEqual(row.action, .failed, "\(label), dry run \(dryRun)", line: line)
                errors.append(try XCTUnwrap(row.error, label, line: line))
            }
        }
        XCTAssertEqual(errors[0], errors[1], "\(label): a dry run words it differently", line: line)
        return errors[1]
    }

    func testConfigThatCannotBeUsedShowsWhatToAddByHand() throws {
        let snippet = #"{"mcpServers":{"ek-cli":{"args":["mcp"],"command":"\#(executable)"}}}"#
        for config in ["not json", "[]", #"{"mcpServers": []}"#, #"{"mcpServers": {"ek-cli": "ek-cli mcp"}}"#] {
            try resetSandbox()
            try write(config, to: claudeDesktopConfig)
            let error = try claudeDesktopError(config)
            for part in [claudeDesktopConfig.path, byHand, snippet] {
                XCTAssertTrue(error.contains(part), "\(config): no \"\(part)\" in: \(error)")
            }
        }
    }

    /// The config isn't what has to be fixed, and there may be no file to add anything to.
    func testConfigThatCannotBeReadSaysNothingAboutAddingByHand() throws {
        let cases: [(label: String, setUp: () throws -> Void)] = [
            (
                "dangling link",
                {
                    try self.makeDirectory(self.claudeDesktopConfig.deletingLastPathComponent())
                    try FileManager.default.createSymbolicLink(
                        atPath: self.claudeDesktopConfig.path,
                        withDestinationPath: self.root.appendingPathComponent("missing.json").path)
                }
            ),
            ("directory", { try self.makeDirectory(self.claudeDesktopConfig) }),
        ]
        for (label, setUp) in cases {
            try resetSandbox()
            try setUp()
            let error = try claudeDesktopError(label)
            XCTAssertTrue(error.contains(claudeDesktopConfig.path), "\(label): \(error)")
            XCTAssertFalse(error.contains(byHand), "\(label): \(error)")
            XCTAssertFalse(error.contains("mcpServers"), "\(label): shows the entry to add: \(error)")
        }
    }
}
