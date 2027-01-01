import Foundation
import XCTest

@testable import ekcliCore

/// What only the program itself shows about `ek-cli mcp install`. An empty home and `PATH` leave it no client to change.
final class MCPInstallCommandTests: MCPInstallerTestCase {
    /// Unlike a client named explicitly, one that isn't there is no failure.
    func testAllStandsForDetectedClientsOnly() throws {
        let (status, payload) = try runForPayload(["mcp", "install", "--agent", "all", "--dry-run"])
        XCTAssertEqual(status, 0)
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["action"] as? String }, Array(repeating: "skipped", count: 8))
    }

    func testNoAgentIsAnError() throws {
        let (status, payload) = try runForPayload(["mcp", "install"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
    }
}
