import Foundation
import XCTest

@testable import ekcliCore

/// Uninstall for the clients whose JSON file ek-cli edits itself: Claude Desktop, LM Studio, Pi and both Antigravity
/// variants.
final class MCPUninstallerFileClientTests: MCPInstallerTestCase {
    private struct FileClient {
        let client: MCPClient
        /// The config file, relative to the home directory.
        let path: String

        var name: String { client.displayName }
    }

    private let clients = [
        FileClient(
            client: .claudeDesktop, path: "Library/Application Support/Claude/claude_desktop_config.json"),
        FileClient(client: .lmStudio, path: ".lmstudio/mcp.json"),
        FileClient(client: .agent(.pi), path: ".pi/agent/mcp.json"),
        FileClient(client: .agent(.antigravity), path: ".gemini/config/mcp_config.json"),
        FileClient(client: .agent(.antigravityIDE), path: ".gemini/config/mcp_config.json"),
    ]

    /// How the error for a config ek-cli can't use ends.
    private let byHand =
        #" ek-cli left the file as it is. Fix it, or delete "ek-cli" under "mcpServers" by hand."#

    /// Each client gets an empty home.
    private func forEachClient(_ body: (FileClient, _ config: URL) throws -> Void) throws {
        for client in clients {
            try resetSandbox()
            try body(client, home.appendingPathComponent(client.path))
        }
    }

    /// A dry run and then a real one, which both report `action` and change nothing. Returns their rows.
    @discardableResult
    private func assertLeftAlone(
        _ client: FileClient, _ config: URL, _ action: MCPInstallResult.Action, _ label: String,
        line: UInt = #line
    ) throws -> [MCPInstallResult] {
        try [true, false].map { dryRun in
            let label = "\(client.name), \(label), dry run \(dryRun)"
            let row = try uninstallChangingNothing(client, config, dryRun: dryRun, label, line: line)
            XCTAssertEqual(row.action, action, "\(label): \(row.error ?? "no error")", line: line)
            return row
        }
    }

    private func uninstallChangingNothing(
        _ client: FileClient, _ config: URL, dryRun: Bool, _ label: String, line: UInt
    ) throws -> MCPInstallResult {
        var result: MCPInstallResult?
        try assertNothingWritten(label, line: line) {
            result = try uninstall(client.client, dryRun: dryRun, line: line)
        }
        let row = try XCTUnwrap(result, label, line: line)
        XCTAssertEqual(row.path, config.path, label, line: line)
        XCTAssertNil(row.backupPath, "\(label): no backup was made", line: line)
        if row.action != .failed {
            XCTAssertNil(row.error, label, line: line)
            XCTAssertNil(row.note, "\(label): nothing to restart for", line: line)
        }
        return row
    }

    /// A dry run that changes nothing, then a real one that leaves `expected` in the config and a backup of what it
    /// held. `target` is the file to change when `config` is a link.
    private func assertRemoved(
        _ client: FileClient, _ config: URL, at target: URL? = nil, leaving expected: [String: Any],
        _ label: String, line: UInt = #line
    ) throws {
        let label = "\(client.name), \(label)"
        let dryRun = try uninstallChangingNothing(client, config, dryRun: true, "\(label), dry run", line: line)
        XCTAssertEqual(dryRun.action, .wouldUninstall, "\(label): \(dryRun.error ?? "")", line: line)

        let file = target ?? config
        let directory = file.deletingLastPathComponent()
        let original = try text(at: file)
        let permissions = try mode(of: file)
        let others = try names(in: directory)
        let backup = ConfigFile.backupLocation(for: file, now: installer().now())

        let row = try uninstall(client.client, line: line)

        XCTAssertEqual(row.action, .uninstalled, "\(label): \(row.error ?? "")", line: line)
        XCTAssertEqual(row.path, config.path, label, line: line)
        XCTAssertNil(row.error, label, line: line)
        XCTAssertEqual(row.note, "Restart \(client.name) to unload the server.", label, line: line)
        try assertConfig(at: file, is: expected, label, line: line)
        XCTAssertEqual(try mode(of: file), permissions, "\(label): permissions changed", line: line)
        let reported = URL(fileURLWithPath: try XCTUnwrap(row.backupPath, label, line: line))
        XCTAssertEqual(
            reported.resolvingSymlinksInPath().path, backup.resolvingSymlinksInPath().path, label, line: line)
        XCTAssertEqual(try text(at: backup), original, "\(label): the backup", line: line)
        XCTAssertEqual(try mode(of: backup), permissions, "\(label): the backup's permissions", line: line)
        XCTAssertEqual(
            try names(in: directory), (others + [backup.lastPathComponent]).sorted(), "\(label): files left",
            line: line)
    }

