import Foundation
import XCTest

@testable import ekcliCore

/// The rule shared by the clients configured through their own program: Claude
/// Code, Codex and OpenCode. `FakeCLIs` fails a test that removes an entry.
final class MCPInstallerCLIClientTests: MCPInstallerTestCase {
    private struct CLIClient {
        let client: MCPClient
        let program: String
        /// Its existence, with the program's, is what "detected" means.
        let directory: String
        /// How the command to run by hand begins, up to what depends on the path.
        let manualCommand: String
        /// What has to be run before it when there is another entry.
        var removeCommand: String?
    }

    private let clients = [
        CLIClient(
            client: .agent(.claude), program: "claude", directory: ".claude",
            manualCommand: "claude mcp add-json --scope user ek-cli ",
            removeCommand: "claude mcp remove --scope user ek-cli"),
        CLIClient(
            client: .agent(.codex), program: "codex", directory: ".codex", manualCommand: "codex mcp add ek-cli -- "),
        CLIClient(
            client: .agent(.opencode), program: "opencode", directory: ".config/opencode",
            manualCommand: "opencode mcp add --global ek-cli -- "),
    ]

    private let codexGet = ["mcp", "get", "ek-cli", "--json"]

    /// Each client gets an empty home with its program.
    private func forEachClient(_ body: (CLIClient) throws -> Void) throws {
        for client in clients {
            try resetSandbox()
            try addProgram(client.program)
            try body(client)
        }
    }

    private func addArguments(for client: CLIClient) -> [String] {
        switch client.program {
        case "claude":
            return [
                "mcp", "add-json", "--scope", "user", "ek-cli",
                #"{"args":["mcp"],"command":"\#(executable)","type":"stdio"}"#,
            ]
        case "codex": return ["mcp", "add", "ek-cli", "--", executable, "mcp"]
        default: return ["mcp", "add", "--global", "ek-cli", "--", executable, "mcp"]
        }
    }

    private func register(_ command: String, arguments: [String] = ["mcp"], with client: CLIClient) throws {
        switch client.program {
        case "claude":
            try write(
                """
                {"mcpServers": {"ek-cli": {"type": "stdio", "command": "\(command)", "args": \(Self.json(arguments))}}}
                """, to: clis.claudeConfig)
        case "codex":
            clis.codexEntry = [command] + arguments
        default:
            try write(
                #"{"mcp": {"servers": {"ek-cli": {"type": "local", "command": \#(Self.json([command] + arguments))}}}}"#,
                to: clis.opencodeDirectory.appendingPathComponent("opencode.json"))
        }
    }

    // MARK: - No entry yet

    func testAbsentEntryIsAddedAndConfirmed() throws {
        try forEachClient { client in
            let row = try install(client.client)
            XCTAssertEqual(row.action, .installed, "\(client.program): \(row.error ?? "")")
            XCTAssertNil(row.error, client.program)
            XCTAssertNil(row.backupPath, "\(client.program): ek-cli wrote no file itself")
            XCTAssertTrue(
                row.note?.contains("Restart \(client.client.displayName) to load the server.") ?? false,
                "\(client.program): \(row.note ?? "no note")")

            let add = addArguments(for: client)
            XCTAssertEqual(
                clis.calls.map(\.arguments), client.program == "codex" ? [codexGet, add, codexGet] : [add],
                client.program)
            XCTAssertEqual(
                Set(clis.calls.map(\.program)), [bin.appendingPathComponent(client.program).path], client.program)
        }
    }

    func testDryRunOnlyReads() throws {
        try forEachClient { client in
            try assertNothingWritten(client.program) {
                XCTAssertEqual(try install(client.client, dryRun: true).action, .wouldInstall, client.program)
            }
            XCTAssertEqual(
                clis.calls.map(\.arguments), client.program == "codex" ? [codexGet] : [], client.program)
        }
    }

    // MARK: - Failed add

    /// Exit status 0 isn't proof: the entry has to be there afterwards.
    func testAddWithoutEffectFails() throws {
        try forEachClient { client in
            clis.onAdd = .fixed(FakeCLIs.result(0))
            let row = try install(client.client)
            XCTAssertEqual(row.action, .failed, client.program)
            XCTAssertEqual(clis.adds.count, 1, client.program)
            assertError(of: row, contains: [client.manualCommand, executable], client.program)
            XCTAssertNil(row.note, "\(client.program): nothing to restart for")
        }
    }

    func testFailedAddReportsWhatTheProgramSaid() throws {
        try forEachClient { client in
            clis.onAdd = .fixed(FakeCLIs.result(1, stderr: "\n\n  managed by your administrator  \n\n"))
            let row = try install(client.client)
            XCTAssertEqual(row.action, .failed, client.program)
            XCTAssertEqual(clis.adds.count, 1, client.program)
            assertError(
                of: row, contains: ["managed by your administrator", client.manualCommand, executable],
                client.program)
            XCTAssertFalse(
                row.error?.contains("\n\n  managed") ?? false, "\(client.program): not trimmed: \(row.error ?? "")")
        }
    }

    func testLongComplaintIsCutShort() throws {
        try forEachClient { client in
            clis.onAdd = .fixed(FakeCLIs.result(1, stderr: String(repeating: "#", count: 5_000)))
            let row = try install(client.client)
            XCTAssertEqual(row.action, .failed, client.program)
            let length = row.error?.filter { $0 == "#" }.count ?? 0
            XCTAssertTrue((400...500).contains(length), "\(client.program): \(length) characters")
        }
    }

