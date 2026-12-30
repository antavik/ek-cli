import Foundation
import XCTest

@testable import ekcliCore

/// What only the program itself shows about `ek-cli mcp init`. An empty home and `PATH` leave it no client to change.
final class MCPInitCommandTests: MCPInstallerTestCase {
    private func runInit(_ arguments: [String]) throws -> (status: Int32, payload: [String: Any]) {
        let result = try XCTUnwrap(
            ProcessRunner.run(
                builtProgram, arguments: ["mcp", "init"] + arguments,
                environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": bin.path], timeout: 30),
            "didn't start, or didn't end in time")
        let printed = "stdout: \(Self.string(result.stdout))\nstderr: \(Self.string(result.stderr))"
        let payload = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any]
        return (result.status, try XCTUnwrap(payload, "no JSON object on stdout\n\(printed)"))
    }

    /// Unlike a client named explicitly, one that isn't there is no failure.
    func testAllStandsForDetectedClientsOnly() throws {
        let (status, payload) = try runInit(["--agent", "all", "--dry-run"])
        XCTAssertEqual(status, 0)
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["action"] as? String }, Array(repeating: "skipped", count: 8))
    }

    func testNoAgentIsAnError() throws {
        let (status, payload) = try runInit([])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
    }
}
