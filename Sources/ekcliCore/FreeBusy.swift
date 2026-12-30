import Foundation

/// Pure free/busy arithmetic backing `ek-cli free`, parameterised on `calendar` so it can be tested against pinned
/// instants and time zones without an `EKEventStore`. `EventKitManager` supplies the busy intervals, one for every
/// event that isn't marked "free"; `FreeBusy.slots` runs the whole pipeline.
///
/// Day arithmetic goes through `Calendar`, not 86 400-second jumps, so DST doesn't shift the working hours by an hour.

// MARK: - TimeSlot

/// A half-open `[start, end)` interval: a busy interval or a free slot.
public struct TimeSlot: Equatable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    /// Whole minutes, rounded down: a 29-minute-59-second gap is not a 30-minute meeting.
    public var durationMinutes: Int {
        Int((end.timeIntervalSince(start) / 60).rounded(.down))
    }

    public var isEmpty: Bool { end <= start }
}

// MARK: - WorkingHours

/// The daily window `ek-cli free` searches, in minutes past local midnight. `endMinutes <= startMinutes` is an
/// overnight window (`22:00-02:00`) that closes on the following day.
public struct WorkingHours: Equatable {
    public let startMinutes: Int
    public let endMinutes: Int

    public init(startMinutes: Int, endMinutes: Int) {
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
    }

    /// The default for `--working-hours`.
    public static let standard = WorkingHours(startMinutes: 9 * 60, endMinutes: 17 * 60)

    public static let allDay = WorkingHours(startMinutes: 0, endMinutes: 24 * 60)

    public var isFullDay: Bool { startMinutes == 0 && endMinutes >= 24 * 60 }

    public var spansMidnight: Bool { !isFullDay && endMinutes <= startMinutes }

    /// `HH:MM-HH:MM`, echoed in `ek-cli free` output so a caller can see which window was searched.
    public var formatted: String {
        func render(_ minutes: Int) -> String {
            String(format: "%02d:%02d", minutes / 60, minutes % 60)
        }
        return "\(render(startMinutes))-\(render(endMinutes))"
    }

    /// Shared by the flag help and the error message so the two can't drift.
    public static let acceptedFormats = "HH:MM-HH:MM (e.g., 09:00-17:00), or 'all' for the whole day"

    /// Parses `"09:00-17:00"`, `"9-17"`, `"22:00-02:00"` (overnight), or a whole-day keyword such as `all`.
    public static func parse(_ string: String) -> WorkingHours? {
        let trimmed = string.trimmingCharacters(in: .whitespaces).lowercased()
        if ["all", "any", "24h", "24", "always"].contains(trimmed) { return .allDay }

        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
            let start = parseTimeOfDay(String(parts[0])),
            let end = parseTimeOfDay(String(parts[1])),
            start != end
        else { return nil }
        return WorkingHours(startMinutes: start, endMinutes: end)
    }

    /// `"9"`, `"09:00"`, `"17:30"`, `"24:00"` → minutes past midnight.
    static func parseTimeOfDay(_ string: String) -> Int? {
        let components =
            string
            .trimmingCharacters(in: .whitespaces)
            .split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...2).contains(components.count) else { return nil }
        guard let hour = Int(components[0]), (0...24).contains(hour) else { return nil }

        var minute = 0
        if components.count == 2 {
            guard let parsed = Int(components[1]), (0..<60).contains(parsed) else { return nil }
            minute = parsed
        }
        let total = hour * 60 + minute
        guard total <= 24 * 60 else { return nil }
        return total
    }
}

// MARK: - Weekdays

/// Parses the `--weekdays` flag into `Calendar` weekday numbers (1 = Sunday … 7 = Saturday).
public enum Weekdays {
    static let names: [String: Int] = [
        "sun": 1, "sunday": 1,
        "mon": 2, "monday": 2,
        "tue": 3, "tues": 3, "tuesday": 3,
        "wed": 4, "weds": 4, "wednesday": 4,
        "thu": 5, "thur": 5, "thurs": 5, "thursday": 5,
        "fri": 6, "friday": 6,
        "sat": 7, "saturday": 7,
    ]

