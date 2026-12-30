import Foundation
import XCTest

@testable import ekcliCore

/// The clients whose JSON file ek-cli edits itself: Claude Desktop, LM Studio, Pi and both Antigravity variants.
final class MCPInstallerFileClientTests: MCPInstallerTestCase {
    private struct FileClient {
        let client: MCPClient
        let name: String
        /// The config file, relative to the home directory.
        let path: String
        /// What the client starts ek-cli with.
        var arguments = ["mcp"]
        /// What an entry can have and count as up to date: a flag added by hand is kept.
        var acceptedArguments = [["mcp"], ["mcp", "--disclaim"]]
    }

    private let clients = [
        FileClient(
            client: .claudeDesktop, name: "Claude Desktop",
            path: "Library/Application Support/Claude/claude_desktop_config.json"),
        // Without the flag macOS refuses it access to Calendar.
        FileClient(
            client: .lmStudio, name: "LM Studio", path: ".lmstudio/mcp.json",
            arguments: ["mcp", "--disclaim"], acceptedArguments: [["mcp", "--disclaim"]]),
        FileClient(client: .agent(.pi), name: "Pi", path: ".pi/agent/mcp.json"),
        FileClient(client: .agent(.antigravity), name: "Antigravity CLI", path: ".gemini/config/mcp_config.json"),
        FileClient(client: .agent(.antigravityIDE), name: "Antigravity IDE", path: ".gemini/config/mcp_config.json"),
    ]

    /// Each client gets an empty home.
    private func forEachClient(_ body: (FileClient, _ config: URL) throws -> Void) throws {
        for client in clients {
            try resetSandbox()
            try body(client, home.appendingPathComponent(client.path))
        }
    }

    // MARK: - Install

    func testInstallIntoNothing() throws {
        try forEachClient { client, config in
            let row = try install(client.client)
            XCTAssertEqual(row.action, .installed, "\(client.name): \(row.error ?? "")")
            XCTAssertEqual(row.path, config.path, client.name)
            XCTAssertNil(row.backupPath, client.name)
            XCTAssertNil(row.error, client.name)
            XCTAssertTrue(
                row.note?.contains("Restart \(client.name) to load the server.") ?? false,
                "\(client.name): \(row.note ?? "no note")")
            XCTAssertFalse(row.note?.contains("build folder") ?? false, client.name)
            let arguments = client.arguments.map { "        \"\($0)\"" }.joined(separator: ",\n")
            XCTAssertEqual(
                try text(at: config),
                """
                {
                  "mcpServers" : {
                    "ek-cli" : {
                      "args" : [
                \(arguments)
                      ],
                      "command" : "/opt/homebrew/bin/ek-cli"
                    }
                  }
                }

                """, client.name)
            XCTAssertEqual(try mode(of: config), 0o600, "\(client.name): a config can hold keys")
            XCTAssertEqual(
                try names(in: config.deletingLastPathComponent()), [config.lastPathComponent], client.name)
        }
    }

