import Foundation
import XCTest

@testable import ekcliCore

/// Not client-specific: names, detection, the bare `ek-cli mcp init` message, the payload and the registered path.
final class MCPInstallerTests: MCPInstallerTestCase {
    /// The directory whose existence means the client is there.
    private let directories: [(client: MCPClient, path: String)] = [
        (.claudeDesktop, "Library/Application Support/Claude"),
        (.lmStudio, ".lmstudio"),
        (.agent(.codex), ".codex"),
        (.agent(.claude), ".claude"),
        (.agent(.pi), ".pi/agent"),
        (.agent(.antigravity), ".gemini/antigravity-cli"),
        (.agent(.antigravityIDE), ".gemini/antigravity"),
        (.agent(.opencode), ".config/opencode"),
    ]
    private let programs: [(client: MCPClient, name: String)] = [
        (.agent(.codex), "codex"), (.agent(.claude), "claude"), (.agent(.opencode), "opencode"),
    ]

    private func makeDirectory(of client: MCPClient) throws {
        let directory = try XCTUnwrap(directories.first { $0.client == client })
        try makeDirectory(home.appendingPathComponent(directory.path))
    }

    // MARK: - Names

    func testClientsAreListedDesktopAppsFirst() {
        XCTAssertEqual(
            MCPClient.allCases.map(\.name),
            [
                "claude-desktop", "lm-studio", "codex", "claude", "pi", "antigravity", "antigravity-ide", "opencode",
            ])
        XCTAssertEqual(MCPClient.claudeDesktop.displayName, "Claude Desktop")
        XCTAssertEqual(MCPClient.lmStudio.displayName, "LM Studio")
        XCTAssertEqual(MCPClient.agent(.claude).displayName, "Claude Code")
    }

    func testClientFromName() {
        for client in MCPClient.allCases {
            XCTAssertEqual(MCPClient(name: client.name), client)
        }
        let aliases: [String: MCPClient] = [
            "claude-code": .agent(.claude),
            "antigravity-cli": .agent(.antigravity),
            "agy": .agent(.antigravity),
            "Claude-Desktop": .claudeDesktop,
            "LM-Studio": .lmStudio,
            "Codex": .agent(.codex),
        ]
        for (name, client) in aliases {
            XCTAssertEqual(MCPClient(name: name), client, name)
        }
        for name in ["vim", "", "all"] {
            XCTAssertNil(MCPClient(name: name), name)
        }
    }

    // MARK: - Detection

    func testNothingIsDetectedInAnEmptyHome() throws {
        for program in programs { try addProgram(program.name) }
        XCTAssertEqual(installer().detectedClients(), [])
    }

    func testEveryClientIsDetectedInOrderWithoutRunningAnything() throws {
        for program in programs { try addProgram(program.name) }
        for directory in directories.reversed() { try makeDirectory(of: directory.client) }
        XCTAssertEqual(installer().detectedClients(), MCPClient.allCases)
        XCTAssertEqual(clis.calls, [])
    }

    func testCLIClientNeedsItsProgramToBeDetected() throws {
        for (client, name) in programs {
            try resetSandbox()
            try makeDirectory(of: client)
            XCTAssertEqual(installer().detectedClients(), [], "\(name) isn't on PATH")
            try addProgram(name)
            XCTAssertEqual(installer().detectedClients(), [client], name)
        }
    }

