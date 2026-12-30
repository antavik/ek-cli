import Foundation

/// Pure date arithmetic for the `today` / `tomorrow` / `next` subcommands, parameterised on `now` and `calendar` so
/// unit tests can pin them to specific instants and zones.
///
/// The `today` and `tomorrow` ranges are half-open, `[start, end)`: `end` is the start of the following day, so
/// EventKit's `predicateForEvents(withStart:end:)`, inclusive on both ends, won't double-count midnight events.
public enum DateRanges {

    /// The longest span, in days, a command may ask for (`--from`/`--to`, `--days`) or move a series by. A century is
    /// far beyond any useful listing, and the cap keeps the chunked event fetch and its date arithmetic from running
    /// for ages or overflowing. A series edit's snapshot window is not capped: it also grows with the series' age.
    public static let maximumDays = 36_500

    /// True when `to - from` is longer than `maximumDays`, with a day of slack for DST and end-of-day rounding.
    /// Reversed and empty ranges are not too long. Double arithmetic, so even `distantPast...distantFuture` can't trap.
    public static func exceedsMaximumSpan(from: Date, to: Date) -> Bool {
        to.timeIntervalSince(from) > TimeInterval(maximumDays + 1) * 86_400
    }

    public static func today(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: now)
        // Not `start` and a day: where the clocks go forward at midnight a day starts at 01:00, and counted on from
        // there it would end an hour into the next one.
        return (start, calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: start)!))
    }

    public static func tomorrow(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        today(now: today(now: now, calendar: calendar).end, calendar: calendar)
    }

    /// Range from `now` to `now + days`, the lookahead window of `ek-cli next`. Calendar arithmetic handles DST
    /// transitions: `TimeInterval(days * 86400)` would be off by an hour twice a year.
    public static func nextWindow(
        now: Date = Date(),
        days: Int,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let end = calendar.date(byAdding: .day, value: days, to: now)!
        // Whole days when counted from the start of one; see `today`.
        return (now, now == calendar.startOfDay(for: now) ? calendar.startOfDay(for: end) : end)
    }
}
