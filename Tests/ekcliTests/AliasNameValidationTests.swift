import XCTest

@testable import ekcliCore

/// A name that looks like a calendar ID redirects commands aimed at that calendar (including `calendar delete`), a
/// name with a comma can never be addressed, and padded, empty or control-character names are invisible in listings.
/// `validateAliasName` rejects all of those; `setAlias` validates first.
final class AliasNameValidationTests: ConfigSandboxTestCase {
    private let upperUUID = "4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F"
    private let mixedUUID = "4c5A2f1E-9b3D-4e7A-8f21-0a1B2c3D4e5F"

    private func validationError(
        for name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> ConfigError? {
        do {
            try ConfigManager.validateAliasName(name)
            XCTFail("expected \(name.debugDescription) to be rejected", file: file, line: line)
            return nil
        } catch let error as ConfigError {
            return error
        } catch {
            XCTFail(
                "expected ConfigError for \(name.debugDescription), got \(error)",
                file: file, line: line)
            return nil
        }
    }

    // ── validateAliasName ────────────────────────────────────────────────────

    func testRejectsUnaddressableOrMisleadingNames() {
        let rejected = [
            "",
            "  ",
            " work",
            "work ",
            "\twork",
            "a,b",  // comma: split by --calendar lists
            "work\nhome",
            "a\u{1B}b",  // ESC (C0 control)
            "\u{00A0}work",  // leading NBSP
            "work\u{00A0}",  // trailing NBSP
            "a\u{7F}b",  // DEL
            "a\u{9B}b",  // CSI (C1 control)
            "a\u{202E}b",  // right-to-left override (bidi)
            upperUUID,  // shadows a real calendar ID
            upperUUID.lowercased(),
            mixedUUID,
            "00000000-0000-0000-0000-000000000000",  // nil UUID is still UUID-shaped
        ]
        for name in rejected {
            let error = validationError(for: name)
            if let error = error {
                XCTAssertFalse(
                    error.message.isEmpty,
                    "empty explanation for \(name.debugDescription)")
            }
        }
    }

    /// "Control character" means the scalars `OutputFormatter.escapeControls(_:)` rewrites. ZWJ and other format
    /// characters are allowed, so emoji sequences are valid names.
    func testAcceptsOrdinaryNames() {
        let accepted = [
            "work", "my cal", "Work-2", "日本", "4C5A2F1E", "café",
            "a b c",
            "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",  // ZWJ emoji family sequence
        ]
        for name in accepted {
            XCTAssertNoThrow(
                try ConfigManager.validateAliasName(name),
                "\(name.debugDescription) should be a valid alias name")
        }
    }

    // ── setAlias ─────────────────────────────────────────────────────────────

    func testSetAliasRejectsInvalidNameWithoutTouchingDisk() {
        for name in ["a,b", upperUUID] {
            XCTAssertThrowsError(
                try ConfigManager.setAlias(name: name, id: "ID-1"),
                "setAlias should reject \(name.debugDescription)"
            ) { error in
                XCTAssertTrue(error is ConfigError, "expected ConfigError, got \(error)")
            }
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: ConfigManager.configDirectory.path),
                "validation of \(name.debugDescription) must run before the config directory or lock file is created")
        }
    }

    // ── Legacy configs ───────────────────────────────────────────────────────

    func testRemoveAliasDoesNotValidateSoLegacyEntriesStayRemovable() throws {
        try writeRawConfig(
            #"{"aliases":{"a,b":"ID-1"," pad":"ID-2","4C5A2F1E-9B3D-4E7A-8F21-0A1B2C3D4E5F":"ID-3"},"version":1}"#)

        XCTAssertTrue(try ConfigManager.removeAlias(name: "a,b"))
        let remaining = try ConfigManager.aliases()
        XCTAssertNil(remaining["a,b"])
        XCTAssertEqual(remaining[" pad"], "ID-2", "removing one entry must keep the others")
        XCTAssertEqual(remaining[upperUUID], "ID-3", "removing one entry must keep the others")

        XCTAssertTrue(try ConfigManager.removeAlias(name: " pad"))
        XCTAssertNil(try ConfigManager.aliases()[" pad"])

        XCTAssertTrue(try ConfigManager.removeAlias(name: upperUUID))
        XCTAssertNil(try ConfigManager.aliases()[upperUUID])
    }

    func testEmptyArgumentNeverResolvesThroughLegacyEmptyAlias() throws {
        try writeRawConfig(#"{"aliases":{"":"X"},"version":1}"#)
        XCTAssertEqual(
            try ConfigManager.resolveAlias(""), "",
            "an empty argument must never resolve to a calendar")
    }

    /// The lower-case key makes the lower-case assertion meaningful: without it, the lookup would miss anyway.
    func testUUIDShapedArgumentNeverResolvesThroughLegacyAlias() throws {
        let lowerUUID = upperUUID.lowercased()
        try writeRawConfig(
            """
            {"aliases":{"\(upperUUID)":"OTHER","\(lowerUUID)":"OTHER-LOWER"},"version":1}
            """)
        XCTAssertEqual(
            try ConfigManager.resolveAlias(upperUUID), upperUUID,
            "a calendar ID must reach its own calendar, not an alias's target")
        XCTAssertEqual(
            try ConfigManager.resolveAlias(lowerUUID), lowerUUID,
            "the lower-case spelling of a calendar ID must not be redirected either")
    }
}