    func testProgramHasToBeAnExecutableFileOnThePath() throws {
        try makeDirectory(of: .agent(.codex))
        try addProgram("codex", mode: 0o644)
        XCTAssertEqual(installer().detectedClients(), [], "not executable")

        try FileManager.default.removeItem(at: bin.appendingPathComponent("codex"))
        try makeDirectory(bin.appendingPathComponent("codex"))
        XCTAssertEqual(installer().detectedClients(), [], "a directory")

        let second = root.appendingPathComponent("second")
        try addProgram("codex", in: second)
        XCTAssertEqual(installer().detectedClients(), [], "in a directory that isn't on PATH")
        environment["PATH"] = "\(bin.path):\(second.path)"
        XCTAssertEqual(installer().detectedClients(), [.agent(.codex)], "in the second directory on PATH")

        // The one found is the one that runs.
        XCTAssertEqual(try install(.agent(.codex)).action, .installed)
        XCTAssertEqual(Set(clis.calls.map(\.program)), [second.appendingPathComponent("codex").path])

        environment["PATH"] = nil
        XCTAssertEqual(installer().detectedClients(), [], "no PATH")
    }

    func testFileInPlaceOfTheDirectoryIsNotDetected() throws {
        try write("", to: home.appendingPathComponent("Library/Application Support/Claude"))
        try write("", to: home.appendingPathComponent(".lmstudio"))
        XCTAssertEqual(installer().detectedClients(), [])
    }

    func testLMStudioIsDetectedByTheHomeItPointsTo() throws {
        let elsewhere = root.appendingPathComponent("models/lmstudio")
        try write(elsewhere.path, to: home.appendingPathComponent(".lmstudio-home-pointer"))
        XCTAssertEqual(installer().detectedClients(), [], "the pointer's directory doesn't exist")
        try makeDirectory(elsewhere)
        XCTAssertEqual(installer().detectedClients(), [.lmStudio])
    }

    // MARK: - Only detected clients (`--agent all`)

    func testOnlyDetectedClientsAreInstalled() throws {
        try makeDirectory(of: .claudeDesktop)
        try makeDirectory(of: .agent(.antigravity))
        try makeDirectory(of: .agent(.codex))  // without its program
        let before = Set(try snapshot().keys)

        let results = installer().install(clients: MCPClient.allCases, onlyDetected: true, dryRun: false)

        XCTAssertEqual(results.map(\.client), MCPClient.allCases)
        let installed: [MCPClient] = [.claudeDesktop, .agent(.antigravity)]
        for row in results {
            XCTAssertEqual(row.action, installed.contains(row.client) ? .installed : .skipped, "\(row.client)")
            XCTAssertNil(row.error, "\(row.client): skipping isn't a failure")
        }
        XCTAssertEqual(
            Set(try snapshot().keys).subtracting(before),
            [
                "home/Library/Application Support/Claude/claude_desktop_config.json",
                "home/.gemini/config", "home/.gemini/config/mcp_config.json",
            ])
        XCTAssertEqual(clis.calls, [])
    }

    // MARK: - No --agent

    func testClientRequiredMessageGivesTheCommandForDetectedClients() throws {
        try makeDirectory(of: .claudeDesktop)
        try makeDirectory(of: .agent(.codex))
        try addProgram("codex")
        try assertNothingWritten("message") {
            let message = installer().clientRequiredMessage(dryRun: false)
            XCTAssertTrue(message.contains("`ek-cli mcp init --agent claude-desktop --agent codex`"), message)
            XCTAssertFalse(message.contains("--agent all"), message)
            assertListsEveryValue(message)

            let dryRun = installer().clientRequiredMessage(dryRun: true)
            XCTAssertTrue(
                dryRun.contains("`ek-cli mcp init --agent claude-desktop --agent codex --dry-run`"), dryRun)
        }
        XCTAssertEqual(clis.calls, [])
    }

    func testClientRequiredMessageWithNothingDetected() {
        let message = installer().clientRequiredMessage(dryRun: false)
        XCTAssertFalse(message.contains("ek-cli mcp init --agent"), "no client to give a command for: \(message)")
        XCTAssertFalse(message.contains(home.path), "the message shows the home directory: \(message)")
        assertListsEveryValue(message)
    }

