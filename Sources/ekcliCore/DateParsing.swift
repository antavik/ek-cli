import Foundation

/// Parses the ISO 8601 strings accepted by every date-taking CLI flag (`--from`, `--to`, `--start`, `--end`, `--due`,
/// `--recurrence-end-date`).
///
/// Anything ek-cli emits is valid input, so its output (jq-massaged or not) can be fed back into `--from`/`--to` (ekctl
/// issue #3): {colon `+11:00`, compact `+1100`} offsets × {with, without} fractional seconds, plus `Z`.
///
/// A date-time with no offset (`2026-02-23T14:00`) is local wall-clock time; see `localDateTime`.
public enum DateParsing {
    /// For help and error text, so the flags all describe themselves identically.
    public static let acceptedFormats =
        "ISO 8601 with an offset (e.g., 2026-02-01T09:30:00Z, 2026-02-01T09:30:00+11:00, or 2026-02-01T09:30:00+1100) "
        + "or without one for local time (2026-02-01T09:30, 2026-02-01T09:30:00, or 2026-02-01 09:30:00), "
        + RelativeDates.acceptedFormats

    public static func parse(_ string: String) -> Date? {
        parse(string, now: Date(), calendar: .current)
    }

    /// Tries ISO 8601 with an offset, then without one, then the shorthand (see `RelativeDates`). `now` and `calendar`
    /// pin the shorthand to a fixed instant and zone for tests; offset-less ISO is read in `calendar`'s time zone.
    public static func parse(_ string: String, now: Date, calendar: Calendar = .current) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if let date = offsetDateTime(trimmed) {
            return date
        }
        if let date = localDateTime(trimmed, timeZone: calendar.timeZone) {
            return date
        }
        return RelativeDates.parse(trimmed, now: now, calendar: calendar)
    }

    public struct RangeEnd: Equatable {
        public let date: Date
        public let isWholeDay: Bool
    }

    /// The end of a range, as `--to` means it: `--from` is the first moment of the range and `--to` the last. A day
    /// without a time (`today`, `fri`, `2026-02-01`) belongs to the range as a whole, so the range ends where the
    /// next day starts and `--from today --to today` is today. Anything else ends it at the moment `parse` gives.
    public static func parseRangeEnd(
        _ string: String, now: Date = Date(), calendar: Calendar = .current
    ) -> RangeEnd? {
        // Trimmed as `parse` trims, or a blank only `parse` takes off would make a day a moment: the start of that day.
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard let day = RelativeDates.wholeDay(trimmed, now: now, calendar: calendar) else {
            return parse(string, now: now, calendar: calendar).map { RangeEnd(date: $0, isWholeDay: false) }
        }
        // Start of day once more: a day with no midnight starts at 01:00, and a day after it is an hour into the next.
        return calendar.date(byAdding: .day, value: 1, to: day).map {
            RangeEnd(date: calendar.startOfDay(for: $0), isWholeDay: true)
        }
    }

    /// `2026-02-23T14:00`, `2026-02-23T14:00:00`, or `2026-02-23T14:00:00.250`: ISO 8601 with no offset, which ISO
    /// defines as local time, read on `timeZone`'s wall clock (the caller's calendar's zone, so the Mac's by default).
    ///
    /// The `T` may be lower case or a single space, as RFC 3339 §5.6 allows, so `2026-02-23 14:00:00` (what
    /// `date '+%F %T'` and most databases print) works too. The space form without seconds would also parse through
    /// the shorthand, to the same instant.
    ///
    /// Strict: every field is a fixed number of ASCII digits and must be in range. Hour 24, minute 60, second 60 (leap
    /// seconds aren't representable on a Mac) and Feb 31 are rejected, not rolled into the next hour, day or month.
    /// `RelativeDates.isoDate` checks the date and resolves it in Gregorian, not the user's regional calendar.
    ///
    /// A time that the clocks skip or repeat at a DST change resolves as `WallClock` describes.
    static func localDateTime(_ string: String, timeZone: TimeZone) -> Date? {
        guard let reading = dateTime(string) else { return nil }
        return WallClock.instant(
            year: reading.year, month: reading.month, day: reading.day,
            hour: reading.hour, minute: reading.minute, second: reading.second,
            in: timeZone)?
            .addingTimeInterval(reading.fraction)
    }

    /// ISO 8601 with a UTC offset: the same date-time `localDateTime` reads, then `Z`, `±HH`, `±HHMM` or `±HH:MM`.
    ///
    /// Not left to `ISO8601DateFormatter`, which is more lenient than documented: it rolls `2026-02-30` into March,
    /// reads `+5:30` as `+05:00`, ignores trailing junk, and takes five-digit and two-digit years, each producing a
    /// different instant from the one written. Parsing the fields here, as strictly as offset-less input, accepts
    /// everything ek-cli emits (both `--time-format`s, with or without fractional seconds) and rejects the rest.
    static func offsetDateTime(_ string: String) -> Date? {
        let characters = Array(string)
        guard characters.count > 16 else { return nil }

        let body: String
        let offsetSeconds: Int
        if characters.last == "Z" || characters.last == "z" {
            body = String(characters.dropLast())
            offsetSeconds = 0
        } else {
            // The date's own hyphens sit before index 10; a sign after the time starts the offset.
            guard let signIndex = characters.lastIndex(where: { $0 == "+" || $0 == "-" }),
                signIndex > 10
            else { return nil }
            let text = String(characters[(signIndex + 1)...])
            let digits = text.replacingOccurrences(of: ":", with: "")
            let colonPlaced =
                text.count == 2 || text.count == 4
                || (text.count == 5 && text[text.index(text.startIndex, offsetBy: 2)] == ":")
            guard colonPlaced, digits.count == 2 || digits.count == 4,
                RelativeDates.isAllDigits(digits),
                let hours = Int(digits.prefix(2)),
                let minutes = Int(digits.dropFirst(2).isEmpty ? "0" : String(digits.dropFirst(2))),
                hours <= 18, minutes < 60
            else { return nil }
            let magnitude = hours * 3600 + minutes * 60
            offsetSeconds = characters[signIndex] == "-" ? -magnitude : magnitude
            body = String(characters[..<signIndex])
        }

        guard let reading = dateTime(body) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(
            year: reading.year, month: reading.month, day: reading.day,
            hour: reading.hour, minute: reading.minute, second: reading.second)
        return utc.date(from: components)?
            .addingTimeInterval(reading.fraction - TimeInterval(offsetSeconds))
    }

    /// The fields of `yyyy-MM-dd` + `T`/`t`/space + a time of day, all validated; see `localDateTime` for the rules.
    private static func dateTime(_ string: String)
        -> (year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, fraction: TimeInterval)?
    {
        let characters = Array(string)
        // "yyyy-MM-dd" + separator + at least "HH:mm".
        guard characters.count >= 16, ["T", "t", " "].contains(characters[10])
        else { return nil }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let day = RelativeDates.isoDate(String(characters[..<10]), calendar: gregorian)
        else { return nil }
        let date = gregorian.dateComponents([.year, .month, .day], from: day)
        guard let year = date.year, let month = date.month, let dayOfMonth = date.day,
            let time = timeOfDay(String(characters[11...]))
        else { return nil }
        return (year, month, dayOfMonth, time.hour, time.minute, time.second, time.fraction)
    }

    /// `HH:mm`, `HH:mm:ss`, or `HH:mm:ss.f…` with two-digit fields and at least one fractional digit after a `.`.
    private static func timeOfDay(_ text: String)
        -> (hour: Int, minute: Int, second: Int, fraction: TimeInterval)?
    {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count) else { return nil }

        var secondsField = fields.count == 3 ? fields[2] : "00"
        var fraction: TimeInterval = 0
        if let dot = secondsField.firstIndex(of: ".") {
            let digits = secondsField[secondsField.index(after: dot)...]
            guard RelativeDates.isAllDigits(digits), let value = Double("0." + digits)
            else { return nil }
            fraction = value
            secondsField = secondsField[..<dot]
        }

        let twoDigits = [fields[0], fields[1], secondsField]
        guard twoDigits.allSatisfy({ $0.count == 2 && RelativeDates.isAllDigits($0) }),
            let hour = Int(twoDigits[0]), let minute = Int(twoDigits[1]),
            let second = Int(twoDigits[2]),
            (0..<24).contains(hour), (0..<60).contains(minute), (0..<60).contains(second)
        else { return nil }
        return (hour, minute, second, fraction)
    }
}
