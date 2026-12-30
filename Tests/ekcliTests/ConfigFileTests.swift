import Foundation
import XCTest

@testable import ekcliCore

final class ConfigFileTests: XCTestCase {
    private var directory: URL!
    private var file: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ek-cli-config-file-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("mcp.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func mode(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    /// Runs `body` under a umask of its own; the umask belongs to the process.
    private func withUmask(_ mask: mode_t, _ body: () throws -> Void) rethrows {
        let previous = umask(mask)
        defer { umask(previous) }
        try body()
    }

    // MARK: - Atomic write

    func testNewFileHasExactlyTheModeAskedFor() throws {
        // 022 is the usual umask; 077 would take the group's 040 away.
        let cases: [(mask: mode_t, mode: mode_t)] = [(0o022, 0o600), (0o077, 0o640)]
        for (mask, mode) in cases {
            let new = directory.appendingPathComponent("\(mask).json")
            try withUmask(mask) {
                try ConfigFile.atomicWrite(Data("new".utf8), to: new, creatingWithMode: mode)
            }
            XCTAssertEqual(try self.mode(of: new), Int(mode), "umask \(mask)")
            XCTAssertEqual(try Data(contentsOf: new), Data("new".utf8))
        }
    }

    func testReplacedFileKeepsItsModeAndLeavesNoTempFile() throws {
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        try ConfigFile.atomicWrite(Data("new".utf8), to: file, creatingWithMode: 0o600)

        XCTAssertEqual(try mode(of: file), 0o644)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertEqual(try names(), ["mcp.json"])
    }

    func testNewFileWithoutAModeGetsTheDefaultOne() throws {
        let sibling = directory.appendingPathComponent("sibling.json")
        try Data("new".utf8).write(to: sibling)

        try ConfigFile.atomicWrite(Data("new".utf8), to: file, creatingWithMode: nil)

        XCTAssertEqual(try mode(of: file), try mode(of: sibling))
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
    }

    /// A directory can't be replaced by a file, so the rename fails.
    func testFailedWriteLeavesNoTempFile() throws {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        for mode in [nil, 0o600] as [mode_t?] {
            XCTAssertThrowsError(try ConfigFile.atomicWrite(Data("new".utf8), to: file, creatingWithMode: mode)) {
                XCTAssertTrue(ConfigFile.describe($0).hasPrefix("Cannot write \(file.path): "), "\($0)")
            }
            XCTAssertEqual(try names(), ["mcp.json"])
        }
    }

    // MARK: - Backup name

    func testBackupIsNamedAfterTheFileAndNeverOverwritesAnother() throws {
        let now = try XCTUnwrap(
            Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2027, month: 1, day: 5, hour: 9, minute: 8, second: 7)))

        let first = ConfigFile.backupLocation(for: file, now: now)
        XCTAssertEqual(first.path, directory.appendingPathComponent("mcp.json.20270105-090807.bak").path)

        try Data().write(to: first)
        let second = ConfigFile.backupLocation(for: file, now: now)
        XCTAssertEqual(second.lastPathComponent, "mcp.json.20270105-090807-2.bak")
    }

    // MARK: - Paths from the environment

    func testPathFromEnvironment() {
        let home = URL(fileURLWithPath: "/Users/someone")
        func path(_ value: String?) -> String? {
            let environment = value.map { ["CONFIG_DIR": $0] } ?? [:]
            return ConfigFile.path(fromEnvironment: "CONFIG_DIR", home: home, environment: environment)?.path
        }
        XCTAssertEqual(path("/opt/config"), "/opt/config")
        XCTAssertEqual(path("~"), "/Users/someone")
        XCTAssertEqual(path("~/x"), "/Users/someone/x")
        XCTAssertNil(path("relative/x"))
        XCTAssertNil(path(""))
        XCTAssertNil(path(nil))
    }
}
