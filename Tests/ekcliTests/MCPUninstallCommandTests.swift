import Foundation
import XCTest

@testable import ekcliCore

/// What only the program itself shows about `ek-cli mcp uninstall`: its options, exit status and what it prints. What
/// is removed from each client and what the rows say is covered by the `MCPUninstaller…Tests`.
///
/// `PATH` is an empty directory, so no client's own program can be started.
final class MCPUninstallCommandTests: MCPInstallerTestCase {
    private var desktopConfig: URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    // MARK: - Choosing clients

    func testNoAgentIsAnErrorThatSuggestsADryRun() throws {
        let (status, payload) = try runForPayload(["mcp", "uninstall"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
        let error = try XCTUnwrap(payload["error"] as? String)
        XCTAssertTrue(error.contains("`ek-cli mcp uninstall --agent all --dry-run`"), error)
    }

    /// Unlike for an install, `all` is every client, detected or not. Only Codex can't be looked at without its
    /// program, which is no failure when it wasn't named.
    func testAllLooksAtEverySupportedClient() throws {
        let expected = [
            "claude-desktop": "absent", "lm-studio": "absent", "claude": "absent", "codex": "skipped",
            "pi": "absent", "antigravity": "absent", "antigravity-ide": "absent", "opencode": "absent",
        ]
        for dryRun in [true, false] {
            let arguments = ["mcp", "uninstall", "--agent", "all"] + (dryRun ? ["--dry-run"] : [])
            let (status, payload) = try runForPayload(arguments)
            XCTAssertEqual(status, 0, "\(arguments)")
            XCTAssertEqual(try rows(payload).count, 8, "\(arguments)")
            XCTAssertEqual(try actions(payload), expected, "\(arguments)")
            XCTAssertEqual(payload["dryRun"] as? Bool, dryRun, "\(arguments)")
            XCTAssertEqual(
                try FileManager.default.subpathsOfDirectory(atPath: home.path), [], "\(arguments) created in the home")
        }
    }

    /// The same missing program as above, but for a client the user asked for.
    func testNamedCodexWithoutItsProgramFails() throws {
        let (status, payload) = try runForPayload(["mcp", "uninstall", "--agent", "codex", "--dry-run"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(try actions(payload), ["codex": "failed"])
    }

    func testUnknownAgentIsAUsageError() throws {
        // A program without the command refuses every command line, so one that differs only in the agent must work.
        XCTAssertEqual(try runForPayload(["mcp", "uninstall", "--agent", "claude-desktop", "--dry-run"]).status, 0)

        let result = try run(["mcp", "uninstall", "--agent", "nonsense", "--dry-run"])
        XCTAssertEqual(result.status, 64, "a usage error, not a crash")
        XCTAssertTrue(result.stdout.isEmpty, "nothing belongs on stdout: \(Self.string(result.stdout))")
    }

    // MARK: - Uninstalling

    func testUninstallRemovesWhatInstallRegistered() throws {
        XCTAssertEqual(try runForPayload(["mcp", "install", "--agent", "claude-desktop"]).status, 0)
        XCTAssertNotNil(try desktopServers()["ek-cli"], "install registered nothing to remove")
        let registered = try Data(contentsOf: desktopConfig)

        let preview = try runForPayload(["mcp", "uninstall", "--agent", "claude-desktop", "--dry-run"])
        XCTAssertEqual(preview.status, 0)
        XCTAssertEqual(try actions(preview.payload), ["claude-desktop": "would-uninstall"])
        XCTAssertEqual(try Data(contentsOf: desktopConfig), registered, "a dry run changed the config")

        let removal = try runForPayload(["mcp", "uninstall", "--agent", "claude-desktop"])
        XCTAssertEqual(removal.status, 0)
        XCTAssertEqual(try actions(removal.payload), ["claude-desktop": "uninstalled"])
        XCTAssertEqual(removal.payload["dryRun"] as? Bool, false)
        let row = try XCTUnwrap(try rows(removal.payload).first)
        let backup = try XCTUnwrap(row["backupPath"] as? String, "no backupPath in \(row)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), registered)
        let note = try XCTUnwrap(row["note"] as? String, "no note in \(row)")
        XCTAssertTrue(note.contains("Restart Claude Desktop"), note)
        XCTAssertNil(try desktopServers()["ek-cli"])

        let again = try runForPayload(["mcp", "uninstall", "--agent", "claude-desktop"])
        XCTAssertEqual(again.status, 0)
        XCTAssertEqual(try actions(again.payload), ["claude-desktop": "absent"])
    }

    func testFailedRowFailsTheCommandButNotTheOtherRows() throws {
        let config = home.appendingPathComponent(".config/opencode/opencode.json")
        let original = #"{"mcp": {"servers": {"ek-cli": {"type": "local", "command": ["/opt/ek-cli", "mcp"]}}}}"#
        try write(original, to: config)

        let (status, payload) = try runForPayload(
            ["mcp", "uninstall", "--agent", "opencode", "--agent", "claude-desktop", "--dry-run"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
        XCTAssertEqual(try rows(payload).count, 2)
        XCTAssertEqual(try actions(payload), ["opencode": "failed", "claude-desktop": "absent"])
        let failed = try rows(payload).first { $0["agent"] as? String == "opencode" }
        let error = try XCTUnwrap(failed?["error"] as? String)
        XCTAssertTrue(error.contains(#"delete "ek-cli" under "mcp.servers""#), error)
        XCTAssertEqual(try Data(contentsOf: config), Data(original.utf8), "OpenCode's config is never edited")
    }

    // MARK: - Help

    func testHelpNamesTheOptions() throws {
        let result = try run(["mcp", "uninstall", "--help"])
        XCTAssertEqual(result.status, 0, Self.string(result.stderr))
        let help = Self.string(result.stdout)
        // A program without the command prints the help of `mcp`, which has both options in its usage.
        XCTAssertTrue(help.contains("USAGE: ek-cli mcp uninstall"), "not this command's help:\n\(help)")
        for option in ["--agent", "--dry-run"] {
            XCTAssertTrue(help.contains(option), "no \(option) in:\n\(help)")
        }
        XCTAssertFalse(help.contains("--scope"), "a client has one config, so there is no scope:\n\(help)")
    }

    /// The usage of `mcp` is written by hand, so a new subcommand doesn't show up in it by itself.
    func testUsageOfMCPListsItsThreeForms() throws {
        let result = try run(["mcp", "--help"])
        XCTAssertEqual(result.status, 0, Self.string(result.stderr))
        let help = Self.string(result.stdout)
        // Only the usage: the text around it names the commands too.
        let usage = help.components(separatedBy: "\n")
            .drop { !$0.hasPrefix("USAGE:") }
            .prefix { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "USAGE:", with: "").trimmingCharacters(in: .whitespaces) }
        XCTAssertTrue(usage.contains("ek-cli mcp"), "the server itself is missing:\n\(help)")
        for command in ["ek-cli mcp install", "ek-cli mcp uninstall"] {
            XCTAssertTrue(usage.contains { $0.hasPrefix(command) }, "no \(command) in the usage:\n\(help)")
        }
    }

    // MARK: - Helpers

    /// Runs the built program. The environment is all it gets, so it sees only the temp home and an empty `PATH`.
    private func run(_ arguments: [String]) throws -> ProcessResult {
        try XCTUnwrap(
            ProcessRunner.run(
                builtProgram, arguments: arguments,
                environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": bin.path], timeout: 30),
            "didn't start, or didn't end in time")
    }

    private func runForPayload(_ arguments: [String]) throws -> (status: Int32, payload: [String: Any]) {
        let result = try run(arguments)
        let printed = "stdout: \(Self.string(result.stdout))\nstderr: \(Self.string(result.stderr))"
        let payload = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any]
        return (result.status, try XCTUnwrap(payload, "no JSON object on stdout for \(arguments)\n\(printed)"))
    }

    private func rows(_ payload: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(payload["results"] as? [[String: Any]], "no results in \(payload)")
    }

    /// Client -> action. Rows come in ek-cli's order of clients, not the command line's.
    private func actions(_ payload: [String: Any]) throws -> [String: String] {
        let pairs = try rows(payload).map { row in
            (try XCTUnwrap(row["agent"] as? String), try XCTUnwrap(row["action"] as? String))
        }
        return Dictionary(pairs, uniquingKeysWith: { "\($0) and \($1)" })
    }

    /// Claude Desktop's `mcpServers`, which has to be there, empty or not.
    private func desktopServers() throws -> [String: Any] {
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: desktopConfig)) as? [String: Any]
        return try XCTUnwrap(config?["mcpServers"] as? [String: Any], "no mcpServers in \(desktopConfig.path)")
    }
}
