import Foundation
import XCTest

@testable import ekcliCore

// MARK: - Output neutralisation (CSV formula injection, text/CSV control bytes)

/// Event titles, notes, locations and attendee names are written by anyone who
/// can send a calendar invitation. These tests pin how that text is neutralised:
///
/// - `--format text`: every control / line-breaking / bidi scalar is escaped, so one `key: value` pair is one physical
///   line and a value can't forge fields or records, or drive the terminal.
/// - `--format csv`: the same escaping except LF/CR/TAB (kept, inside a quoted cell), plus a `'` prefix on string cells
///   that a spreadsheet would read as a formula. RFC 4180 quoting works per unicode scalar.
/// - `--format json`: unchanged.
final class OutputNeutralisationTests: XCTestCase {

    // MARK: - Helpers

    private func events(_ rows: [[String: Any]]) -> CommandOutput {
        CommandOutput.success(["events": rows])
    }

    private func scalars(_ s: String) -> [UInt32] {
        s.unicodeScalars.map(\.value)
    }

    private func containsScalar(_ s: String, _ value: UInt32) -> Bool {
        s.unicodeScalars.contains { $0.value == value }
    }

    /// Compares the exact CSV scalar by scalar: a parse round-trip would hide quoting changes (`"x"` reads as `x`),
    /// and `String` equality equates canonically equivalent text, hiding a change around a `"` before a combining mark.
    private func assertCSV(
        _ rows: [[String: Any]], _ expected: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let csv = events(rows).format(.csv)
        XCTAssertEqual(
            scalars(csv), scalars(expected),
            "got \(csv.debugDescription), expected \(expected.debugDescription)",
            file: file, line: line)
    }

    // MARK: - escapeControls (helper table)

    func testEscapeControlsEscapesEveryListedScalarWhenKeepingNothing() {
        let cases: [(input: String, expected: String)] = [
            ("\n", "\\n"),
            ("\r", "\\r"),
            ("\t", "\\t"),
            ("\u{0}", "\\u0000"),
            ("\u{1B}", "\\u001B"),
            ("\u{1F}", "\\u001F"),
            ("\u{7F}", "\\u007F"),
            ("\u{80}", "\\u0080"),
            ("\u{9B}", "\\u009B"),
            ("\u{9F}", "\\u009F"),
            ("\u{2028}", "\\u2028"),
            ("\u{2029}", "\\u2029"),
            ("\u{202A}", "\\u202A"),
            ("\u{202B}", "\\u202B"),
            ("\u{202C}", "\\u202C"),
            ("\u{202D}", "\\u202D"),
            ("\u{202E}", "\\u202E"),
            ("\u{2066}", "\\u2066"),
            ("\u{2067}", "\\u2067"),
            ("\u{2068}", "\\u2068"),
            ("\u{2069}", "\\u2069"),
            ("a\r\nb", "a\\r\\nb"),
            ("\u{1B}[31mRED\u{1B}[0m", "\\u001B[31mRED\\u001B[0m"),
        ]
        for (input, expected) in cases {
            let out = OutputFormatter.escapeControls(input)
            XCTAssertEqual(
                scalars(out), scalars(expected),
                "escaping \(scalars(input)) gave \(out.debugDescription)")
        }
    }

    func testEscapeControlsLeavesOtherTextUntouched() {
        let unchanged = [
            "plain",
            " ",  // U+0020: first non-control
            "\u{A0}",  // NBSP: just past C1
            "\u{2027}",  // just before U+2028
            "\u{202F}",  // just past the bidi overrides
            "\u{206A}",  // just past the bidi isolates
            "\u{200E}\u{200F}",  // LRM / RLM marks are allowed
            "é",  // precomposed
            "e\u{301}",  // decomposed (combining acute)
            "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}",  // emoji ZWJ sequence
            "a\\b\\n",  // existing backslashes are not doubled
            "=1+1",  // formula guard is CSV-only
        ]
        for s in unchanged {
            XCTAssertEqual(
                scalars(OutputFormatter.escapeControls(s)), scalars(s),
                "\(s.debugDescription) should pass through unchanged")
        }
    }

    func testEscapeControlsKeepingTabsAndLineBreaksKeepsOnlyThoseThree() {
        let out = OutputFormatter.escapeControls(
            "\t\n\r\u{1B}\u{7F}\u{9B}\u{2028}\u{202E}\u{2066}",
            keepingTabsAndLineBreaks: true)
        XCTAssertEqual(scalars(out), scalars("\t\n\r\\u001B\\u007F\\u009B\\u2028\\u202E\\u2066"))
    }

    // MARK: - Text: one pair per line, no forged records

    func testTextNotesCannotForgeFieldsOrRecords() {
        let forged = "hi\n\nid: FORGED\ntitle: Fake"
        let rows: [[String: Any]] = [
            ["id": "real-1", "notes": forged, "title": "Real one"],
            ["id": "real-2", "notes": "ok", "title": "Real two"],
        ]
        let text = events(rows).format(.text)
        // Foundation splits on every LF scalar, so a CRLF pair (one Swift `Character`) still counts as a line break.
        let lines = text.components(separatedBy: "\n")

        XCTAssertFalse(lines.contains("id: FORGED"), "notes forged an id line:\n\(text)")
        XCTAssertFalse(lines.contains("title: Fake"), "notes forged a title line:\n\(text)")
        XCTAssertEqual(
            text.components(separatedBy: "\n\n").count, rows.count,
            "blank-line-separated blocks must match the number of events")
        XCTAssertTrue(
            lines.contains("notes: hi\\n\\nid: FORGED\\ntitle: Fake"),
            "expected literal backslash escapes on the notes line:\n\(text)")
        // 3 keys per record + 1 separator line between the two records.
        XCTAssertEqual(lines.count, 3 + 1 + 3)
    }

