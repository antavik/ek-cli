import XCTest

@testable import ekcliCore

/// How the ekctl 1.x config at ~/.ekctl/config.json is honoured: read until the first write, carried forward to
/// ~/.config/ek-cli/config.json by that write, never modified.
final class LegacyConfigTests: ConfigSandboxTestCase {
    func testLegacyConfigIsReadAndCarriedForwardOnFirstWrite() throws {
        let legacyBytes = #"{"aliases":{"work":"ABC-123"},"version":1}"#
        try writeLegacyConfig(legacyBytes)

        XCTAssertEqual(try ConfigManager.aliases(), ["work": "ABC-123"])

        try ConfigManager.setAlias(name: "home", id: "DEF-456")

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: configFileURL.path),
            "setAlias did not write \(configFileURL.path)")
        XCTAssertEqual(try ConfigManager.aliases(), ["work": "ABC-123", "home": "DEF-456"])
        XCTAssertEqual(
            try Data(contentsOf: legacyConfigFileURL), Data(legacyBytes.utf8),
            "the legacy config was modified")
    }

    /// `alias remove` is a write too: the rest goes into the new file, and the legacy file keeps the removed alias.
    func testRemovingAnAliasCarriesTheRestForward() throws {
        let legacyBytes = #"{"aliases":{"home":"DEF-456","work":"ABC-123"},"version":1}"#
        try writeLegacyConfig(legacyBytes)

        XCTAssertTrue(try ConfigManager.removeAlias(name: "work"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: configFileURL.path))
        XCTAssertEqual(try ConfigManager.aliases(), ["home": "DEF-456"])
        XCTAssertEqual(try Data(contentsOf: legacyConfigFileURL), Data(legacyBytes.utf8))
    }

    /// A stale legacy file must not resurface aliases the user has since moved past.
    func testLegacyConfigIsIgnoredOnceNewConfigExists() throws {
        try writeLegacyConfig(#"{"aliases":{"old":"OLD-1"},"version":1}"#)
        try writeRawConfig(#"{"aliases":{"new":"NEW-1"},"version":1}"#)

        XCTAssertEqual(try ConfigManager.aliases(), ["new": "NEW-1"])
        XCTAssertEqual(try ConfigManager.resolveAlias("old"), "old")
    }

    /// An unreadable new config is an error: the legacy file would bring back aliases since changed or removed.
    func testCorruptNewConfigDoesNotFallBackToLegacy() throws {
        try writeLegacyConfig(#"{"aliases":{"old":"OLD-1"},"version":1}"#)
        try writeRawConfig("not json")

        XCTAssertThrowsError(try ConfigManager.aliases()) { error in
            let message = error.localizedDescription
            XCTAssertTrue(
                message.contains("~/.config/ek-cli/config.json"),
                "error message should name the new config: \(message)")
        }
        XCTAssertThrowsError(try ConfigManager.resolveAlias("old"))
    }

    /// Writing past a corrupt legacy config would start the new file empty and silently drop the user's 1.x aliases.
    func testCorruptLegacyConfigBlocksWriteAndIsNamed() throws {
        try writeLegacyConfig("not json")

        XCTAssertThrowsError(try ConfigManager.setAlias(name: "work", id: "ID-1")) { error in
            XCTAssertTrue(error is ConfigError, "expected ConfigError, got \(type(of: error))")
            let message = error.localizedDescription
            XCTAssertTrue(
                message.contains("~/.ekctl/config.json"),
                "error message should name the legacy config: \(message)")
            XCTAssertFalse(
                message.contains(tempRoot.path),
                "error message shows the home directory: \(message)")
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: configFileURL.path),
            "setAlias wrote a new config despite the unreadable legacy one")
        XCTAssertEqual(try Data(contentsOf: legacyConfigFileURL), Data("not json".utf8))
    }

    /// The legacy file while it is the only one, the new file once a write has created it.
    func testConfigPathNamesTheFileInUse() throws {
        try writeLegacyConfig(#"{"aliases":{"work":"ABC-123"},"version":1}"#)
        XCTAssertEqual(ConfigManager.configPath(), "~/.ekctl/config.json")

        try ConfigManager.setAlias(name: "home", id: "DEF-456")
        XCTAssertEqual(ConfigManager.configPath(), "~/.config/ek-cli/config.json")
    }
}
