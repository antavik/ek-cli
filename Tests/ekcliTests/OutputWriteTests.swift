import XCTest

@testable import ekcliCore

/// `write(_:to:)` must write the bytes `print(output.format(format))` would: the formatted text plus one `\n`.
final class OutputWriteTests: XCTestCase {

    // MARK: - Helpers

    private func writtenBytes(
        _ output: CommandOutput, _ format: OutputFormat,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> Data {
        let stream = try XCTUnwrap(tmpfile(), "tmpfile() failed", file: file, line: line)
        defer { fclose(stream) }

        output.write(format, to: stream)

        XCTAssertEqual(fflush(stream), 0, "fflush failed", file: file, line: line)
        let handle = FileHandle(fileDescriptor: fileno(stream), closeOnDealloc: false)
        try handle.seek(toOffset: 0)
        return try handle.readToEnd() ?? Data()
    }

    private func expectedBytes(_ output: CommandOutput, _ format: OutputFormat) -> Data {
        Data((output.format(format) + "\n").utf8)
    }

    private func assertWriteMatchesPrint(
        _ output: CommandOutput, _ format: OutputFormat,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let written = try writtenBytes(output, format, file: file, line: line)
        let expected = expectedBytes(output, format)
        XCTAssertEqual(
            written, expected,
            "\(format): wrote \(written.count) bytes, expected \(expected.count)\n"
                + "written:  \(String(decoding: written, as: UTF8.self))\n"
                + "expected: \(String(decoding: expected, as: UTF8.self))",
            file: file, line: line)
    }

    // MARK: - Fixtures

    private static let listPayload = CommandOutput.success([
        "events": [
            [
                "id": "CAL:UID/RID=953161200",
                "title": "Café ☕️ with 👩‍👩‍👧‍👦",
                "url": "https://example.com/a/b",
                "calendar": ["id": "cal-1", "title": "Работа / Work"],
                "attendees": [
                    ["email": "a@example.com", "name": "Zoë"],
                    ["email": "b@example.com", "name": "李雷"],
                ],
                "durationMinutes": 90,
                "allDay": false,
                "location": NSNull(),
            ] as [String: Any],
            [
                "id": "2",
                "title": "Plain ASCII",
                "url": "https://example.com/x?y=1&z=2",
                "calendar": ["id": "cal-2", "title": "Home"],
                "attendees": [] as [[String: Any]],
                "durationMinutes": 30.5,
                "allDay": true,
                "location": "Room 1",
            ] as [String: Any],
            [
                "id": "3",
                "title": "🇳🇿 Kia ora",
                "calendar": ["id": "cal-1", "title": "Работа / Work"],
                "durationMinutes": -15,
                "allDay": false,
                "location": NSNull(),
            ] as [String: Any],
        ] as [[String: Any]],
        "count": 3,
    ])

    // MARK: - List payload

    func testListPayloadMatchesPrintForEveryFormat() throws {
        for format in OutputFormat.allCases {
            try assertWriteMatchesPrint(Self.listPayload, format)
        }
    }

    // MARK: - No rows

    func testEmptyListMatchesPrintForEveryFormat() throws {
        let output = CommandOutput.success(["events": [] as [[String: Any]]])
        for format in OutputFormat.allCases {
            try assertWriteMatchesPrint(output, format)
        }
    }

    // MARK: - Embedded NUL

    /// Every formatter escapes values (`\u0000`), but not CSV headers or text keys, so a NUL in a key reaches the
    /// output as a raw 0 byte. What follows it must be written too: a byte count, not `fputs`.
    func testEmbeddedNULDoesNotTruncateOutput() throws {
        let output = CommandOutput.success([
            "events": [
                ["id": "1", "title": "a\u{0}b", "k\u{0}ey": "after-nul"]
            ] as [[String: Any]]
        ])
        for format in OutputFormat.allCases {
            try assertWriteMatchesPrint(output, format)
        }
        for format in [OutputFormat.csv, .text] {
            XCTAssertTrue(
                expectedBytes(output, format).contains(0),
                "precondition: \(format) output should contain a raw NUL byte")
        }
    }

    // MARK: - JSON serialization failure

    /// A lone surrogate can't be encoded as UTF-8, so `JSONSerialization` fails and `format(.json)` falls back to an
    /// error string. Whatever that string is, `write` must produce the same bytes.
    func testUnserializableValueMatchesPrintForEveryFormat() throws {
        let loneSurrogate = NSString(characters: [0x41, 0xD800, 0x42], length: 3) as String
        let output = CommandOutput.success([
            "events": [
                ["id": "1", "title": loneSurrogate, "url": "https://example.com/a/b"]
            ] as [[String: Any]],
            "count": 1,
        ])
        for format in OutputFormat.allCases {
            try assertWriteMatchesPrint(output, format)
        }
    }
}
