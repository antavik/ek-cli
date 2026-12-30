import CoreLocation
import EventKit
import XCTest

@testable import ekcliCore

/// Without `--geocode` the address stays local: no lookup is made, and the address is still the location title.
///
/// Only the static builder is exercised: an EventKitManager or event store would trigger a calendar permission prompt.
final class GeocodeLookupTests: XCTestCase {
    private let address = "221B Baker Street, London"

    func testNoGeocodeNeverCallsResolverAndKeepsAddressAsTitle() {
        var calls = 0
        let location = EventKitManager.structuredLocation(for: address, geocode: false) { _ in
            calls += 1
            return CLLocation(latitude: 1, longitude: 1)
        }
        XCTAssertEqual(calls, 0, "--no-geocode must not send the address anywhere")
        XCTAssertEqual(location.title, address)
        XCTAssertNil(location.geoLocation)
    }

    func testGeocodeAttachesResolvedCoordinate() throws {
        var received: [String] = []
        let resolved = CLLocation(latitude: 51.5, longitude: -0.12)
        let location = EventKitManager.structuredLocation(for: address, geocode: true) { query in
            received.append(query)
            return resolved
        }
        XCTAssertEqual(received, [address], "resolver should be called exactly once with the address")
        XCTAssertEqual(location.title, address)
        let geo = try XCTUnwrap(location.geoLocation)
        XCTAssertEqual(geo.coordinate.latitude, 51.5, accuracy: 1e-9)
        XCTAssertEqual(geo.coordinate.longitude, -0.12, accuracy: 1e-9)
        XCTAssertEqual(location.radius, 0)
    }

    func testGeocodeMissKeepsAddressWithoutCoordinate() {
        var calls = 0
        let location = EventKitManager.structuredLocation(for: address, geocode: true) { _ in
            calls += 1
            return nil
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(location.title, address)
        XCTAssertNil(location.geoLocation)
    }
}