    /// Compares whole words, paths included: "all" is in "installed", "claude" in "claude-desktop" and "~/.claude".
    private func assertListsEveryValue(_ message: String, line: UInt = #line) {
        let partOfWord = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_/.~"))
        let words = message.components(separatedBy: partOfWord.inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        for value in ["all"] + MCPClient.allCases.map(\.name) {
            XCTAssertTrue(words.contains(value), "message should list \(value): \(message)", line: line)
        }
    }

    // MARK: - Output

    func testOutputReportsFailedRowsBesideTheOthers() throws {
        try write("[]", to: home.appendingPathComponent(".pi/agent/mcp.json"))
        let results = installer().install(
            clients: [.claudeDesktop, .agent(.pi)], onlyDetected: false, dryRun: false)

        let output = MCPInstaller.output(results, dryRun: false)
        XCTAssertTrue(output.isError)
        let payload = output.toDictionary()
        XCTAssertEqual(payload["count"] as? Int, 2)
        XCTAssertEqual(payload["dryRun"] as? Bool, false)
        XCTAssertNil(payload["scope"])
        let error = try XCTUnwrap(payload["error"] as? String)
        XCTAssertTrue(error.contains("Pi"), error)
        XCTAssertFalse(error.contains("Claude Desktop"), "names a client that didn't fail: \(error)")

        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["agent"] as? String }, ["claude-desktop", "pi"])
        XCTAssertEqual(rows.map { $0["displayName"] as? String }, ["Claude Desktop", "Pi"])
        XCTAssertEqual(rows.map { $0["action"] as? String }, ["installed", "failed"])
        // Unset values are left out, not null.
        XCTAssertEqual(Set(rows[0].keys), ["agent", "displayName", "action", "path", "note"])
        XCTAssertEqual(rows[1]["error"] as? String, results[1].error)
    }

    func testOutputOfSkippedAndDryRunRowsIsNoError() throws {
        try makeDirectory(of: .claudeDesktop)
        let results = installer().install(clients: MCPClient.allCases, onlyDetected: true, dryRun: true)
        let payload = MCPInstaller.output(results, dryRun: true).toDictionary()
        XCTAssertEqual(payload["status"] as? String, "success")
        XCTAssertNil(payload["error"])
        XCTAssertEqual(payload["dryRun"] as? Bool, true)
        XCTAssertEqual(payload["count"] as? Int, 8)
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(
            rows.map { $0["action"] as? String }, ["would-install"] + Array(repeating: "skipped", count: 7))
    }

    // MARK: - Registered path

    func testRegisteredPathIsAbsoluteWithoutDots() {
        let cases = [
            "/opt/homebrew/bin/ek-cli": "/opt/homebrew/bin/ek-cli",
            "/opt/./homebrew/lib/../bin/ek-cli": "/opt/homebrew/bin/ek-cli",
            "ek-cli": "/work/project/ek-cli",
            "./ek-cli": "/work/project/ek-cli",
            ".build/debug/ek-cli": "/work/project/.build/debug/ek-cli",
            "../tools/ek-cli": "/work/tools/ek-cli",
            "My Tools/ek-cli": "/work/project/My Tools/ek-cli",
        ]
        for (path, expected) in cases {
            XCTAssertEqual(
                MCPInstaller.registeredPath(executablePath: path, workingDirectory: "/work/project"), expected, path)
        }
    }

    /// Homebrew's link survives an upgrade; the versioned directory it leads to doesn't.
    func testRegisteredPathKeepsLinks() throws {
        try addProgram("ek-cli", in: root.appendingPathComponent("Cellar/ek-cli/1.9.0/bin"))
        let link = bin.appendingPathComponent("ek-cli")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "../Cellar/ek-cli/1.9.0/bin/ek-cli")
        XCTAssertEqual(
            MCPInstaller.registeredPath(executablePath: link.path, workingDirectory: "/"), link.path)
        XCTAssertEqual(
            MCPInstaller.registeredPath(executablePath: "bin/ek-cli", workingDirectory: root.path), link.path)
    }
}
