import Foundation
import XCTest

@testable import ekcliCore

/// How each program's current entry is found and read: Claude Code's and OpenCode's from files, Codex's by asking it.
final class MCPInstallerCLIEntryTests: MCPInstallerTestCase {
    private func assertOnlyReads(
        _ client: MCPClient, _ action: MCPInstallResult.Action, _ label: String, errorParts: [String] = [],
        line: UInt = #line
    ) throws {
        try assertNothingWritten(label, line: line) {
            let row = try install(client)
            XCTAssertEqual(row.action, action, "\(label): \(row.error ?? "")", line: line)
            if action == .failed { assertError(of: row, contains: errorParts, label, line: line) }
        }
        XCTAssertEqual(clis.adds, [], label, line: line)
    }

    // MARK: - Claude Code

    func testClaudeEntries() throws {
        let cases: [(entry: String, action: MCPInstallResult.Action)] = [
            (#"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#, .unchanged),
            (#"{"type": "stdio", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#, .unchanged),
            (#"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"], "env": {"TZ": "UTC"}}"#, .unchanged),
            (#"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp", "--disclaim"]}"#, .unchanged),
            (#"{"type": "http", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#, .failed),
            (#"{"type": "http", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp", "--disclaim"]}"#, .failed),
            (#"{"command": "/old/ek-cli", "args": ["mcp", "--disclaim"]}"#, .failed),
            (#"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp", "--disclaim", "--verbose"]}"#, .failed),
            (#"{"type": "http", "url": "http://localhost:8000/mcp"}"#, .failed),
            (#"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp", "--verbose"]}"#, .failed),
            (#"{"command": "/opt/homebrew/bin/ek-cli"}"#, .failed),
        ]
        for (entry, action) in cases {
            try resetSandbox()
            try addProgram("claude")
            try write(#"{"mcpServers": {"ek-cli": \#(entry)}}"#, to: home.appendingPathComponent(".claude.json"))
            try assertOnlyReads(.agent(.claude), action, entry)
        }
    }

    func testClaudeConfigWithoutTheEntryIsAddedTo() throws {
        for config in ["{}", #"{"mcpServers": {"web": {"type": "http", "url": "https://example.com"}}}"#] {
            try resetSandbox()
            try addProgram("claude")
            try write(config, to: home.appendingPathComponent(".claude.json"))
            XCTAssertEqual(try install(.agent(.claude)).action, .installed, config)
            XCTAssertEqual(clis.adds.count, 1, config)
        }
    }

    func testUnusableClaudeConfigFails() throws {
        let configs = [
            "not json", "[]", "{} // comment", #"{"mcpServers": []}"#, #"{"mcpServers": null}"#,
            #"{"mcpServers": {"ek-cli": "ek-cli mcp"}}"#,
        ]
        for config in configs {
            try resetSandbox()
            try addProgram("claude")
            try write(config, to: home.appendingPathComponent(".claude.json"))
            try assertOnlyReads(.agent(.claude), .failed, config)
        }
    }

    func testClaudeConfigDirectoryFromTheEnvironment() throws {
        try addProgram("claude")
        let directory = root.appendingPathComponent("claude-config")
        environment["CLAUDE_CONFIG_DIR"] = directory.path
        // Not the file in use, so what it says doesn't matter.
        try write(
            #"{"mcpServers": {"ek-cli": {"command": "/old/ek-cli", "args": ["mcp"]}}}"#,
            to: home.appendingPathComponent(".claude.json"))

        XCTAssertEqual(try install(.agent(.claude)).action, .installed)
        XCTAssertEqual(try install(.agent(.claude)).action, .unchanged)
        XCTAssertEqual(clis.adds.count, 1)
    }

    // MARK: - Codex

    /// The complaint is on stderr today; a version that prints it on stdout means the same.
    func testCodexAbsenceIsRecognisedOnEitherStream() throws {
        for isOnStdout in [false, true] {
            try resetSandbox()
            try addProgram("codex")
            clis.codexReportsAbsenceOnStdout = isOnStdout
            XCTAssertEqual(try install(.agent(.codex)).action, .installed, "on stdout: \(isOnStdout)")
            XCTAssertEqual(clis.adds.count, 1, "on stdout: \(isOnStdout)")
        }
    }

    /// Anything but a clear "no such server" may hide an entry.
    func testCodexAnswerThatIsNotUnderstoodFails() throws {
        let answers: [(label: String, result: ProcessResult?)] = [
            ("not started", nil),
            ("other error", FakeCLIs.result(1, stderr: "Error: config.toml is invalid")),
            ("not JSON", FakeCLIs.result(0, stdout: "ek-cli: enabled")),
            ("array", FakeCLIs.result(0, stdout: "[]")),
            ("no transport", FakeCLIs.result(0, stdout: #"{"name": "ek-cli"}"#)),
            (
                "server at a URL",
                FakeCLIs.result(
                    0, stdout: #"{"name": "ek-cli", "transport": {"type": "streamable_http", "url": "http://x"}}"#)
            ),
        ]
        for (label, result) in answers {
            try resetSandbox()
            try addProgram("codex")
            clis.onGet = .fixed(result)
            try assertOnlyReads(.agent(.codex), .failed, label)
        }
    }

    func testCodexEntries() throws {
        let cases: [(entry: [String], action: MCPInstallResult.Action)] = [
            ([executable, "mcp"], .unchanged),
            ([executable, "mcp", "--disclaim"], .unchanged),
            ([executable, "mcp", "--verbose"], .failed),
            ([executable, "mcp", "--disclaim", "--verbose"], .failed),
            (["/old/ek-cli", "mcp", "--disclaim"], .failed),
        ]
        for (entry, action) in cases {
            try resetSandbox()
            try addProgram("codex")
            clis.codexEntry = entry
            try assertOnlyReads(.agent(.codex), action, entry.joined(separator: " "))
        }
    }

    // MARK: - OpenCode

    /// Both places an entry can be in, in a config with what JSON doesn't allow.
    private func opencodeConfigs(command: String, arguments: [String] = ["mcp"]) -> [String] {
        let entry = #"{"type": "local", "command": \#(Self.json([command] + arguments)), "enabled": true,}"#
        return [
            "{\n  // servers\n  \"mcp\": {\"servers\": {\"ek-cli\": \(entry)}}, /* end */\n}\n",
            "{\n  // servers\n  \"mcp\": {\"ek-cli\": \(entry)}, /* end */\n}\n",
        ]
    }

    func testOpenCodeEntryIsFoundInEitherFileAndPlace() throws {
        let cases: [(command: String, action: MCPInstallResult.Action)] = [
            (executable, .unchanged), ("/old/ek-cli", .failed),
        ]
        for (command, action) in cases {
            let configs = [["mcp"], ["mcp", "--disclaim"]].flatMap {
                opencodeConfigs(command: command, arguments: $0)
            }
            for name in ["opencode.json", "opencode.jsonc"] {
                for config in configs {
                    try resetSandbox()
                    try addProgram("opencode")
                    let directory = home.appendingPathComponent(".config/opencode")
                    let other = name == "opencode.json" ? "opencode.jsonc" : "opencode.json"
                    try write(#"{"theme": "dark"}"#, to: directory.appendingPathComponent(other))
                    try write(config, to: directory.appendingPathComponent(name))
                    try assertOnlyReads(.agent(.opencode), action, "\(name): \(config)")
                }
            }
        }
    }

    private func setUpOpenCode(_ files: [String: String]) throws {
        try resetSandbox()
        try addProgram("opencode")
        for (name, config) in files {
            try write(config, to: home.appendingPathComponent(".config/opencode/\(name)"))
        }
    }

    func testOpenCodeEntryOfAnotherKindIsDifferent() throws {
        let entries = [
            #"{"type": "remote", "url": "http://x"}"#,
            #"{"type": "local", "command": ["\#(executable)", "mcp", "--verbose"]}"#,
            #"{"type": "local", "command": ["\#(executable)", "mcp", "--disclaim", "--verbose"]}"#,
            #""ek-cli mcp""#,
        ]
        for entry in entries {
            for config in [#"{"mcp": {"servers": {"ek-cli": \#(entry)}}}"#, #"{"mcp": {"ek-cli": \#(entry)}}"#] {
                try setUpOpenCode(["opencode.json": config])
                try assertOnlyReads(.agent(.opencode), .failed, config)
            }
        }
    }

    /// One entry that matches doesn't show which of several OpenCode uses.
    func testEveryOpenCodeEntryHasToMatch() throws {
        let same = opencodeConfigs(command: executable)
        let flagged = opencodeConfigs(command: executable, arguments: ["mcp", "--disclaim"])
        let old = opencodeConfigs(command: "/old/ek-cli")
        for (place, otherPlace) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
            let label = "places \(place) and \(otherPlace)"
            try setUpOpenCode(["opencode.json": same[place], "opencode.jsonc": old[otherPlace]])
            try assertOnlyReads(.agent(.opencode), .failed, "\(label), .jsonc differs")
            try setUpOpenCode(["opencode.json": old[place], "opencode.jsonc": same[otherPlace]])
            try assertOnlyReads(.agent(.opencode), .failed, "\(label), .json differs")
            try setUpOpenCode(["opencode.json": same[place], "opencode.jsonc": same[otherPlace]])
            try assertOnlyReads(.agent(.opencode), .unchanged, "\(label), both match")
            // Both start this ek-cli, so it doesn't matter which one is used.
            try setUpOpenCode(["opencode.json": flagged[place], "opencode.jsonc": same[otherPlace]])
            try assertOnlyReads(.agent(.opencode), .unchanged, "\(label), .json has the flag")
            try setUpOpenCode(["opencode.json": same[place], "opencode.jsonc": flagged[otherPlace]])
            try assertOnlyReads(.agent(.opencode), .unchanged, "\(label), .jsonc has the flag")
        }

        func entry(_ command: String) -> String { #"{"type": "local", "command": ["\#(command)", "mcp"]}"# }
        for (inServers, beside) in [(executable, "/old/ek-cli"), ("/old/ek-cli", executable)] {
            let config = #"{"mcp": {"servers": {"ek-cli": \#(entry(inServers))}, "ek-cli": \#(entry(beside))}}"#
            try setUpOpenCode(["opencode.json": config])
            try assertOnlyReads(.agent(.opencode), .failed, config)
        }
    }

    func testUnreadableOpenCodeConfigFails() throws {
        for name in ["opencode.json", "opencode.jsonc"] {
            try resetSandbox()
            try addProgram("opencode")
            try write(#"{"mcp": {"#, to: home.appendingPathComponent(".config/opencode/\(name)"))
            try assertOnlyReads(.agent(.opencode), .failed, name)
        }
    }

    func testOpenCodeConfigDirectoryFromTheEnvironment() throws {
        // `XDG_CONFIG_HOME` stands in for `~/.config`, so an entry there doesn't count.
        try addProgram("opencode")
        environment["XDG_CONFIG_HOME"] = root.appendingPathComponent("xdg").path
        try write(
            opencodeConfigs(command: "/old/ek-cli")[0],
            to: home.appendingPathComponent(".config/opencode/opencode.json"))
        try write(
            opencodeConfigs(command: executable)[0], to: root.appendingPathComponent("xdg/opencode/opencode.json"))
        try assertOnlyReads(.agent(.opencode), .unchanged, "xdg/opencode")
    }

    /// `OPENCODE_CONFIG_DIR` adds a directory to the usual one, so an entry in
    /// either counts, and one that differs stops the add wherever it is.
    func testOpenCodeOwnDirectoryIsReadBesideTheUsualOne() throws {
        let cases: [(own: String?, usual: String?, action: MCPInstallResult.Action)] = [
            (executable, nil, .unchanged), (nil, executable, .unchanged), (executable, executable, .unchanged),
            (executable, "/old/ek-cli", .failed), ("/old/ek-cli", executable, .failed), (nil, "/old/ek-cli", .failed),
        ]
        for (own, usual, action) in cases {
            try resetSandbox()
            try addProgram("opencode")
            environment["OPENCODE_CONFIG_DIR"] = root.appendingPathComponent("own").path
            let label = "own: \(own ?? "none"), usual: \(usual ?? "none")"
            if let own {
                try write(opencodeConfigs(command: own)[0], to: root.appendingPathComponent("own/opencode.json"))
            }
            if let usual {
                try write(
                    opencodeConfigs(command: usual)[1],
                    to: home.appendingPathComponent(".config/opencode/opencode.jsonc"))
            }
            try assertOnlyReads(.agent(.opencode), action, label)
        }
    }

    // MARK: - OpenCode's config file variable

    private var usualOpenCodeFile: URL { home.appendingPathComponent(".config/opencode/opencode.json") }
    /// Where `OPENCODE_CONFIG` points: neither the name nor the directory is one that is read anyway.
    private var ownOpenCodeFile: URL { root.appendingPathComponent("elsewhere/my-config.json") }

    private func setUpOpenCode(usual: String? = nil, own: String?) throws {
        try setUpOpenCode(usual.map { ["opencode.json": $0] } ?? [:])
        if let own { try write(own, to: ownOpenCodeFile) }
        environment["OPENCODE_CONFIG"] = ownOpenCodeFile.path
    }

    /// An entry in each of the two places, in plain JSON.
    private func plainConfigs(_ entry: String) -> [String] {
        [#"{"mcp": {"ek-cli": \#(entry)}}"#, #"{"mcp": {"servers": {"ek-cli": \#(entry)}}}"#]
    }

    private var sameEntry: String { #"{"type": "local", "command": ["\#(executable)", "mcp"]}"# }
    private let oldEntry = #"{"type": "local", "command": ["/old/ek-cli", "mcp"]}"#

    func testOpenCodeConfigFileWithTheSameEntryIsUnchanged() throws {
        for config in plainConfigs(sameEntry) {
            try setUpOpenCode(own: config)
            try assertOnlyReads(.agent(.opencode), .unchanged, config)
        }
    }

    func testOpenCodeConfigFileWithADifferentEntryFails() throws {
        for config in [#"{"type": "remote", "url": "http://x"}"#, oldEntry].flatMap(plainConfigs) {
            try setUpOpenCode(own: config)
            try assertOnlyReads(
                .agent(.opencode), .failed, config,
                errorParts: ["already has a different ek-cli entry", ownOpenCodeFile.path])
        }
    }

    /// The variable adds a file to the usual ones, which are read first, and replaces none.
    func testOpenCodeConfigFileAndUsualFileBothHaveToMatch() throws {
        for (same, old) in zip(plainConfigs(sameEntry), plainConfigs(oldEntry)) {
            let cases = [
                (usual: same, own: old, named: ownOpenCodeFile.lastPathComponent),
                (usual: old, own: same, named: usualOpenCodeFile.lastPathComponent),
                (usual: old, own: old, named: usualOpenCodeFile.lastPathComponent),
            ]
            for (usual, own, named) in cases {
                try setUpOpenCode(usual: usual, own: own)
                try assertOnlyReads(
                    .agent(.opencode), .failed, "usual: \(usual), own: \(own)",
                    errorParts: ["already has a different ek-cli entry", "/\(named)"])
            }
        }
    }

    func testMissingOpenCodeConfigFileIsSkipped() throws {
        try setUpOpenCode(own: nil)
        let row = try install(.agent(.opencode))
        XCTAssertEqual(row.action, .installed, row.error ?? "")
        XCTAssertEqual(clis.adds.count, 1)

        for (entry, action) in [(sameEntry, MCPInstallResult.Action.unchanged), (oldEntry, .failed)] {
            try setUpOpenCode(usual: plainConfigs(entry)[0], own: nil)
            try assertOnlyReads(.agent(.opencode), action, entry)
        }
    }

    func testOpenCodeConfigFileThatIsTheUsualOne() throws {
        try setUpOpenCode(["opencode.json": plainConfigs(sameEntry)[0]])
        environment["OPENCODE_CONFIG"] = usualOpenCodeFile.path
        try assertOnlyReads(.agent(.opencode), .unchanged, "same entry")
        // A file read twice would list its entry twice, and uninstall would tell the user to delete it twice.
        XCTAssertEqual(try installer().opencodeEntries(of: .agent(.opencode)).count, 1)
        // The same file under another spelling is still one file.
        environment["OPENCODE_CONFIG"] = usualOpenCodeFile.deletingLastPathComponent().path + "/./opencode.json"
        XCTAssertEqual(try installer().opencodeEntries(of: .agent(.opencode)).count, 1)
        // So is one in the usual directory under another spelling.
        environment["OPENCODE_CONFIG"] = nil
        environment["OPENCODE_CONFIG_DIR"] = usualOpenCodeFile.deletingLastPathComponent().path + "/."
        XCTAssertEqual(try installer().opencodeEntries(of: .agent(.opencode)).count, 1)

        try setUpOpenCode(["opencode.json": #"{"mcp": {"#])
        environment["OPENCODE_CONFIG"] = usualOpenCodeFile.path
        let error = try XCTUnwrap(try install(.agent(.opencode)).error)
        XCTAssertEqual(error.components(separatedBy: usualOpenCodeFile.path).count, 2, "not named once: \(error)")
        XCTAssertEqual(clis.adds, [])
    }

    func testOpenCodeConfigFileInTheHomeDirectory() throws {
        try setUpOpenCode([:])
        environment["OPENCODE_CONFIG"] = "~/my configs/opencode.json"
        try write(plainConfigs(sameEntry)[0], to: home.appendingPathComponent("my configs/opencode.json"))
        try assertOnlyReads(.agent(.opencode), .unchanged, "~/")
    }

    func testOpenCodeConfigFileIsParsedAsTheOthersAre() throws {
        for config in opencodeConfigs(command: executable) {
            try setUpOpenCode(own: config)
            try assertOnlyReads(.agent(.opencode), .unchanged, config)
        }
        try setUpOpenCode(own: #"{"mcp": {"#)
        try assertOnlyReads(.agent(.opencode), .failed, "invalid", errorParts: [ownOpenCodeFile.path])
    }
}