    func testProgramThatDoesNotRunFails() throws {
        try forEachClient { client in
            clis.onAdd = .fixed(nil)
            let row = try install(client.client)
            XCTAssertEqual(row.action, .failed, client.program)
            assertError(of: row, contains: [client.manualCommand], client.program)
        }
    }

    /// A program can fail, or run out of time, after it has written its config.
    func testAddThatFailsAfterItsEffectIsInstalled() throws {
        let results: [(label: String, result: ProcessResult?)] = [
            ("status 1", FakeCLIs.result(1, stderr: "cannot refresh the cache")), ("no result", nil),
        ]
        for (outcome, result) in results {
            try forEachClient { client in
                let label = "\(client.program), \(outcome)"
                clis.onAdd = .effective(result)
                let row = try install(client.client)
                XCTAssertEqual(row.action, .installed, "\(label): \(row.error ?? "")")
                XCTAssertNil(row.error, label)
                XCTAssertEqual(clis.adds.count, 1, label)
            }
        }
    }

    // MARK: - Existing entry

    /// ek-cli adds its entry without the flag, but one that the user gave the flag starts the same server.
    func testSameEntryIsUnchanged() throws {
        let accepted = [["mcp"], ["mcp", "--disclaim"]]
        for (arguments, dryRun) in accepted.flatMap({ [($0, true), ($0, false)] }) {
            try forEachClient { client in
                let label = "\(client.program), \(arguments), dry run \(dryRun)"
                try register(executable, arguments: arguments, with: client)
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .unchanged, "\(label): \(row.error ?? "")")
                    XCTAssertNil(row.note, label)
                }
                XCTAssertEqual(clis.adds, [], label)
            }
        }
    }

    func testDifferentEntryIsNotReplaced() throws {
        for dryRun in [true, false] {
            try forEachClient { client in
                let label = "\(client.program), dry run \(dryRun)"
                try register("/old/ek-cli", with: client)
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .failed, label)
                    XCTAssertNil(row.backupPath, label)
                    let commands = [client.removeCommand, client.manualCommand].compactMap { $0 }
                    assertError(of: row, contains: commands + [executable], label)
                }
                XCTAssertEqual(clis.adds, [], label)
            }
        }
    }

    /// The command is for pasting into a shell: an apostrophe ends single quotes, so it is written as `'\''`.
    func testCommandToRunByHandIsQuoted() throws {
        let cases = [
            (path: "/Applications/My Tools/ek-cli", escaped: "/Applications/My Tools/ek-cli"),
            (path: "/Volumes/Sam's Disk/ek-cli", escaped: #"/Volumes/Sam'\''s Disk/ek-cli"#),
        ]
        for (path, escaped) in cases {
            executable = path
            try forEachClient { client in
                let label = "\(client.program), \(path)"
                try register("/old/ek-cli", with: client)
                let row = try install(client.client)
                XCTAssertEqual(row.action, .failed, label)
                XCTAssertEqual(clis.adds, [], label)
                let operands =
                    client.program == "claude"
                    ? #"'{"args":["mcp"],"command":"\#(escaped)","type":"stdio"}'"# : "'\(escaped)' mcp"
                assertError(of: row, contains: [client.manualCommand + operands], label)
                XCTAssertFalse(
                    row.error?.contains("--disclaim") ?? false,
                    "\(label): these clients are set up without the flag: \(row.error ?? "")")
            }
            // Quoting is for the shell; the program itself gets the bare path.
            try forEachClient { client in
                let label = "\(client.program), \(path)"
                XCTAssertEqual(try install(client.client).action, .installed, label)
                XCTAssertEqual(clis.adds.map(\.arguments), [addArguments(for: client)], label)
            }
        }
    }

    // MARK: - Program not installed

    func testMissingProgram() throws {
        for client in clients {
            try resetSandbox()
            try makeDirectory(home.appendingPathComponent(client.directory))
            try assertNothingWritten(client.program) {
                let named = try install(client.client)
                XCTAssertEqual(named.action, .failed, client.program)
                assertError(of: named, contains: [client.manualCommand, executable], client.program)

                let skipped = try install(client.client, onlyDetected: true)
                XCTAssertEqual(skipped.action, .skipped, client.program)
                XCTAssertNil(skipped.error, client.program)
            }
            XCTAssertEqual(clis.calls, [], client.program)
        }
    }

    // MARK: - Relative locations

    func testRelativeLocationFails() throws {
        let variables = [
            ("CLAUDE_CONFIG_DIR", "claude"), ("CODEX_HOME", "codex"),
            ("OPENCODE_CONFIG_DIR", "opencode"), ("XDG_CONFIG_HOME", "opencode"),
            ("OPENCODE_CONFIG", "opencode"),
        ]
        for (variable, program) in variables {
            let client = try XCTUnwrap(clients.first { $0.program == program })
            for dryRun in [true, false] {
                let label = "\(variable), dry run \(dryRun)"
                try resetSandbox()
                try addProgram(program)
                environment[variable] = "my-config"
                try assertNothingWritten(label) {
                    let row = try install(client.client, dryRun: dryRun)
                    XCTAssertEqual(row.action, .failed, label)
                    assertError(of: row, contains: [variable, "my-config"], label)
                }
                XCTAssertEqual(clis.adds, [], label)
            }
        }
    }
}