    // MARK: - Nothing to remove

    /// An empty home also has none of the apps: every client's config is looked at, detected or not.
    func testMissingFileIsAbsentAndNothingIsCreated() throws {
        try forEachClient { client, config in
            try assertLeftAlone(client, config, .absent, "no directory")
            try makeDirectory(config.deletingLastPathComponent())
            try assertLeftAlone(client, config, .absent, "no file")
        }
    }

    func testConfigWithoutTheEntryIsAbsent() throws {
        let configs = [
            "", " \n\t\n", "{}", #"{"theme": "dark"}"#, #"{"mcpServers": {}}"#,
            #"{"mcpServers": {"other": {"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}}}"#,
            #"{"ek-cli": {"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}}"#,
        ]
        for original in configs {
            try forEachClient { client, config in
                try write(original, to: config)
                try assertLeftAlone(client, config, .absent, "\"\(original)\"")
            }
        }
    }

    // MARK: - Removing the entry

    func testInstalledEntryIsRemovedAndTheServersKeyStays() throws {
        try forEachClient { client, config in
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            try assertRemoved(client, config, leaving: ["mcpServers": [String: Any]()], "as installed")
        }
    }

    func testEverythingElseInTheConfigIsKept() throws {
        try forEachClient { client, config in
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            // Another name for the same program is the user's own entry.
            let original = """
                {"theme": "dark", "count": 3, "window": {"sizes": [1, null, "a/b"], "full": false},
                "mcpServers": {"web": {"url": "https://example.com/mcp", "disabled": false},
                "ek-cli": \(try installedEntry(in: config)),
                "ek-cli-2": {"command": "\(executable)", "args": ["mcp"]}}}
                """
            try write(original, to: config)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: config.path)

            let web: [String: Any] = ["url": "https://example.com/mcp", "disabled": false]
            let window: [String: Any] = ["sizes": [1, NSNull(), "a/b"] as [Any], "full": false]
            try assertRemoved(
                client, config,
                leaving: [
                    "theme": "dark", "count": 3, "window": window,
                    "mcpServers": ["web": web, "ek-cli-2": entry(arguments: ["mcp"])],
                ], "other servers and keys")
        }
    }

    /// The entry as install wrote it, as JSON.
    private func installedEntry(in config: URL) throws -> String {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any]
        let servers = try XCTUnwrap(root?["mcpServers"] as? [String: Any])
        return try MCPInstaller.json(try XCTUnwrap(servers["ek-cli"] as? [String: Any]))
    }

    func testSecondUninstallIsAbsentAndBackupsAreKept() throws {
        try forEachClient { client, config in
            let name = config.lastPathComponent
            // Install backs this up at the same second, so uninstall needs another name.
            try write("{}", to: config)
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            try assertRemoved(client, config, leaving: ["mcpServers": [String: Any]()], "after a backup")
            let files = [name, "\(name).\(Self.backupStamp)-2.bak", "\(name).\(Self.backupStamp).bak"]
            XCTAssertEqual(try names(in: config.deletingLastPathComponent()), files, client.name)

            try assertLeftAlone(client, config, .absent, "second uninstall")
            XCTAssertEqual(try names(in: config.deletingLastPathComponent()), files, client.name)
        }
    }

    func testLenientMakesNoDifference() throws {
        try forEachClient { client, config in
            XCTAssertEqual(try uninstall(client.client, lenient: true).action, .absent, client.name)
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            XCTAssertEqual(
                try uninstall(client.client, lenient: true, dryRun: true).action, .wouldUninstall, client.name)
            XCTAssertEqual(try uninstall(client.client, lenient: true).action, .uninstalled, client.name)
            try write("[]", to: config)
            XCTAssertEqual(try uninstall(client.client, lenient: true).action, .failed, client.name)
        }
    }
}

