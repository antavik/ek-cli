import XCTest

@testable import ekcliCore

/// `--to` includes the day it names: `--from today --to today` is today.
final class RangeEndTests: XCTestCase {
    /// Wednesday 2026-03-11, 14:30 in New York.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }
    private var now: Date { DateParsing.parse("2026-03-11T14:30:00", now: Date(), calendar: calendar)! }

    private func end(_ text: String) -> DateParsing.RangeEnd? {
        DateParsing.parseRangeEnd(text, now: now, calendar: calendar)
    }

    private func stamp(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: date)
    }

    func testADayWithoutATimeEndsWhereTheNextDayStarts() {
        let days = [
            ("today", "2026-03-12"), ("Tomorrow", "2026-03-13"), ("yesterday", "2026-03-11"),
            ("fri", "2026-03-14"), ("next fri", "2026-03-14"), ("last fri", "2026-03-07"),
            ("next week", "2026-03-19"), ("2026-02-01", "2026-02-02"), ("2026-12-31", "2027-01-01"),
            (" today ", "2026-03-12"),
            // A no-break space, which `parse` trims as well: the two must agree on what a day is.
            ("today\u{A0}", "2026-03-12"), ("\u{A0}2026-02-01", "2026-02-02"),
        ]
        for (text, nextDay) in days {
            let end = end(text)
            XCTAssertEqual(stamp(end?.date), "\(nextDay) 00:00:00", text)
            XCTAssertEqual(end?.isWholeDay, true, text)
        }
    }

    /// A time, an offset and `now` name a moment, and the range ends at it.
    func testAMomentEndsTheRangeThere() {
        let moments = [
            "today 3pm", "tomorrow at 09:00", "15:00", "midnight", "now", "+2h", "+3d", "-1w",
            "2026-02-01T09:30", "2026-02-01 00:00:00", "2026-02-01T00:00:00Z", "2026-02-01T09:30:00+11:00",
        ]
        for text in moments {
            let end = end(text)
            XCTAssertNotNil(end, text)
            XCTAssertEqual(end?.date, DateParsing.parse(text, now: now, calendar: calendar), text)
            XCTAssertEqual(end?.isWholeDay, false, text)
        }
    }

    func testWhatIsNoDateIsNoRangeEnd() {
        for text in ["", "   ", "garbage", "9", "2026-02-31", "today tomorrow"] {
            XCTAssertNil(end(text), text)
        }
    }

    /// The case a model asks for: from today to today is the range of `--days 1`, also on both sides of a clock change
    /// and where a day has no midnight (Santiago, 2026-09-06).
    func testFromADayToTheSameDayIsThatDay() throws {
        let moments: [(zone: String, time: String)] = [
            ("America/New_York", "2026-02-10T00:00:00"), ("America/New_York", "2026-02-10T23:59:59"),
            ("America/New_York", "2026-03-08T01:30:00"), ("America/New_York", "2026-11-01T12:00:00"),
            ("Europe/Berlin", "2026-03-28T23:30:00"), ("Europe/Berlin", "2026-03-29T04:00:00"),
            ("Asia/Kolkata", "2026-12-31T18:00:00"), ("Pacific/Auckland", "2026-04-04T12:00:00"),
            ("America/Santiago", "2026-09-05T12:00:00"), ("America/Santiago", "2026-09-06T12:00:00"),
        ]
        for (zone, time) in moments {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let now = try XCTUnwrap(DateParsing.parse(time, now: Date(), calendar: calendar))
            let today = DateRanges.today(now: now, calendar: calendar)

            let start = DateParsing.parse("today", now: now, calendar: calendar)
            let end = DateParsing.parseRangeEnd("today", now: now, calendar: calendar)
            XCTAssertEqual(start, today.start, "start, \(zone) \(time)")
            XCTAssertEqual(end?.date, today.end, "end, \(zone) \(time)")

            // The same day written as a date.
            let written = String(time.prefix(10))
            XCTAssertEqual(
                DateParsing.parseRangeEnd(written, now: now, calendar: calendar)?.date, today.end,
                "date, \(zone) \(time)")
        }
    }
}