    public static let monToFri: Set<Int> = [2, 3, 4, 5, 6]
    public static let weekend: Set<Int> = [1, 7]
    public static let all: Set<Int> = [1, 2, 3, 4, 5, 6, 7]

    /// The inverse of `parse`, echoed in `ek-cli free` output.
    public static func formatted(_ weekdays: Set<Int>) -> String {
        weekdays.sorted().map { name(for: $0) }.joined(separator: ",")
    }

    public static func name(of date: Date, calendar: Calendar = .current) -> String {
        name(for: calendar.component(.weekday, from: date))
    }

    public static func name(for weekday: Int) -> String {
        let names = [
            1: "sunday", 2: "monday", 3: "tuesday", 4: "wednesday",
            5: "thursday", 6: "friday", 7: "saturday",
        ]
        return names[weekday] ?? "unknown"
    }

    public static let acceptedFormats =
        "comma-separated day names, ranges, or the keywords weekdays/weekends/all (e.g., mon,wed,fri or mon-fri)"

    /// Parses `"mon,wed,fri"`, `"mon-fri"`, `"fri-mon"` (wraps through the weekend), or a keyword such as `weekdays`.
    /// `nil` if any component is unrecognised: a typo'd day silently widening the search would be worse than an error.
    public static func parse(_ string: String) -> Set<Int>? {
        var result: Set<Int> = []
        let tokens = string.lowercased().split(separator: ",")
        guard !tokens.isEmpty else { return nil }

        for token in tokens {
            let value = token.trimmingCharacters(in: .whitespaces)
            switch value {
            case "weekday", "weekdays": result.formUnion(monToFri)
            case "weekend", "weekends": result.formUnion(weekend)
            case "all", "any", "daily": result.formUnion(all)
            default:
                guard let days = parseDayOrRange(value) else { return nil }
                result.formUnion(days)
            }
        }
        return result.isEmpty ? nil : result
    }

    /// A day name, or an inclusive `from-to` range that wraps around the week's end (`fri-mon` → Fri, Sat, Sun, Mon).
    private static func parseDayOrRange(_ value: String) -> Set<Int>? {
        guard value.contains("-") else {
            return names[value].map { [$0] }
        }
        let ends = value.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2, let from = names[ends[0]], let to = names[ends[1]] else { return nil }

        var days: Set<Int> = [from]
        var day = from
        while day != to {
            day = day % 7 + 1
            days.insert(day)
        }
        return days
    }
}

// MARK: - FreeBusy

public enum FreeBusy {

    /// Pads every interval by `minutes` on both sides (`--buffer`), so back-to-back meetings aren't proposed.
    public static func expand(_ intervals: [TimeSlot], byMinutes minutes: Int) -> [TimeSlot] {
        guard minutes > 0 else { return intervals }
        let seconds = Double(minutes) * 60
        return intervals.map {
            TimeSlot(
                start: $0.start.addingTimeInterval(-seconds),
                end: $0.end.addingTimeInterval(seconds))
        }
    }

    /// Sorts and merges overlapping or touching intervals: events from several calendars overlap, and subtracting them
    /// one by one would carve phantom gaps out of a double-booked hour. Empty intervals block nothing and are dropped.
    public static func merge(_ intervals: [TimeSlot]) -> [TimeSlot] {
        let sorted = intervals.filter { !$0.isEmpty }.sorted { $0.start < $1.start }
        var merged: [TimeSlot] = []
        for slot in sorted {
            guard let last = merged.last, slot.start <= last.end else {
                merged.append(slot)
                continue
            }
            if slot.end > last.end {
                merged[merged.count - 1] = TimeSlot(start: last.start, end: slot.end)
            }
        }
        return merged
    }

