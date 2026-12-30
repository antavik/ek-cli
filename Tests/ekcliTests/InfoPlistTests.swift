import Foundation
import XCTest
import ekcliCore

@testable import ekcli

/// `Info.plist` is linked into the executable, where macOS reads the texts of the Calendar and Reminders prompts from
/// when ek-cli is its own subject for privacy permissions (started by an MCP client such as Claude Desktop).
final class InfoPlistTests: XCTestCase {
    private func infoPlist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    /// The version is written in one place, here: `dist.sh` stamps a release's version into the file, and the program
    /// reads it from its linked copy. Run as a program, since the tests' own main bundle is not ek-cli's.
    func testVersionOptionPrintsThePlistsVersion() throws {
        let plist = try infoPlist()
        let version = try XCTUnwrap(plist["CFBundleShortVersionString"] as? String)
        XCTAssertEqual(plist["CFBundleVersion"] as? String, version)

        let run = try XCTUnwrap(
            ProcessRunner.run(builtProgram, arguments: ["--version"], environment: [:], timeout: 60))
        XCTAssertEqual(String(bytes: run.stdout, encoding: .utf8), version + "\n")
    }

    /// Without its usage description macOS refuses the request without asking.
    func testEveryPermissionPromptHasItsText() throws {
        let plist = try infoPlist()
        for key in ["NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription"] {
            let text = try XCTUnwrap(plist[key] as? String, key)
            XCTAssertFalse(text.isEmpty, key)
        }
    }
}
