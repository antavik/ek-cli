import ArgumentParser
import XCTest

@testable import ekcliCore

/// `event add` and `event update` send `--location` text to Apple's geocoding service only when `--geocode` asks for
/// it, so an address stays on the Mac by default.
final class LocationOptionsTests: XCTestCase {
    func testLocationIsGeocodedOnlyWhenAskedFor() throws {
        let cases: [(flags: [String], geocode: Bool)] = [
            ([], false),
            (["--geocode"], true),
            // 1.x scripts pass `--no-geocode`; it parses and means no lookup.
            (["--no-geocode"], false),
        ]
        for (flags, geocode) in cases {
            let options = try LocationOptions.parse(["--location", "221B Baker Street"] + flags)
            XCTAssertEqual(options.location, "221B Baker Street", "\(flags)")
            XCTAssertEqual(options.geocode, geocode, "\(flags)")
        }
    }

    /// `--geocode` without a location, or with an empty one, has nothing to look up.
    func testGeocodeWithoutLocationIsRejected() {
        XCTAssertThrowsError(try LocationOptions.parse(["--geocode"])) { error in
            XCTAssertTrue(
                LocationOptions.message(for: error).contains("--location"),
                LocationOptions.message(for: error))
        }
        XCTAssertThrowsError(try LocationOptions.parse(["--location", "", "--geocode"]))
    }
}
