import XCTest

@testable import ekcliCore

/// ConfigManager derives every path from `ConfigManager.home`, so each test points it at a fresh temp root, away from
/// the developer's real home. Neither config directory is pre-created: the first save creates `.config/ek-cli`.
class ConfigSandboxTestCase: XCTestCase {
    var tempRoot: URL!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        ConfigManager.home = tempRoot
    }

    override func tearDown() {
        ConfigManager.home = FileManager.default.homeDirectoryForCurrentUser
        if let tempRoot = tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        tempRoot = nil
        super.tearDown()
    }

    /// The current config file, `<home>/.config/ek-cli/config.json`.
    var configFileURL: URL {
        ConfigManager.configDirectory.appendingPathComponent("config.json")
    }

    /// The ekctl 1.x config file, `<home>/.ekctl/config.json`.
    var legacyConfigFileURL: URL {
        ConfigManager.legacyConfigDirectory.appendingPathComponent("config.json")
    }

    /// Bypasses ConfigManager's alias-name validation, like a config written by hand or by an older ek-cli.
    func writeRawConfig(_ bytes: String) throws {
        try FileManager.default.createDirectory(
            at: ConfigManager.configDirectory,
            withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: configFileURL)
    }

    func writeLegacyConfig(_ bytes: String) throws {
        try FileManager.default.createDirectory(
            at: ConfigManager.legacyConfigDirectory,
            withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: legacyConfigFileURL)
    }
}