    /// Wiring only: `.text` runs values through `escapeControls` keeping nothing; the tables above pin each scalar.
    func testTextEscapesControlsAndLeavesOtherTextUnchanged() {
        let escaped = "a\r\nb\u{1B}[31m\u{9B}\u{202E}\u{2028}"  // CR LF, ESC, C1 CSI, RLO, LINE SEPARATOR
        let unchanged = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{E9}\u{200E}x"  // ZWJ emoji, é, LRM
        let text = events([["v": escaped + unchanged]]).format(.text)
        XCTAssertEqual(
            scalars(text),
            scalars("v: a\\r\\nb\\u001B[31m\\u009B\\u202E\\u2028" + unchanged),
            "got \(text.debugDescription)")
    }

    // MARK: - CSV: formula guard

    func testCSVPrefixesFormulaLookingStrings() {
        // `cell` is the title cell as written, quoting included.
        let cases: [(input: String, cell: String)] = [
            ("=1+1", "'=1+1"),
            ("+1", "'+1"),
            ("-1+1", "'-1+1"),
            ("@SUM(A1)", "'@SUM(A1)"),
            (" =1+1", "' =1+1"),
            ("\t=1+1", "'\t=1+1"),  // TAB stays real and does not force quoting
            // Quotes and a comma: prefixed, then quoted with inner `"` doubled.
            ("=HYPERLINK(\"http://x\",\"y\")", "\"'=HYPERLINK(\"\"http://x\"\",\"\"y\"\")\""),
            ("-5", "'-5"),  // a *string* that looks numeric is still text
            // Leading line breaks are whitespace (Unicode White_Space) too; the prefix goes inside the quotes.
            ("\n=1+1", "\"'\n=1+1\""),
            ("\r\n@SUM(A1)", "\"'\r\n@SUM(A1)\""),
            // Decided on the raw value: U+2028 is whitespace, so `=` is the first
            // significant scalar, though the cell then shows the escaped `\u2028`.
            ("\u{2028}=1+1", "'\\u2028=1+1"),
        ]
        for (input, cell) in cases {
            assertCSV([["id": "1", "title": input]], "id,title\r\n1," + cell)
        }
    }

    func testCSVLeavesOrdinaryStringsAlone() {
        assertCSV([["id": "1", "title": "Lunch"]], "id,title\r\n1,Lunch")
        assertCSV([["id": "1", "title": "a=b"]], "id,title\r\n1,a=b")
    }

    func testCSVNeverPrefixesNumbers() {
        assertCSV([["offset": -1.5, "priority": -1]], "offset,priority\r\n-1.5,-1")
    }

    func testCSVHeaderIsNotGuarded() {
        assertCSV([["@mention": "x", "title": "=1+1"]], "@mention,title\r\nx,'=1+1")
    }

    // MARK: - CSV: nested arrays

    func testCSVArrayCellIsEscapedButStillValidJSON() throws {
        let name = "Eve\u{202E}\u{9B}"
        // Sorted-key JSON, RLO and C1 CSI escaped as `\uXXXX`, no `'` prefix, quoted because it contains `"`.
        let cell = "\"[{\"\"name\"\":\"\"Eve\\u202E\\u009B\"\"}]\""
        assertCSV([["attendees": [["name": name]], "id": "1"]], "attendees,id\r\n" + cell + ",1")

        // Undo this one cell's CSV quoting: the escapes are JSON escapes, so it still decodes to the original name.
        let json = String(cell.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
        let decoded = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]]
        let decodedName = try XCTUnwrap(decoded?.first?["name"])
        XCTAssertEqual(scalars(decodedName), scalars(name))
    }

    // MARK: - CSV: control characters

    func testCSVEscapesESCButKeepsNewlinesInQuotedCell() {
        // ESC is not whitespace, so the title is not prefixed, and its escaped form needs no quoting.
        assertCSV(
            [["notes": "line1\nline2", "title": "\u{1B}[31mRED"]],
            "notes,title\r\n\"line1\nline2\",\\u001B[31mRED")
    }

    func testCSVQuotesCellsContainingCarriageReturnsOrQuotes() {
        // `cell` is the notes cell as written, quoting included.
        let cases: [(notes: String, cell: String)] = [
            ("a\r\nb", "\"a\r\nb\""),
            // A bare CR. First non-whitespace scalar is `a`, so no formula prefix.
            ("a\r=1+1", "\"a\r=1+1\""),
            // `"` + U+0301 is one Character; the `"` scalar is still doubled.
            ("a\"\u{301},=1+1\r\nb", "\"a\"\"\u{301},=1+1\r\nb\""),
        ]
        for (notes, cell) in cases {
            assertCSV([["id": "1", "notes": notes]], "id,notes\r\n1," + cell)
        }
    }

    // MARK: - JSON: unchanged

    func testJSONOutputIsNotNeutralised() throws {
        let event: [String: Any] = [
            "location": "\u{1B}[31m",
            "notes": "a\nb",
            "title": "=1+1",
        ]
        let output = events([event])
        let json = output.format(.json)
        XCTAssertEqual(json, output.toJSON())
        XCTAssertFalse(containsScalar(json, 0x1B), "JSON must escape ESC itself")

        let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let first = try XCTUnwrap((parsed?["events"] as? [[String: String]])?.first)
        XCTAssertEqual(first["title"], "=1+1")
        XCTAssertEqual(first["notes"], "a\nb")
        XCTAssertEqual(first["location"].map(scalars), scalars("\u{1B}[31m"))
    }
}