// MARK: - Whose entry it is

extension MCPUninstallerFileClientTests {
    func testEveryEntryThatStartsEkCliIsRemoved() throws {
        let entries = [
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"command": "/usr/local/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"command": "/usr/local/bin/ek-cli", "args": ["mcp", "--disclaim"]}"#,
            #"{"type": "stdio", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"], "env": {"TZ": "UTC"}, "disabled": true}"#,
        ]
        for existing in entries {
            try forEachClient { client, config in
                try write(
                    #"{"mcpServers": {"ek-cli": \#(existing), "other": {"command": "x"}}}"#, to: config)
                try assertRemoved(
                    client, config, leaving: ["mcpServers": ["other": ["command": "x"]]], existing)
            }
        }
    }

    /// The path being registered counts whatever the program is called.
    func testRenamedExecutableIsRemoved() throws {
        executable = "/work/tools/calendar-helper"
        try forEachClient { client, config in
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            try assertRemoved(client, config, leaving: ["mcpServers": [String: Any]()], "renamed")
        }
    }

    func testEntryThatDoesNotStartEkCliIsLeftAlone() throws {
        let entries = [
            #"{"url": "http://localhost:8000/mcp"}"#,
            #"{"url": "http://localhost:8000/mcp", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"serverUrl": "http://localhost:8000/mcp", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"type": "http", "command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"]}"#,
            #"{"command": "/usr/bin/python3", "args": ["mcp"]}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli"}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": []}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["serve"]}"#,
            "{}",
        ]
        for existing in entries {
            try forEachClient { client, config in
                try write(#"{"mcpServers": {"ek-cli": \#(existing)}}"#, to: config)
                for row in try assertLeftAlone(client, config, .failed, existing) {
                    XCTAssertEqual(row.error, foreignEntryError(config), "\(client.name), \(existing)")
                }
            }
        }
    }

    private func foreignEntryError(_ config: URL) -> String {
        "\(config.path) has an ek-cli entry that does not start ek-cli as an MCP server, so ek-cli left it. "
            + #"To remove it, delete "ek-cli" under "mcpServers" in \#(config.path)."#
    }
}

// MARK: - Configs that can't be used

extension MCPUninstallerFileClientTests {
    func testUnusableConfigFailsAndIsLeftAlone() throws {
        let configs = [
            "not json", #"{"mcpServers": {"#, "{} // comment", "[]", #""text""#,
            #"{"mcpServers": []}"#, #"{"mcpServers": null}"#,
            #"{"mcpServers": {"ek-cli": "ek-cli mcp"}}"#, #"{"mcpServers": {"ek-cli": ["mcp"]}}"#,
        ]
        for original in configs {
            try forEachClient { client, config in
                try write(original, to: config)
                for row in try assertLeftAlone(client, config, .failed, original) {
                    assertSaysToDeleteByHand(row, naming: config, "\(client.name), \(original)")
                }
            }
        }
    }

    /// The error names the file and ends with what to do. What install says, to add an entry, would be wrong here.
    private func assertSaysToDeleteByHand(
        _ row: MCPInstallResult, naming file: URL, _ label: String, line: UInt = #line
    ) {
        assertError(of: row, contains: [file.path], label, line: line)
        let error = row.error ?? ""
        XCTAssertTrue(error.hasSuffix(byHand), "\(label): \(error)", line: line)
        for part in ["add the server by hand", "{", executable] {
            XCTAssertFalse(error.contains(part), "\(label): \"\(part)\" in: \(error)", line: line)
        }
    }

    /// There may be an entry ek-cli can't see, so this is not `absent`. Nor is the JSON what has to be fixed.
    func testConfigThatCannotBeReadFails() throws {
        try forEachClient { client, config in
            try makeDirectory(config)
            for row in try assertLeftAlone(client, config, .failed, "a directory") {
                assertSaysNothingAboutDeleting(row, "\(client.name), a directory")
            }
            try FileManager.default.removeItem(at: config)
            try FileManager.default.createSymbolicLink(
                atPath: config.path, withDestinationPath: root.appendingPathComponent("missing.json").path)
            for row in try assertLeftAlone(client, config, .failed, "dangling link") {
                assertSaysNothingAboutDeleting(row, "\(client.name), dangling link")
            }
        }
    }

    private func assertSaysNothingAboutDeleting(_ row: MCPInstallResult, _ label: String, line: UInt = #line) {
        assertError(of: row, contains: [], label, line: line)
        XCTAssertFalse(row.error?.hasSuffix(byHand) ?? false, "\(label): \(row.error ?? "")", line: line)
    }

    /// Only a removal needs to write there, so a config without the entry is still `absent`.
    func testDirectoryWithoutWritePermissionFails() throws {
        try XCTSkipIf(geteuid() == 0, "root can write anywhere")
        try forEachClient { client, config in
            let directory = config.deletingLastPathComponent()
            defer { try? setMode(0o755, of: directory) }
            XCTAssertEqual(try install(client.client).action, .installed, client.name)
            try setMode(0o555, of: directory)
            for row in try assertLeftAlone(client, config, .failed, "with the entry") {
                assertError(of: row, contains: [directory.path], client.name)
            }

            try setMode(0o755, of: directory)
            try write("{}", to: config)
            try setMode(0o555, of: directory)
            try assertLeftAlone(client, config, .absent, "without the entry")
        }
    }

    private func setMode(_ mode: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
}

// MARK: - Linked config

extension MCPUninstallerFileClientTests {
    private var target: URL { root.appendingPathComponent("dotfiles/linked.json") }

    /// `text` in a file elsewhere, with a link to it in place of the config. Returns the link's destination.
    @discardableResult
    private func link(_ client: FileClient, _ config: URL, to text: String, relative: Bool = false) throws -> String {
        try write(text, to: target)
        try makeDirectory(config.deletingLastPathComponent())
        let up = String(repeating: "../", count: client.path.components(separatedBy: "/").count)
        let destination = relative ? "\(up)dotfiles/linked.json" : target.path
        try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: destination)
        return destination
    }

    func testLinkedConfigIsRewrittenAtItsTarget() throws {
        let original = #"{"a": 1, "mcpServers": {"ek-cli": {"command": "/old/ek-cli", "args": ["mcp"]}}}"#
        for relative in [false, true] {
            try forEachClient { client, config in
                let label = "relative link \(relative)"
                let destination = try link(client, config, to: original, relative: relative)
                try assertRemoved(
                    client, config, at: target, leaving: ["a": 1, "mcpServers": [String: Any]()], label)
                XCTAssertEqual(
                    try FileManager.default.destinationOfSymbolicLink(atPath: config.path), destination,
                    "\(client.name), \(label)")
                XCTAssertEqual(
                    try names(in: config.deletingLastPathComponent()), [config.lastPathComponent],
                    "\(client.name), \(label)")
            }
        }
    }

    /// An entry to delete is named by the path the client reads; a file to fix by where it is, as install does.
    func testErrorsForALinkedConfigNameTheRightFile() throws {
        try forEachClient { client, config in
            try link(client, config, to: #"{"mcpServers": {"ek-cli": {"url": "http://localhost:8000/mcp"}}}"#)
            for row in try assertLeftAlone(client, config, .failed, "another server") {
                XCTAssertEqual(row.error, foreignEntryError(config), client.name)
            }
            try write("not json", to: target)
            for row in try assertLeftAlone(client, config, .failed, "not json") {
                assertSaysToDeleteByHand(row, naming: target, client.name)
            }
        }
    }
}

extension MCPInstallerTestCase {
    /// Uninstalls for one client. None of these needs a program.
    fileprivate func uninstall(
        _ client: MCPClient, lenient: Bool = false, dryRun: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> MCPInstallResult {
        let results = installer().uninstall(clients: [client], lenient: lenient, dryRun: dryRun)
        XCTAssertEqual(results.map(\.client), [client], "one row per client", file: file, line: line)
        XCTAssertEqual(clis.calls, [], "\(client.name): ran a program", file: file, line: line)
        return try XCTUnwrap(results.first, file: file, line: line)
    }
}
