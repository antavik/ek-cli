import XCTest

@testable import ekcliCore

/// The one confirmation rule of `event delete`, `reminder delete` and `calendar delete`: `--yes` deletes, `--dry-run`
/// previews, and without either a person at a terminal is asked and anyone else is refused.
final class DeleteGuardTests: XCTestCase {
    private let kinds: [DeleteGuard.Kind] = [.event, .reminder, .calendar]

    // MARK: - What the flags and the terminal decide

    private func mode(yes: Bool, dryRun: Bool, interactive: Bool) -> DeleteMode? {
        DeleteGuard.mode(yes: yes, dryRun: dryRun, interactive: interactive) { _ in
            XCTFail("choosing the mode must not ask anything yet: the item isn't looked up")
            return false
        }
    }

    func testDryRunOnlyPreviewsAlsoWithYes() {
        for yes in [false, true] {
            for interactive in [false, true] {
                let mode = mode(yes: yes, dryRun: true, interactive: interactive)
                guard case .preview = mode else {
                    XCTFail("yes: \(yes), interactive: \(interactive) gave \(String(describing: mode))")
                    continue
                }
            }
        }
    }

    func testYesDeletesWithoutAQuestion() {
        for interactive in [false, true] {
            let mode = mode(yes: true, dryRun: false, interactive: interactive)
            guard case .confirmed(shown: nil) = mode else {
                XCTFail("interactive: \(interactive) gave \(String(describing: mode))")
                continue
            }
        }
    }

    func testAsksAtATerminalAndTakesTheAnswer() {
        for answer in [false, true] {
            var asked: [String] = []
            let mode = DeleteGuard.mode(yes: false, dryRun: false, interactive: true) { prompt in
                asked.append(prompt)
                return answer
            }
            guard case .ask(let ask) = mode else {
                XCTFail("gave \(String(describing: mode))")
                continue
            }
            XCTAssertEqual(asked, [], "asked before there was a prompt")
            XCTAssertEqual(ask("the prompt"), answer)
            XCTAssertEqual(asked, ["the prompt"])
        }
    }

    func testRefusesWithoutATerminalOrAFlag() {
        XCTAssertNil(mode(yes: false, dryRun: false, interactive: false), "nobody could have agreed to this delete")
    }

    // MARK: - The refusal

    func testRefusalNamesBothWaysOn() {
        for kind in kinds {
            let message = DeleteGuard.refusal(kind)
            XCTAssertTrue(message.contains("pass --yes to delete"), "\(kind) doesn't say how to confirm: \(message)")
            XCTAssertTrue(message.contains("--dry-run"), "\(kind) doesn't offer a preview: \(message)")
        }
    }

    func testOnlyTheCalendarRefusalWarnsOfWhatIsInIt() {
        let calendar = DeleteGuard.refusal(.calendar)
        XCTAssertTrue(calendar.contains("every event or reminder in it"), calendar)
        XCTAssertTrue(calendar.contains("can't be undone"), calendar)
        for kind in [DeleteGuard.Kind.event, .reminder] {
            let message = DeleteGuard.refusal(kind)
            XCTAssertFalse(message.contains("every event or reminder"), "\(kind) has nothing in it: \(message)")
        }
    }

    // MARK: - The answer

    func testOnlyYAndYesMeanYes() {
        for answer in ["y", "Y", "yes", " YES ", "\tyes\r\n"] {
            XCTAssertTrue(DeleteGuard.isYes(answer), answer.debugDescription)
        }
        for answer in ["", " ", "n", "no", "yep", "yes please", "y y", "ye", "1", "true"] {
            XCTAssertFalse(DeleteGuard.isYes(answer), answer.debugDescription)
        }
        XCTAssertFalse(DeleteGuard.isYes(nil), "the end of the input is no answer")
    }

    // MARK: - The prompt

    /// What the prompt must end with, so that the answer is typed on the same line.
    private let question = "Delete? [y/N] "

    private func lines(_ prompt: String) -> [String] {
        prompt.components(separatedBy: "\n")
    }

