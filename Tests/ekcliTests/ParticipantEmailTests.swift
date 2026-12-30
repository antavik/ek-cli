import XCTest

@testable import ekcliCore

/// EventKit encodes a participant's email in its URL as `mailto:<address>`.
final class ParticipantEmailTests: XCTestCase {
    func testEmailAddressFromParticipantURL() throws {
        let cases: [(url: String, expected: String?)] = [
            ("mailto:a@example.com", "a@example.com"),
            // Foundation keeps the scheme in the case it was written.
            ("MAILTO:a@example.com", "a@example.com"),
            ("MailTo:a@example.com", "a@example.com"),
            // Only the leading scheme goes; the rest is returned as is, not percent-decoded.
            ("mailto:mailto:x@example.com", "mailto:x@example.com"),
            ("mailto:first.last+tag@example.com", "first.last+tag@example.com"),
            ("mailto:a%20b@example.com", "a%20b@example.com"),
            ("https://example.com/a", nil),
            ("tel:+15551234", nil),
            ("urn:uuid:6F9619FF-8B86-D011-B42D-00C04FC964FF", nil),
        ]
        for (string, expected) in cases {
            let url = try XCTUnwrap(URL(string: string), "URL(string:) rejected \(string.debugDescription)")
            XCTAssertEqual(EventKitManager.emailAddress(fromParticipantURL: url), expected, string)
        }
    }
}