    /// Cuts `[from, to)` into one window per local day in `weekdays`, clipped to `workingHours` and the search range.
    public static func windows(
        from: Date,
        to: Date,
        workingHours: WorkingHours = .standard,
        weekdays: Set<Int> = Weekdays.monToFri,
        calendar: Calendar = .current
    ) -> [TimeSlot] {
        guard from < to, !weekdays.isEmpty else { return [] }

        var result: [TimeSlot] = []
        // Start a day early: an overnight window that opened yesterday can still overlap `from`.
        var day =
            calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: from))
            ?? calendar.startOfDay(for: from)

        while day < to {
            // Re-anchor to local midnight every step. Where the DST transition lands on midnight (America/Santiago,
            // America/Havana) that midnight doesn't exist, so plain day-addition parks the cursor an hour late for
            // good: every later full-day window would run 25 hours and overlap its neighbour.
            guard let advanced = calendar.date(byAdding: .day, value: 1, to: day)
            else { break }
            let nextDay = calendar.startOfDay(for: advanced)
            guard nextDay > day else { break }

            if weekdays.contains(calendar.component(.weekday, from: day)),
                let window = dayWindow(on: day, nextDay: nextDay, hours: workingHours, calendar: calendar)
            {
                let clipped = TimeSlot(start: max(window.start, from), end: min(window.end, to))
                if !clipped.isEmpty { result.append(clipped) }
            }
            day = nextDay
        }
        return result
    }

    /// `nextDay` is passed in, not recomputed, so the caller's DST-safe day stepping is reused.
    private static func dayWindow(
        on day: Date,
        nextDay: Date,
        hours: WorkingHours,
        calendar: Calendar
    ) -> TimeSlot? {
        guard let start = wallClock(minutes: hours.startMinutes, on: day, calendar: calendar)
        else { return nil }

        let end: Date?
        if hours.isFullDay {
            end = nextDay
        } else if hours.spansMidnight {
            end = wallClock(minutes: hours.endMinutes, on: nextDay, calendar: calendar)
        } else {
            end = wallClock(minutes: hours.endMinutes, on: day, calendar: calendar)
        }

        guard let end = end else { return nil }
        let window = TimeSlot(start: start, end: end)
        return window.isEmpty ? nil : window
    }

    /// The instant `minutes` past midnight by the wall clock on `day`'s local date. Resolved through date components,
    /// not by adding seconds to midnight, so "09:00" means 09:00 on a DST-transition day too.
    private static func wallClock(minutes: Int, on day: Date, calendar: Calendar) -> Date? {
        guard minutes < 24 * 60 else {
            return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))
                .map { calendar.startOfDay(for: $0) }
        }
        var components = calendar.dateComponents([.year, .month, .day], from: day)
        components.hour = minutes / 60
        components.minute = minutes % 60
        components.second = 0
        return calendar.date(from: components)
    }

    /// The gaps `busy` leaves in `window`. `busy` must be sorted and merged (see `merge`).
    public static func subtract<S: Sequence>(_ busy: S, from window: TimeSlot) -> [TimeSlot]
    where S.Element == TimeSlot {
        guard !window.isEmpty else { return [] }

        var free: [TimeSlot] = []
        var cursor = window.start
        for interval in busy {
            if interval.end <= cursor { continue }
            if interval.start >= window.end { break }
            if interval.start > cursor {
                free.append(TimeSlot(start: cursor, end: min(interval.start, window.end)))
            }
            cursor = max(cursor, interval.end)
            if cursor >= window.end { return free }
        }
        if cursor < window.end {
            free.append(TimeSlot(start: cursor, end: window.end))
        }
        return free
    }

    /// Moves a slot's start forward to the next multiple of `minutes` past local midnight (`--round`), so proposed
    /// times land on :00 / :15 / :30. Returns `nil` if rounding consumes the slot.
    ///
    /// Rounding uses the wall clock, not elapsed seconds since midnight: on a DST-transition day the two differ by
    /// the shift, and a half-hour shift (Australia/Lord_Howe) would land slots on :20 and :50.
    public static func roundStartUp(
        _ slot: TimeSlot,
        toMultipleOfMinutes minutes: Int,
        calendar: Calendar = .current
    ) -> TimeSlot? {
        guard minutes > 0 else { return slot }

        let components = calendar.dateComponents([.hour, .minute, .second], from: slot.start)
        let minuteOfDay = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let onTheGrid = minuteOfDay % minutes == 0 && (components.second ?? 0) == 0
        guard !onTheGrid else { return slot }

        let rounded = (minuteOfDay / minutes + 1) * minutes
        // A repeated hour (fall-back) can resolve the rounded wall time to an instant at or before the slot's own
        // start. Leaving the slot as it stands beats dropping a free stretch of the day.
        guard let start = wallClock(minutes: rounded, on: slot.start, calendar: calendar),
            start > slot.start
        else { return slot }

        guard start < slot.end else { return nil }
        return TimeSlot(start: start, end: slot.end)
    }

    /// How many of the searched days busy all-day events take whole, for the count `ek-cli free` reports with its
    /// slots. `allDayBusy` holds those events' intervals; the other arguments are the search's.
    ///
    /// A day counts when those events alone leave it without a slot the search would offer, and it would have one
    /// with nothing booked. So the count agrees with `slots`: a day whose remaining window is too short for any slot
    /// isn't blamed on the event, and one that a buffer or a longer `--duration` closes is. The last second of an
    /// all-day event's day is outside its interval and needs no care here: no slot fits in it.
    ///
    /// The tail of a night that opened the day before the search has its own window, so days are counted, not windows.
    public static func daysBlocked(
        byAllDay allDayBusy: [TimeSlot],
        from: Date,
        to: Date,
        workingHours: WorkingHours,
        weekdays: Set<Int>,
        minimumDurationMinutes: Int,
        bufferMinutes: Int = 0,
        roundToMinutes: Int = 0,
        calendar: Calendar = .current
    ) -> Int {
        guard !allDayBusy.isEmpty else { return 0 }
        let blocked = merge(expand(allDayBusy, byMinutes: bufferMinutes))
        var firstRelevant = blocked.startIndex
        var days = Set<Date>()

        for window in windows(
            from: from, to: to, workingHours: workingHours,
            weekdays: weekdays, calendar: calendar)
        {
            while firstRelevant < blocked.endIndex, blocked[firstRelevant].end <= window.start {
                firstRelevant += 1
            }
            func offersASlot(around busy: ArraySlice<TimeSlot>) -> Bool {
                !usableGaps(
                    in: window, around: busy, minimumDurationMinutes: minimumDurationMinutes,
                    roundToMinutes: roundToMinutes, calendar: calendar
                ).isEmpty
            }
            if !offersASlot(around: blocked[firstRelevant...]), offersASlot(around: []) {
                days.insert(calendar.startOfDay(for: window.start))
            }
        }
        return days.count
    }

    /// The gaps the search offers: rounded, at least `minimumDurationMinutes` long. `busy` must be sorted and merged.
    private static func usableGaps(
        in window: TimeSlot,
        around busy: ArraySlice<TimeSlot>,
        minimumDurationMinutes: Int,
        roundToMinutes: Int,
        calendar: Calendar
    ) -> [TimeSlot] {
        subtract(busy, from: window).compactMap { gap in
            guard let slot = roundStartUp(gap, toMultipleOfMinutes: roundToMinutes, calendar: calendar),
                slot.durationMinutes >= minimumDurationMinutes
            else { return nil }
            return slot
        }
    }

    /// The whole pipeline: pad and merge the busy intervals, cut the range into per-day windows, subtract, round, and
    /// keep gaps of at least `minimumDurationMinutes`. Slots come back in chronological order.
    public static func slots(
        busy: [TimeSlot],
        from: Date,
        to: Date,
        workingHours: WorkingHours = .standard,
        weekdays: Set<Int> = Weekdays.monToFri,
        minimumDurationMinutes: Int = 30,
        bufferMinutes: Int = 0,
        roundToMinutes: Int = 0,
        limit: Int? = nil,
        calendar: Calendar = .current
    ) -> [TimeSlot] {
        let blocked = merge(expand(busy, byMinutes: bufferMinutes))
        var free: [TimeSlot] = []
        // Windows come in chronological order, so busy time that ended before one can't reach a later one: skip it
        // for good instead of rescanning the list for every day of a long range.
        var firstRelevant = blocked.startIndex

        for window in windows(
            from: from, to: to, workingHours: workingHours,
            weekdays: weekdays, calendar: calendar)
        {
            while firstRelevant < blocked.endIndex, blocked[firstRelevant].end <= window.start {
                firstRelevant += 1
            }
            for slot in usableGaps(
                in: window, around: blocked[firstRelevant...], minimumDurationMinutes: minimumDurationMinutes,
                roundToMinutes: roundToMinutes, calendar: calendar)
            {
                free.append(slot)
                if let limit = limit, free.count >= limit { return free }
            }
        }
        return free
    }
}
