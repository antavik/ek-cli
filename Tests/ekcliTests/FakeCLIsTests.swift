import Foundation
import XCTest

@testable import ekcliCore

/// What the uninstall tests rely on in `FakeCLIs`: a remove that was allowed really removes, and any other is reported.
final class FakeCLIsTests: MCPInstallerTestCase {
    private let claudeRemove = ["mcp", "remove", "--scope", "user", "ek-cli"]
    private let codexRemove = ["mcp", "remove", "ek-cli"]
    private let codexGet = ["mcp", "get", "ek-cli", "--json"]

    private func run(_ program: String, _ arguments: [String]) -> ProcessResult? {
        clis.run(bin.appendingPathComponent(program), arguments)
    }

    /// Passes only if the fake fails the test for this call.
    private func assertUnexpected(_ program: String, _ arguments: [String]) {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("unexpected call") }
        XCTExpectFailure("\(program) \(arguments)", options: options) {
            XCTAssertEqual(run(program, arguments)?.status, 64)
        }
    }

    func testClaudeRemoveDeletesOnlyTheEntry() throws {
        for directory in [nil, root.appendingPathComponent("claude-config")] {
            environment["CLAUDE_CONFIG_DIR"] = directory?.path
            clis.allowsRemove = true
            let config = (directory ?? home).appendingPathComponent(".claude.json")
            try write(
                #"{"count": 3, "mcpServers": {"ek-cli": {"command": "a"}, "web": {"command": "b"}}}"#, to: config)

            XCTAssertEqual(run("claude", claudeRemove)?.status, 0)

            let left = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? NSDictionary
            XCTAssertEqual(left, ["count": 3, "mcpServers": ["web": ["command": "b"]]])
        }
        XCTAssertEqual(clis.removes.map(\.arguments), [claudeRemove, claudeRemove])
    }

    func testCodexRemoveForgetsTheEntry() {
        clis.allowsRemove = true
        clis.codexEntry = [executable, "mcp"]
        XCTAssertEqual(run("codex", codexGet)?.status, 0)
        XCTAssertEqual(run("codex", codexRemove)?.status, 0)
        let answer = run("codex", codexGet)
        XCTAssertEqual(answer?.status, 1)
        XCTAssertEqual(
            answer.map { Self.string($0.stderr) }, "Error: No MCP server named 'ek-cli' found.\n")
        XCTAssertEqual(clis.removes.map(\.arguments), [codexRemove])
    }

    /// An answer set for removes is no permission for them.
    func testRemoveIsUnexpectedUntilAllowed() throws {
        try addProgram("claude")
        XCTAssertEqual(try install(.agent(.claude)).action, .installed)
        clis.codexEntry = [executable, "mcp"]
        for answer in [FakeCLIs.Answer.realistic, .fixed(FakeCLIs.result(0))] {
            clis.onRemove = answer
            try assertNothingWritten("refused") {
                assertUnexpected("claude", claudeRemove)
                assertUnexpected("codex", codexRemove)
            }
        }
        XCTAssertEqual(clis.codexEntry, [executable, "mcp"])
    }

    func testRemoveInAnotherSpellingIsAlwaysUnexpected() {
        clis.allowsRemove = true
        clis.onRemove = .fixed(FakeCLIs.result(0))
        assertUnexpected("claude", ["mcp", "remove", "ek-cli"])
        assertUnexpected("claude", ["mcp", "remove", "--scope", "project", "ek-cli"])
        assertUnexpected("claude", ["mcp", "remove", "--scope", "user", "web"])
        assertUnexpected("codex", ["mcp", "remove", "web"])
        assertUnexpected("codex", codexRemove + ["--force"])
        assertUnexpected("opencode", codexRemove)
    }
}