    func testInstallKeepsEverythingElseInTheConfig() throws {
        let original = """
            {"theme": "dark", "mcpServers": {"web": {"url": "https://example.com/mcp", "disabled": false}}, "count": 3}
            """
        try forEachClient { client, config in
            try write(original, to: config)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: config.path)

            let row = try install(client.client)

            XCTAssertEqual(row.action, .installed, "\(client.name): there was no ek-cli entry")
            XCTAssertEqual(row.path, config.path, client.name)
            let web: [String: Any] = ["url": "https://example.com/mcp", "disabled": false]
            let servers = ["web": web, "ek-cli": entry(arguments: client.arguments)]
            try assertConfig(
                at: config, is: ["theme": "dark", "count": 3, "mcpServers": servers], client.name)
            try assertBackup(of: config, in: row, holds: original, client.name)
            XCTAssertEqual(try mode(of: config), 0o640, "\(client.name): permissions changed")
        }
    }

    func testBlankFileCountsAsEmptyConfig() throws {
        for original in ["", " \n\t\n"] {
            try forEachClient { client, config in
                try write(original, to: config)
                let row = try install(client.client)
                XCTAssertEqual(row.action, .installed, "\(client.name): \(row.error ?? "")")
                try assertConfig(
                    at: config, is: ["mcpServers": ["ek-cli": entry(arguments: client.arguments)]], client.name)
                try assertBackup(of: config, in: row, holds: original, client.name)
            }
        }
    }

    // MARK: - Refusals

    func testUnusableConfigFailsAndIsLeftAlone() throws {
        let configs = [
            "not json", #"{"mcpServers": {"#, "{} // comment", "[]", #""text""#,
            #"{"mcpServers": []}"#, #"{"mcpServers": null}"#,
            #"{"mcpServers": {"ek-cli": "ek-cli mcp"}}"#, #"{"mcpServers": {"ek-cli": ["mcp"]}}"#,
        ]
        for (original, dryRun) in configs.flatMap({ [($0, false), ($0, true)] }) {
            try forEachClient { client, config in
                let label = "\(client.name), dry run \(dryRun), \(original)"
                try write(original, to: config)
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .failed, label)
                    XCTAssertEqual(row.path, config.path, label)
                    XCTAssertNil(row.backupPath, label)
                    // The entry to add by hand.
                    let words = ["mcpServers", "ek-cli", executable] + client.arguments
                    assertError(of: row, contains: words.map { "\"\($0)\"" }, label)
                    XCTAssertEqual(
                        row.error?.contains("--disclaim"), client.arguments.contains("--disclaim"),
                        "\(label): the flag is only for a client that needs it: \(row.error ?? "")")
                }
            }
        }
    }

    func testDirectoryThatCannotBeCreatedFails() throws {
        for dryRun in [true, false] {
            try forEachClient { client, config in
                let label = "\(client.name), dry run \(dryRun)"
                let directory = config.deletingLastPathComponent()
                try write("in the way", to: directory)
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .failed, label)
                    assertError(of: row, contains: [directory.path], label)
                }
            }
        }
    }

    // MARK: - Dry run

    func testDryRunWritesNothing() throws {
        let cases: [(original: String?, action: MCPInstallResult.Action)] = [
            (nil, .wouldInstall), ("{}", .wouldInstall),
            (#"{"mcpServers": {"ek-cli": {"command": "/old/ek-cli", "args": ["mcp"]}}}"#, .wouldUpdate),
        ]
        for (original, action) in cases {
            try forEachClient { client, config in
                let label = "\(client.name), \(original ?? "no file")"
                if let original { try write(original, to: config) }
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: true)
                    XCTAssertEqual(row.action, action, label)
                    XCTAssertEqual(row.path, config.path, label)
                    XCTAssertNil(row.backupPath, "\(label): no backup was made")
                }
            }
        }
    }

    // MARK: - Linked config

    func testLinkedConfigIsRewrittenAtItsTarget() throws {
        let original = #"{"mcpServers": {"ek-cli": {"command": "/old/ek-cli", "args": ["mcp"]}}}"#
        for isRelative in [false, true] {
            try forEachClient { client, config in
                let label = "\(client.name), relative link \(isRelative)"
                let target = root.appendingPathComponent("dotfiles/linked.json")
                try write(original, to: target)
                try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
                let up = String(repeating: "../", count: client.path.components(separatedBy: "/").count)
                let destination = isRelative ? "\(up)dotfiles/linked.json" : target.path
                try makeDirectory(config.deletingLastPathComponent())
                try FileManager.default.createSymbolicLink(
                    atPath: config.path, withDestinationPath: destination)

                let row = try install(client.client)

                XCTAssertEqual(row.action, .updated, "\(label): \(row.error ?? "")")
                XCTAssertEqual(row.path, config.path, "\(label): the path the client reads")
                XCTAssertEqual(
                    try FileManager.default.destinationOfSymbolicLink(atPath: config.path), destination, label)
                try assertConfig(
                    at: target, is: ["mcpServers": ["ek-cli": entry(arguments: client.arguments)]], label)
                try assertBackup(of: target, in: row, holds: original, label)
                XCTAssertEqual(try mode(of: target), 0o640, label)
                XCTAssertEqual(
                    try names(in: config.deletingLastPathComponent()), [config.lastPathComponent], label)
            }
        }
    }

    func testDanglingLinkFails() throws {
        for dryRun in [true, false] {
            try forEachClient { client, config in
                let label = "\(client.name), dry run \(dryRun)"
                try makeDirectory(config.deletingLastPathComponent())
                try makeDirectory(root.appendingPathComponent("dotfiles"))
                try FileManager.default.createSymbolicLink(
                    atPath: config.path,
                    withDestinationPath: root.appendingPathComponent("dotfiles/missing.json").path)
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .failed, label)
                    assertError(of: row, contains: [], label)
                }
            }
        }
    }
}

// MARK: - Existing entry

