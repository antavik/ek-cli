import Foundation
import XCTest

@testable import ekcliCore

/// Uninstall beyond a single client: which entries are ek-cli's, several clients in one run, the message without
/// `--agent` and the payload.
final class MCPUninstallerTests: MCPInstallerTestCase {
    private let fileClients: [MCPClient] = [
        .claudeDesktop, .lmStudio, .agent(.pi), .agent(.antigravity), .agent(.antigravityIDE),
    ]
    private let antigravityPair: [MCPClient] = [.agent(.antigravity), .agent(.antigravityIDE)]

    private var claudeDesktopConfig: URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }
    private var antigravityConfig: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }
    private var lmStudioConfig: URL { home.appendingPathComponent(".lmstudio/mcp.json") }
    private var piConfig: URL { home.appendingPathComponent(".pi/agent/mcp.json") }

    private func uninstall(_ clients: [MCPClient], dryRun: Bool = false) -> [MCPInstallResult] {
        installer().uninstall(clients: clients, lenient: false, dryRun: dryRun)
    }

    // MARK: - Whose entry it is

    private struct EntryCase {
        var command: String? = "/opt/homebrew/bin/ek-cli"
        var arguments: [String]? = ["mcp"]
        var otherKeys: [String: Any] = [:]
        let isOwn: Bool

        /// As `client` has it in its config: OpenCode keeps the command and its arguments in one array.
        func fields(for client: MCPClient) -> [String: Any] {
            var fields = otherKeys
            if client == .agent(.opencode) {
                if let command { fields["command"] = [command] + (arguments ?? []) }
            } else {
                fields["command"] = command
                fields["args"] = arguments
            }
            return fields
        }
    }

    private func assertOwnership(_ cases: [EntryCase], for clients: [MCPClient], line: UInt = #line) {
        for (item, client) in cases.flatMap({ item in clients.map { (item, $0) } }) {
            let fields = item.fields(for: client)
            XCTAssertEqual(
                installer().isOwnEntry(fields, of: client), item.isOwn, "\(client.name): \(fields)", line: line)
        }
    }

    func testOwnEntryIsDecidedByCommandAndFirstArgument() {
        let cases = [
            EntryCase(isOwn: true),
            EntryCase(command: "/usr/local/bin/ek-cli", isOwn: true),
            EntryCase(command: "ek-cli", isOwn: true),
            EntryCase(arguments: ["mcp", "--disclaim"], isOwn: true),
            EntryCase(arguments: ["mcp", "--other"], isOwn: true),
            EntryCase(otherKeys: ["env": ["TZ": "UTC"], "enabled": false], isOwn: true),
            EntryCase(command: "/usr/bin/python3", isOwn: false),
            EntryCase(command: "/usr/local/bin/ek-cli-old", isOwn: false),
            EntryCase(command: "/usr/local/bin/not-ek-cli", isOwn: false),
            EntryCase(command: "/opt/ek-cli/server", isOwn: false),
            EntryCase(command: nil, isOwn: false),
            EntryCase(arguments: nil, isOwn: false),
            EntryCase(arguments: [], isOwn: false),
            EntryCase(arguments: ["serve"], isOwn: false),
            EntryCase(arguments: ["--disclaim", "mcp"], isOwn: false),
        ]
        assertOwnership(cases, for: MCPClient.allCases)
    }

    /// The path being registered counts whatever the program is called, but only that path.
    func testOwnEntryWithARenamedExecutable() {
        executable = "/work/tools/calendar-helper"
        let cases = [
            EntryCase(command: executable, isOwn: true),
            EntryCase(command: "/usr/local/bin/ek-cli", isOwn: true),
            EntryCase(command: "/elsewhere/calendar-helper", isOwn: false),
            EntryCase(command: executable, arguments: ["serve"], isOwn: false),
        ]
        assertOwnership(cases, for: MCPClient.allCases)
    }

    /// The command and arguments match in all of these.
    func testServerAtAURLIsNotAnOwnEntry() {
        let url = "http://localhost:8000/mcp"
        let cases = [
            EntryCase(otherKeys: ["url": url], isOwn: false),
            EntryCase(otherKeys: ["serverUrl": url], isOwn: false),
            EntryCase(otherKeys: ["type": "http"], isOwn: false),
            EntryCase(otherKeys: ["type": "sse"], isOwn: false),
            EntryCase(otherKeys: ["type": "remote"], isOwn: false),
        ]
        assertOwnership(cases, for: MCPClient.allCases)
    }

    /// OpenCode has its own word for a server that is started as a program.
    func testTypeOfAnOwnEntryDependsOnTheClient() {
        let others = MCPClient.allCases.filter { $0 != .agent(.opencode) }
        assertOwnership(
            [
                EntryCase(otherKeys: ["type": "stdio"], isOwn: true),
                EntryCase(otherKeys: ["type": "local"], isOwn: false),
            ], for: others)
        assertOwnership(
            [
                EntryCase(otherKeys: ["type": "local"], isOwn: true),
                EntryCase(otherKeys: ["type": "stdio"], isOwn: false),
                EntryCase(otherKeys: ["type": "local", "url": "http://localhost:8000/mcp"], isOwn: false),
            ], for: [.agent(.opencode)])
    }

    func testEmptyEntryIsNobodys() {
        for client in MCPClient.allCases {
            XCTAssertFalse(installer().isOwnEntry([:], of: client), client.name)
        }
    }

    // MARK: - Several clients

    /// None of the apps is there. Install's `--agent all` skips such clients; uninstall looks at every config.
    func testRowsAreInTheOrderGivenAndNothingIsSkipped() throws {
        for clients in [fileClients, fileClients.reversed()] {
            for dryRun in [true, false] {
                try assertNothingWritten("dry run \(dryRun)") {
                    let results = uninstall(clients, dryRun: dryRun)
                    XCTAssertEqual(results.map(\.client), clients)
                    XCTAssertEqual(results.map(\.action), clients.map { _ in .absent })
                    XCTAssertEqual(results.compactMap(\.path).count, clients.count, "every row has its path")
                }
            }
        }
        XCTAssertEqual(clis.calls, [])
    }

    /// Antigravity's config isn't in the directory it is detected by.
    func testEntryOfAnUndetectedClientIsRemoved() throws {
        XCTAssertEqual(try install(.agent(.antigravity)).action, .installed)
        XCTAssertEqual(installer().detectedClients(), [], "the app's directory is not there")
        XCTAssertEqual(uninstall([.agent(.antigravity)]).map(\.action), [.uninstalled])
    }

    func testEachClientIsHandledOnItsOwn() throws {
        XCTAssertEqual(try install(.claudeDesktop).action, .installed)
        try write("[]", to: lmStudioConfig)
        XCTAssertEqual(try install(.agent(.antigravityIDE)).action, .installed)
        let clients: [MCPClient] = [.agent(.antigravityIDE), .lmStudio, .agent(.pi), .claudeDesktop]

        let results = uninstall(clients)

        XCTAssertEqual(results.map(\.client), clients)
        XCTAssertEqual(results.map(\.action), [.uninstalled, .failed, .absent, .uninstalled])
        XCTAssertEqual(
            results.map(\.path), [antigravityConfig, lmStudioConfig, piConfig, claudeDesktopConfig].map(\.path))
        for config in [antigravityConfig, claudeDesktopConfig] {
            try assertConfig(at: config, is: ["mcpServers": [String: Any]()], config.lastPathComponent)
        }
        XCTAssertEqual(clis.calls, [])
    }

    /// Two changes would show as a second row `absent`, or a second backup.
    func testClientsWithTheSameFileShareOneChange() throws {
        let pairs: [(clients: [MCPClient], config: String)] = [
            (antigravityPair, ".gemini/config/mcp_config.json"),
            ([.lmStudio, .agent(.pi)], ".lmstudio/mcp.json"),
        ]
        for (clients, path) in pairs {
            try resetSandbox()
            environment["PI_CODING_AGENT_DIR"] = home.appendingPathComponent(".lmstudio").path
            let config = home.appendingPathComponent(path)
            XCTAssertEqual(try install(clients[0]).action, .installed)
            let original = try text(at: config)
            try assertNothingWritten("\(clients), dry run") {
                XCTAssertEqual(
                    uninstall(clients, dryRun: true).map(\.action), [.wouldUninstall, .wouldUninstall])
            }

            let results = uninstall(clients)

            XCTAssertEqual(results.map(\.client), clients)
            XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled], "\(clients)")
            XCTAssertEqual(results.map(\.path), [config.path, config.path])
            XCTAssertEqual(
                results.map(\.note), clients.map { "Restart \($0.displayName) to unload the server." },
                "each row names its own app")
            for row in results { try assertBackup(of: config, in: row, holds: original, row.client.name) }
        }
    }

    func testClientsWithTheSameFileShareAFailure() throws {
        try write("[]", to: antigravityConfig)
        try assertNothingWritten("array root") {
            let results = uninstall(antigravityPair)
            XCTAssertEqual(results.map(\.action), [.failed, .failed])
            XCTAssertNotNil(results.first?.error)
            XCTAssertEqual(results.first?.error, results.last?.error)
        }
    }

    /// The default location may have no entry while the one Pi reads does.
    func testRelativePiDirectoryFails() throws {
        environment["PI_CODING_AGENT_DIR"] = "my-pi"
        for dryRun in [true, false] {
            try assertNothingWritten("dry run \(dryRun)") {
                let results = uninstall([.agent(.pi)], dryRun: dryRun)
                XCTAssertEqual(results.map(\.action), [.failed], "dry run \(dryRun)")
                let row = try XCTUnwrap(results.first)
                assertError(of: row, contains: ["PI_CODING_AGENT_DIR", "my-pi"], "dry run \(dryRun)")
            }
        }
    }

    /// Install's warning about a build folder is for an entry that stays.
    func testNoteDoesNotMentionTheBuildFolder() throws {
        executable = "/work/ek-cli/.build/debug/ek-cli"
        XCTAssertEqual(try install(.claudeDesktop).action, .installed)
        XCTAssertEqual(
            uninstall([.claudeDesktop]).map(\.note), ["Restart Claude Desktop to unload the server."])
    }

    // MARK: - No --agent

    /// The same whatever is detected, unlike install's.
    func testClientRequiredMessage() throws {
        let expected =
            "No client chosen, so nothing was changed. Run `ek-cli mcp uninstall --agent all --dry-run` to see where "
            + "ek-cli is registered. Valid --agent values: "
            + MCPClientSelection.allValueStrings.joined(separator: ", ") + "."
        XCTAssertEqual(installer().clientRequiredForUninstallMessage(), expected)
        try makeDirectory(claudeDesktopConfig.deletingLastPathComponent())
        XCTAssertEqual(installer().clientRequiredForUninstallMessage(), expected, "with Claude Desktop detected")
        XCTAssertEqual(clis.calls, [])
    }

    // MARK: - Output

    func testActionSpellings() {
        let actions: [MCPInstallResult.Action] = [.uninstalled, .wouldUninstall, .absent]
        XCTAssertEqual(actions.map(\.rawValue), ["uninstalled", "would-uninstall", "absent"])
    }

    func testOutputReportsFailedRowsBesideTheOthers() throws {
        XCTAssertEqual(try install(.claudeDesktop).action, .installed)
        try write("[]", to: lmStudioConfig)
        try write("[]", to: piConfig)
        let results = uninstall([.claudeDesktop, .lmStudio, .agent(.pi), .agent(.antigravity)])

        let output = MCPInstaller.uninstallOutput(results, dryRun: false)
        XCTAssertTrue(output.isError)
        let payload = output.toDictionary()
        XCTAssertEqual(payload["status"] as? String, "error")
        XCTAssertEqual(payload["error"] as? String, "Failed to unregister ek-cli from LM Studio, Pi")
        XCTAssertEqual(payload["count"] as? Int, 4)
        XCTAssertEqual(payload["dryRun"] as? Bool, false)

        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows as NSArray, results.map(\.dictionary) as NSArray)
        XCTAssertEqual(rows.map { $0["agent"] as? String }, ["claude-desktop", "lm-studio", "pi", "antigravity"])
        XCTAssertEqual(rows.map { $0["action"] as? String }, ["uninstalled", "failed", "failed", "absent"])
        // Unset values are left out, not null.
        XCTAssertEqual(Set(rows[0].keys), ["agent", "displayName", "action", "path", "backupPath", "note"])
        XCTAssertEqual(Set(rows[3].keys), ["agent", "displayName", "action", "path"])
    }

    func testOutputWithoutAFailedRowIsNoError() throws {
        XCTAssertEqual(try install(.claudeDesktop).action, .installed)
        let results = uninstall([.claudeDesktop, .agent(.pi)], dryRun: true)
        let output = MCPInstaller.uninstallOutput(results, dryRun: true)
        XCTAssertFalse(output.isError)
        let payload = output.toDictionary()
        XCTAssertEqual(payload["status"] as? String, "success")
        XCTAssertNil(payload["error"])
        XCTAssertEqual(payload["dryRun"] as? Bool, true)
        XCTAssertEqual(payload["count"] as? Int, 2)
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["action"] as? String }, ["would-uninstall", "absent"])
    }
}
