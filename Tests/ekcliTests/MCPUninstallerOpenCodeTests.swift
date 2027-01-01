import Foundation
import XCTest

@testable import ekcliCore

/// Uninstall for OpenCode, whose config ek-cli only reads: the row says what to delete. Then all clients in one run.
final class MCPUninstallerOpenCodeTests: MCPInstallerTestCase {
    private let opencode = MCPClient.agent(.opencode)

    private var directory: URL { home.appendingPathComponent(".config/opencode") }
    private var usualFile: URL { directory.appendingPathComponent("opencode.json") }
    private var jsonc: URL { directory.appendingPathComponent("opencode.jsonc") }

    private var ownEntry: String { #"{"type": "local", "command": ["\#(executable)", "mcp"], "enabled": true}"# }
    private let remoteEntry = #"{"type": "remote", "url": "http://localhost:8000/mcp"}"#

    private func nested(_ entry: String) -> String { #"{"mcp": {"servers": {"ek-cli": \#(entry)}}}"# }
    private func direct(_ entry: String) -> String { #"{"mcp": {"ek-cli": \#(entry)}}"# }

    /// A dry run and a real one, each with and without the program, which is never run. Both report the same and leave
    /// every file as it is.
    private func assertOnlyReads(
        _ action: MCPInstallResult.Action, _ label: String, line: UInt = #line,
        check: (MCPInstallResult, _ label: String) -> Void
    ) throws {
        for isOnPath in [false, true] {
            if isOnPath { try addProgram("opencode") }
            clis.allowsRemove = isOnPath
            for dryRun in [true, false] {
                let label = "\(label), on PATH \(isOnPath), dry run \(dryRun)"
                try assertNothingWritten(label, line: line) {
                    let results = installer().uninstall(clients: [opencode], lenient: isOnPath, dryRun: dryRun)
                    XCTAssertEqual(results.map(\.client), [opencode], label, line: line)
                    let row = try XCTUnwrap(results.first, label, line: line)
                    XCTAssertEqual(row.action, action, "\(label): \(row.error ?? "")", line: line)
                    XCTAssertNil(row.backupPath, label, line: line)
                    XCTAssertNil(row.note, label, line: line)
                    check(row, label)
                }
            }
        }
        XCTAssertEqual(clis.calls, [], label, line: line)
    }

    private func assertToDelete(_ error: String, first: URL, _ label: String, line: UInt = #line) throws {
        try assertOnlyReads(.failed, label, line: line) { row, label in
            XCTAssertEqual(row.error, error, label, line: line)
            XCTAssertEqual(row.path, first.path, label, line: line)
        }
    }

    // MARK: - No entry

    func testNoEntryIsAbsent() throws {
        let configs = [nil, "{}", #"{"mcp": {}}"#, #"{"mcp": {"servers": {"web": \#(remoteEntry)}}}"#]
        for config in configs {
            try resetSandbox()
            if let config { try write(config, to: usualFile) }
            try assertOnlyReads(.absent, config ?? "no file") { row, label in
                XCTAssertNil(row.path, label)
                XCTAssertNil(row.error, label)
            }
        }
    }

    // MARK: - What to delete

    func testOwnEntryIsToBeDeletedByHand() throws {
        for (config, keyPath) in [(nested(ownEntry), "mcp.servers"), (direct(ownEntry), "mcp")] {
            try resetSandbox()
            // Comments and a trailing comma: OpenCode allows both, and a rewrite would lose them.
            try write("// mine\n\(config.dropLast()), /* end */}\n", to: usualFile)
            try assertToDelete(
                "OpenCode has no command to remove an MCP server, and ek-cli does not rewrite its config. To remove "
                    + #"the server, delete "ek-cli" under "\#(keyPath)" in \#(usualFile.path), then restart OpenCode. "#
                    + #"Run this command again to check: it should report "absent"."#,
                first: usualFile, keyPath)
        }
    }

    func testEveryPlaceIsNamedInTheOrderItIsRead() throws {
        let ownDirectoryFile = root.appendingPathComponent("own/opencode.json")
        let ownFile = root.appendingPathComponent("elsewhere/my-config.json")
        environment["OPENCODE_CONFIG_DIR"] = ownDirectoryFile.deletingLastPathComponent().path
        environment["OPENCODE_CONFIG"] = ownFile.path
        let start =
            "OpenCode has no command to remove an MCP server, and ek-cli does not rewrite its config. To remove the "
            + "server, delete "
        let end =
            #", then restart OpenCode. Run this command again to check: it should report "absent"."#

        try write(nested(ownEntry), to: ownFile)
        try assertToDelete(
            start + #""ek-cli" under "mcp.servers" in \#(ownFile.path)"# + end, first: ownFile, "OPENCODE_CONFIG")

        try write(direct(ownEntry), to: ownDirectoryFile)
        try assertToDelete(
            start + #""ek-cli" under "mcp" in \#(ownDirectoryFile.path)"#
                + #", and under "mcp.servers" in \#(ownFile.path)"# + end,
            first: ownDirectoryFile, "and OPENCODE_CONFIG_DIR")

        try write(direct(ownEntry), to: jsonc)
        try write(#"{"mcp": {"ek-cli": \#(ownEntry), "servers": {"ek-cli": \#(ownEntry)}}}"#, to: usualFile)
        try assertToDelete(
            start + #""ek-cli" under "mcp.servers" in \#(usualFile.path)"#
                + #", and under "mcp" in \#(usualFile.path), and under "mcp" in \#(jsonc.path)"#
                + #", and under "mcp" in \#(ownDirectoryFile.path)"#
                + #", and under "mcp.servers" in \#(ownFile.path)"# + end,
            first: usualFile, "every place")
    }

    /// It is named with the others, because OpenCode has one server of that name, but with a warning.
    func testEntryOfAnotherServerIsPointedOut() throws {
        let others = [
            remoteEntry, #"{"type": "local", "command": ["/usr/bin/python3", "mcp"]}"#,
            #"{"type": "local", "command": ["\#(executable)", "serve"]}"#, #""ek-cli mcp""#,
        ]
        func warning(_ keyPath: String, _ file: URL) -> String {
            #" The entry under "\#(keyPath)" in \#(file.path) is not one that starts ek-cli; "#
                + "delete it only if you mean to."
        }
        for other in others {
            try resetSandbox()
            try write(nested(other), to: usualFile)
            let single =
                "OpenCode has no command to remove an MCP server, and ek-cli does not rewrite its config. To remove "
                + #"the server, delete "ek-cli" under "mcp.servers" in \#(usualFile.path), then restart OpenCode. "#
                + #"Run this command again to check: it should report "absent"."#
            try assertToDelete(single + warning("mcp.servers", usualFile), first: usualFile, "only \(other)")

            // Its own entry comes between two others and gets no warning.
            try write(#"{"mcp": {"ek-cli": \#(ownEntry), "servers": {"ek-cli": \#(other)}}}"#, to: usualFile)
            try write(direct(other), to: jsonc)
            let several =
                "OpenCode has no command to remove an MCP server, and ek-cli does not rewrite its config. To remove "
                + #"the server, delete "ek-cli" under "mcp.servers" in \#(usualFile.path), and under "mcp" in "#
                + #"\#(usualFile.path), and under "mcp" in \#(jsonc.path), then restart OpenCode. "#
                + #"Run this command again to check: it should report "absent"."#
            try assertToDelete(
                several + warning("mcp.servers", usualFile) + warning("mcp", jsonc), first: usualFile,
                "beside ek-cli's, \(other)")
        }
    }

    // MARK: - Configs that can't be read

    /// Even beside an entry that was found: the list of what to delete would not be complete.
    func testUnreadableConfigFails() throws {
        for (config, problem) in [(#"{"mcp": {"#, " is not valid JSON."), ("[]", " does not hold a JSON object.")] {
            try resetSandbox()
            try write(nested(ownEntry), to: usualFile)
            try write(config, to: jsonc)
            try assertOnlyReads(.failed, config) { row, label in
                XCTAssertEqual(row.error, jsonc.path + problem, label)
            }
        }
    }

    func testRelativeLocationFails() throws {
        for variable in ["XDG_CONFIG_HOME", "OPENCODE_CONFIG_DIR", "OPENCODE_CONFIG"] {
            try resetSandbox()
            try write(nested(ownEntry), to: usualFile)
            environment[variable] = "my-config"
            try assertOnlyReads(.failed, variable) { row, label in
                assertError(of: row, contains: [variable, "my-config"], label)
            }
        }
    }

    // MARK: - All clients

    func testEveryClientOnAnEmptyMac() throws {
        for dryRun in [true, false] {
            try assertNothingWritten("dry run \(dryRun)") {
                let results = installer().uninstall(clients: MCPClient.allCases, lenient: true, dryRun: dryRun)
                XCTAssertEqual(results.map(\.client), MCPClient.allCases)
                XCTAssertEqual(
                    results.map(\.action), MCPClient.allCases.map { $0 == .agent(.codex) ? .skipped : .absent },
                    "dry run \(dryRun)")
                XCTAssertEqual(results.compactMap(\.note), [], "dry run \(dryRun)")
                XCTAssertFalse(MCPInstaller.uninstallOutput(results, dryRun: dryRun).isError, "dry run \(dryRun)")
            }
        }
        XCTAssertEqual(clis.calls, [])
    }

    func testOutputNamesOpenCodeBesideClientsThatWereChanged() throws {
        let clients: [MCPClient] = [.agent(.claude), .agent(.codex), opencode]
        for program in ["claude", "codex", "opencode"] { try addProgram(program) }
        for client in clients { XCTAssertEqual(try install(client).action, .installed, client.name) }
        clis.allowsRemove = true

        let results = installer().uninstall(clients: clients, lenient: false, dryRun: false)

        XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled, .failed])
        let payload = MCPInstaller.uninstallOutput(results, dryRun: false).toDictionary()
        XCTAssertEqual(payload["status"] as? String, "error")
        XCTAssertEqual(payload["error"] as? String, "Failed to unregister ek-cli from OpenCode")
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["path"] as? String }, [nil, nil, usualFile.path])
    }
}