extension MCPInstallerFileClientTests {
    func testSameEntryIsUnchanged() throws {
        for (otherKeys, dryRun) in ["", #", "env": {"TZ": "UTC"}"#].flatMap({ [($0, false), ($0, true)] }) {
            try forEachClient { client, config in
                for arguments in client.acceptedArguments {
                    let existing =
                        #"{"command": "/opt/homebrew/bin/ek-cli", "args": \#(Self.json(arguments))\#(otherKeys)}"#
                    let label = "\(client.name), dry run \(dryRun), \(existing)"
                    try write(#"{"mcpServers": {"ek-cli": \#(existing)}}"#, to: config)
                    try assertNothingWritten(label) {
                        let row = try install(client.client, dryRun: dryRun)
                        XCTAssertEqual(row.action, .unchanged, label)
                        XCTAssertEqual(row.path, config.path, label)
                        XCTAssertNil(row.backupPath, label)
                        XCTAssertNil(row.note, "\(label): nothing to restart for")
                    }
                }
            }
        }
    }

    func testOutdatedEntryIsUpdatedAndKeepsItsOtherKeys() throws {
        let entries = [
            #"{"command": "/old/ek-cli", "args": ["mcp"], "env": {"TZ": "UTC"}}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["serve"], "env": {"TZ": "UTC"}}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp", "--disclaim", "-v"], "env": {"TZ": "UTC"}}"#,
            #"{"command": "/opt/homebrew/bin/ek-cli", "env": {"TZ": "UTC"}}"#,
        ]
        for existing in entries {
            let original = #"{"mcpServers": {"ek-cli": \#(existing), "other": {"command": "x"}}}"#
            try forEachClient { client, config in
                let label = "\(client.name), \(existing)"
                try write(original, to: config)
                let row = try install(client.client)
                XCTAssertEqual(row.action, .updated, label)
                XCTAssertTrue(row.note?.contains("Restart \(client.name)") ?? false, label)
                let updated = entry(arguments: client.arguments).merging(["env": ["TZ": "UTC"]]) { $1 }
                try assertConfig(
                    at: config, is: ["mcpServers": ["ek-cli": updated, "other": ["command": "x"]]], label)
                try assertBackup(of: config, in: row, holds: original, label)
            }
        }
    }

    /// What earlier versions of ek-cli registered with LM Studio.
    func testLMStudioEntryWithoutTheFlagIsUpdated() throws {
        try assertIsUpdatedWithTheFlag(
            #"{"command": "/opt/homebrew/bin/ek-cli", "args": ["mcp"], "env": {"TZ": "UTC"}}"#,
            for: try XCTUnwrap(clients.first { $0.client == .lmStudio }))
    }

    /// Only the path is out of date. The flag is the user's choice, even for a client ek-cli registers without it.
    func testFlagIsKeptWhenTheCommandIsUpdated() throws {
        for client in clients {
            try assertIsUpdatedWithTheFlag(
                #"{"command": "/old/ek-cli", "args": ["mcp", "--disclaim"], "env": {"TZ": "UTC"}}"#, for: client)
        }
    }

    /// `existing`, which has an `env`, is updated to an entry with the flag; a dry run says so without writing.
    private func assertIsUpdatedWithTheFlag(
        _ existing: String, for client: FileClient, line: UInt = #line
    ) throws {
        try resetSandbox()
        let config = home.appendingPathComponent(client.path)
        let original = #"{"mcpServers": {"ek-cli": \#(existing), "other": {"command": "x"}}}"#
        try write(original, to: config)
        try assertNothingWritten("\(client.name), dry run", line: line) {
            let row = try install(client.client, dryRun: true)
            XCTAssertEqual(row.action, .wouldUpdate, "\(client.name), dry run", line: line)
            XCTAssertNil(row.backupPath, "\(client.name): a dry run made a backup", line: line)
        }

        let row = try install(client.client)

        XCTAssertEqual(row.action, .updated, "\(client.name): \(row.error ?? "")", line: line)
        let updated = entry(arguments: ["mcp", "--disclaim"]).merging(["env": ["TZ": "UTC"]]) { $1 }
        try assertConfig(
            at: config, is: ["mcpServers": ["ek-cli": updated, "other": ["command": "x"]]], client.name, line: line)
        try assertBackup(of: config, in: row, holds: original, client.name, line: line)
    }

    /// A server at a URL is another kind of entry, so nothing of it stays, even when its command and arguments would
    /// do. Antigravity names the URL `serverUrl`.
    func testURLEntryIsReplacedWhole() throws {
        for client in clients {
            let programKeys = client.acceptedArguments.map {
                #""command": "/opt/homebrew/bin/ek-cli", "args": \#(Self.json($0))"#
            }
            for otherKeys in [#""headers": {"A": "b"}"#] + programKeys {
                for urlKey in ["url", "serverUrl"] {
                    try resetSandbox()
                    let config = home.appendingPathComponent(client.path)
                    let label = "\(client.name), \(urlKey), \(otherKeys)"
                    let original =
                        #"{"mcpServers": {"ek-cli": {"\#(urlKey)": "http://localhost:8000/mcp", \#(otherKeys)}}}"#
                    try write(original, to: config)
                    let row = try install(client.client)
                    XCTAssertEqual(row.action, .updated, label)
                    try assertConfig(
                        at: config, is: ["mcpServers": ["ek-cli": entry(arguments: client.arguments)]], label)
                    try assertBackup(of: config, in: row, holds: original, label)
                }
            }
        }
    }
}