    func testPromptNamesTheItemThenItsDetailsThenTheWarningThenAsks() throws {
        let prompt = DeleteGuard.prompt(
            .event, title: "Team sync", details: [("When", "first-value"), ("Calendar", "second-value")],
            warning: "And much more goes too.")

        XCTAssertEqual(lines(prompt).first, "Event \"Team sync\"")
        XCTAssertEqual(lines(prompt).last, question)
        let places = try ["Team sync", "first-value", "second-value", "And much more goes too.", question].map {
            try XCTUnwrap(prompt.range(of: $0), "no \($0) in \(prompt)").lowerBound
        }
        XCTAssertEqual(places, places.sorted(), prompt)
    }

    func testPromptSaysWhatKindOfItemGoes() {
        for (kind, word) in [(DeleteGuard.Kind.event, "Event"), (.reminder, "Reminder"), (.calendar, "Calendar")] {
            let prompt = DeleteGuard.prompt(kind, title: "Home", details: [])
            XCTAssertEqual(lines(prompt).first, "\(word) \"Home\"")
            XCTAssertTrue(prompt.hasSuffix(question), prompt)
        }
    }

    func testPromptRowsAreIndentedAndTheirValuesLineUp() throws {
        let prompt = DeleteGuard.prompt(
            .event, title: "t", details: [("When", "first-value"), ("Calendar", "second-value")])

        let rows = try [("When", "first-value"), ("Calendar", "second-value")].map { label, value in
            let row = try XCTUnwrap(lines(prompt).first { $0.contains(value) }, prompt)
            XCTAssertTrue(row.hasPrefix(" "), "not indented: \(row)")
            XCTAssertTrue(row.contains(label), "no label: \(row)")
            return row.distance(from: row.startIndex, to: try XCTUnwrap(row.range(of: value)).lowerBound)
        }
        XCTAssertEqual(rows[0], rows[1], "the values don't start in one column:\n\(prompt)")
    }

