import Foundation
import XCTest

@testable import ekcliCore

/// Where the config file is for clients with several possible places or a shared file, and the registered-path note.
final class MCPInstallerLocationTests: MCPInstallerTestCase {
    // MARK: - LM Studio

    private struct LMStudioHome {
        let label: String
        var pointer: String?
        var hasCacheDirectory = false
        /// Relative to the sandbox's root.
        let expected: String
    }

    func testLMStudioHome() throws {
        let cases = [
            LMStudioHome(label: "no pointer", expected: "home/.lmstudio"),
            LMStudioHome(label: "cache directory", hasCacheDirectory: true, expected: "home/.cache/lm-studio"),
            LMStudioHome(label: "absolute pointer", pointer: "ROOT/models", expected: "models"),
            LMStudioHome(label: "pointer with a newline", pointer: " ROOT/models\n", expected: "models"),
            LMStudioHome(
                label: "pointer before cache", pointer: "ROOT/models", hasCacheDirectory: true, expected: "models"),
            LMStudioHome(label: "relative pointer", pointer: "models", expected: "home/.lmstudio"),
            LMStudioHome(
                label: "relative pointer, cache", pointer: "models", hasCacheDirectory: true,
                expected: "home/.cache/lm-studio"),
            LMStudioHome(label: "empty pointer", pointer: "\n", expected: "home/.lmstudio"),
            LMStudioHome(
                label: "empty pointer, cache", pointer: "", hasCacheDirectory: true,
                expected: "home/.cache/lm-studio"),
        ]
        for item in cases {
            try resetSandbox()
            if let pointer = item.pointer {
                try write(
                    pointer.replacingOccurrences(of: "ROOT", with: root.path),
                    to: home.appendingPathComponent(".lmstudio-home-pointer"))
            }
            if item.hasCacheDirectory { try makeDirectory(home.appendingPathComponent(".cache/lm-studio")) }

            let row = try install(.lmStudio)

            let config = root.appendingPathComponent(item.expected).appendingPathComponent("mcp.json")
            XCTAssertEqual(row.action, .installed, "\(item.label): \(row.error ?? "")")
            XCTAssertEqual(row.path, config.path, item.label)
            XCTAssertTrue(FileManager.default.fileExists(atPath: config.path), item.label)
        }
    }

    // MARK: - Pi

    func testPiDirectoryFromTheEnvironment() throws {
        let cases = [
            "ROOT/pi": "pi/mcp.json",
            "~/custom pi": "home/custom pi/mcp.json",
            "": "home/.pi/agent/mcp.json",
        ]
        for (value, expected) in cases {
            try resetSandbox()
            environment["PI_CODING_AGENT_DIR"] = value.replacingOccurrences(of: "ROOT", with: root.path)
            let row = try install(.agent(.pi))
            XCTAssertEqual(row.action, .installed, "\"\(value)\": \(row.error ?? "")")
            XCTAssertEqual(row.path, root.appendingPathComponent(expected).path, "\"\(value)\"")
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: root.appendingPathComponent(expected).path), "\"\(value)\"")
        }
    }

    /// Writing to the default location instead would report success for a file Pi never reads.
    func testRelativePiDirectoryFails() throws {
        environment["PI_CODING_AGENT_DIR"] = "my-pi"
        try makeDirectory(home.appendingPathComponent(".pi/agent"))
        for dryRun in [true, false] {
            try assertNothingWritten("dry run \(dryRun)") {
                let row = try install(.agent(.pi), dryRun: dryRun)
                XCTAssertEqual(row.action, .failed)
                assertError(of: row, contains: ["PI_CODING_AGENT_DIR", "my-pi"], "dry run \(dryRun)")
            }
        }
    }

    // MARK: - OpenCode

    /// The file OpenCode reads can't be found, and it may hold an entry, so nothing is added.
    func testRelativeOpenCodeConfigFileFails() throws {
        for dryRun in [true, false] {
            try resetSandbox()
            try addProgram("opencode")
            environment["OPENCODE_CONFIG"] = "my-config.json"
            try assertNothingWritten("dry run \(dryRun)") {
                let row = try install(.agent(.opencode), dryRun: dryRun)
                XCTAssertEqual(row.action, .failed, "dry run \(dryRun)")
                assertError(
                    of: row, contains: ["OPENCODE_CONFIG is set to \"my-config.json\"", "absolute path"],
                    "dry run \(dryRun)")
            }
            XCTAssertEqual(clis.adds, [], "dry run \(dryRun)")
        }
    }

    // MARK: - Antigravity

    private let antigravityPair: [MCPClient] = [.agent(.antigravity), .agent(.antigravityIDE)]
    private var antigravityConfig: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }

    /// Two writes would show as a second row `unchanged`, or a second backup.
    func testAntigravityVariantsShareOneWrite() throws {
        try write("{}", to: antigravityConfig)

        let results = installer().install(clients: antigravityPair, onlyDetected: false, dryRun: false)

        XCTAssertEqual(results.map(\.client), antigravityPair)
        XCTAssertEqual(results.map(\.action), [.installed, .installed])
        XCTAssertEqual(results.map(\.path), [antigravityConfig.path, antigravityConfig.path])
        let backup = "mcp_config.json.\(Self.backupStamp).bak"
        let backupPath = antigravityConfig.deletingLastPathComponent().appendingPathComponent(backup)
            .resolvingSymlinksInPath().path
        XCTAssertEqual(
            results.map { $0.backupPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } },
            [backupPath, backupPath])
        XCTAssertEqual(
            try names(in: antigravityConfig.deletingLastPathComponent()), ["mcp_config.json", backup])
        XCTAssertEqual(
            results.map { $0.note?.contains("Restart \($0.client.displayName) ") }, [true, true],
            "each row names its own app")
    }

    func testAntigravityVariantsShareAFailure() throws {
        try write("[]", to: antigravityConfig)
        try assertNothingWritten("array root") {
            let results = installer().install(clients: antigravityPair, onlyDetected: false, dryRun: false)
            XCTAssertEqual(results.map(\.action), [.failed, .failed])
            XCTAssertNotNil(results.first?.error)
            XCTAssertEqual(results.first?.error, results.last?.error)
        }
    }

    // MARK: - Note about the registered path

    func testBuildFolderIsPointedOut() throws {
        executable = "/work/ek-cli/.build/debug/ek-cli"
        let row = try install(.claudeDesktop)
        XCTAssertEqual(row.action, .installed)
        let note = try XCTUnwrap(row.note)
        XCTAssertTrue(note.contains("Restart Claude Desktop to load the server."), note)
        XCTAssertTrue(note.contains("build folder"), note)
    }
}