    /// A title comes from whoever sent the invitation. One with a line break could add rows or a question of its own,
    /// and one with an escape sequence could wipe the real ones off the screen.
    func testPromptKeepsATitleAndAValueFromForgingOrWipingIt() {
        let harmless = DeleteGuard.prompt(.event, title: "t", details: [("Calendar", "v")])
        let forged = "Lunch\nDelete? [y/N] \u{1B}[2J\r"
        for (title, value) in [(forged, "v"), ("t", forged)] {
            let prompt = DeleteGuard.prompt(.event, title: title, details: [("Calendar", value)])
            XCTAssertEqual(lines(prompt).count, lines(harmless).count, "a line was added:\n\(prompt)")
            XCTAssertFalse(prompt.unicodeScalars.contains("\u{1B}"), "an escape sequence reached the terminal")
            XCTAssertFalse(prompt.unicodeScalars.contains("\r"), "a carriage return reached the terminal")
            XCTAssertTrue(prompt.contains(#"Lunch\nDelete? [y/N] \u001B[2J\r"#), "not shown escaped:\n\(prompt)")
        }
    }

    func testPromptCutsALongTitleAndALongValue() {
        let (longest, tooLong) = (String(repeating: "a", count: 80), String(repeating: "a", count: 81))
        for make in [
            { DeleteGuard.prompt(.event, title: $0, details: []) },
            { DeleteGuard.prompt(.event, title: "t", details: [("Calendar", $0)]) },
        ] as [(String) -> String] {
            XCTAssertTrue(make(longest).contains(longest), "80 scalars fit")
            XCTAssertFalse(make(longest).contains("…"), "80 scalars fit")
            XCTAssertTrue(make(tooLong).contains(longest + "…"), make(tooLong))
            XCTAssertFalse(make(tooLong).contains(tooLong), make(tooLong))
        }
    }

    /// Neither may slip past the limit: marks stacked on one letter count as one `Character` however many there are,
    /// and a control character takes more room once it is escaped.
    func testPromptCountsScalarsOfTheEscapedText() {
        let stacked = DeleteGuard.prompt(.event, title: "e" + String(repeating: "\u{301}", count: 200), details: [])
        XCTAssertEqual(stacked.unicodeScalars.filter { $0 == "\u{301}" }.count, 79)

        let breaks = DeleteGuard.prompt(.event, title: String(repeating: "\n", count: 50), details: [])
        XCTAssertTrue(breaks.contains(String(repeating: #"\n"#, count: 40) + "…"), breaks)
        XCTAssertFalse(breaks.contains(String(repeating: #"\n"#, count: 41)), breaks)
    }

    // MARK: - The "When" row

    private let british = Locale(identifier: "en_GB")

    private func zone(_ identifier: String) throws -> TimeZone {
        try XCTUnwrap(TimeZone(identifier: identifier))
    }

    private func moment(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    private func assertNoTime(in text: String, line: UInt = #line) {
        XCTAssertNil(text.range(of: "[0-9]:[0-9]{2}", options: .regularExpression), "has a time: \(text)", line: line)
    }

    /// The days here are 23 to 25: in no year, month or time of these tests, so each can only be a day.
    func testWhenGivesDayStartAndEndInTheGivenZone() throws {
        let (start, end) = (try moment("2026-06-23T20:15:00Z"), try moment("2026-06-23T21:45:00Z"))

        let newYork = DeleteGuard.when(
            start: start, end: end, allDay: false, timeZone: try zone("America/New_York"), locale: british)
        for part in ["23", "16:15", "17:45"] { XCTAssertTrue(newYork.contains(part), "no \(part) in \(newYork)") }
        XCTAssertFalse(newYork.contains("24"), newYork)

        let tokyo = DeleteGuard.when(
            start: start, end: end, allDay: false, timeZone: try zone("Asia/Tokyo"), locale: british)
        for part in ["24", "5:15", "6:45"] { XCTAssertTrue(tokyo.contains(part), "no \(part) in \(tokyo)") }
        XCTAssertFalse(tokyo.contains("23"), tokyo)
    }

    func testWhenFollowsTheLocale() throws {
        let text = DeleteGuard.when(
            start: try moment("2026-06-23T20:15:00Z"), end: try moment("2026-06-23T21:45:00Z"), allDay: false,
            timeZone: try zone("America/New_York"), locale: Locale(identifier: "en_US"))
        for part in ["4:15", "5:45", "PM"] { XCTAssertTrue(text.contains(part), "no \(part) in \(text)") }
    }

    func testWhenNamesBothDaysOfAnEventThatSpansSeveral() throws {
        let text = DeleteGuard.when(
            start: try moment("2026-06-23T20:15:00Z"), end: try moment("2026-06-25T13:30:00Z"), allDay: false,
            timeZone: try zone("America/New_York"), locale: british)
        for part in ["23", "16:15", "25", "9:30"] { XCTAssertTrue(text.contains(part), "no \(part) in \(text)") }
    }

    /// EventKit ends an all-day event a second before midnight on its last day. It starts it at the day's midnight,
    /// either in local time or, for a floating slot, in UTC: still the 22nd in New York.
    func testWhenGivesAnAllDayEventItsDayAndNoTime() throws {
        let newYork = try zone("America/New_York")
        for start in ["2026-06-23T04:00:00Z", "2026-06-23T00:00:00Z"] {
            let text = DeleteGuard.when(
                start: try moment(start), end: try moment("2026-06-24T03:59:59Z"), allDay: true, timeZone: newYork,
                locale: british)
            XCTAssertTrue(text.contains("23"), "\(start) gave \(text)")
            XCTAssertFalse(text.contains("22") || text.contains("24"), "\(start) gave another day: \(text)")
            assertNoTime(in: text)
        }
    }

    func testWhenGivesAnAllDayEventOfSeveralDaysItsFirstAndLast() throws {
        let text = DeleteGuard.when(
            start: try moment("2026-06-23T04:00:00Z"), end: try moment("2026-06-26T03:59:59Z"), allDay: true,
            timeZone: try zone("America/New_York"), locale: british)
        XCTAssertTrue(text.contains("23") && text.contains("25"), text)
        assertNoTime(in: text)
    }
}
