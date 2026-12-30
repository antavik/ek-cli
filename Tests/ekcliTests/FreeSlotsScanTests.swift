import XCTest

@testable import ekcliCore

/// Characterisation tests for `FreeBusy.slots` over long ranges.
///
/// Every test compares `slots` with a reference built from the public pieces as `slots` documents its pipeline, giving
/// `subtract` the full merged busy list for every window: an optimisation that skips busy intervals behind the current
/// window must change nothing. Hand-written expectations keep the tests from only comparing the code with itself.
final class FreeSlotsScanTests: XCTestCase {

    // MARK: - Helpers

    /// Everything `FreeBusy.slots` takes, so the call under test and the reference can't drift apart.
    private struct Query {
        var busy: [TimeSlot]
        var from: Date
        var to: Date
        var workingHours: WorkingHours = .standard
        var weekdays: Set<Int> = Weekdays.monToFri
        var minimumDurationMinutes = 30
        var bufferMinutes = 0
        var roundToMinutes = 0
        var limit: Int?
        var calendar: Calendar

        func slots() -> [TimeSlot] {
            FreeBusy.slots(
                busy: busy, from: from, to: to,
                workingHours: workingHours, weekdays: weekdays,
                minimumDurationMinutes: minimumDurationMinutes,
                bufferMinutes: bufferMinutes, roundToMinutes: roundToMinutes,
                limit: limit, calendar: calendar)
        }
    }

    /// The documented pipeline, rescanning the whole busy list for every window.
    private func referenceSlots(_ query: Query) -> [TimeSlot] {
        let blocked = FreeBusy.merge(FreeBusy.expand(query.busy, byMinutes: query.bufferMinutes))
        var result: [TimeSlot] = []
        for window in FreeBusy.windows(
            from: query.from, to: query.to,
            workingHours: query.workingHours,
            weekdays: query.weekdays,
            calendar: query.calendar)
        {
            for gap in FreeBusy.subtract(blocked, from: window) {
                guard
                    let slot = FreeBusy.roundStartUp(
                        gap, toMultipleOfMinutes: query.roundToMinutes,
                        calendar: query.calendar),
                    slot.durationMinutes >= query.minimumDurationMinutes
                else { continue }
                result.append(slot)
                if let limit = query.limit, result.count >= limit { return result }
            }
        }
        return result
    }

    /// Returns the slots as well, for hand-written assertions.
    @discardableResult
    private func assertMatchesReference(
        _ query: Query,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> [TimeSlot] {
        let actual = query.slots()
        let expected = referenceSlots(query)
        XCTAssertEqual(
            actual.map { render($0, in: query.calendar) },
            expected.map { render($0, in: query.calendar) },
            file: file, line: line)
        // Instants too: the rendering hides seconds and repeated hours.
        XCTAssertEqual(actual, expected, file: file, line: line)
        return actual
    }

    private func calendar(_ tzID: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tzID)!
        return cal
    }

    private func date(
        _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0,
        in cal: Calendar
    ) -> Date {
        var components = DateComponents()
        components.year = y
        components.month = m
        components.day = d
        components.hour = h
        components.minute = min
        return cal.date(from: components)!
    }

    private func slot(_ start: Date, _ end: Date) -> TimeSlot {
        TimeSlot(start: start, end: end)
    }

    private func render(_ slot: TimeSlot, in cal: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.timeZone = cal.timeZone
        return "\(formatter.string(from: slot.start))–\(formatter.string(from: slot.end))"
    }

    private let minute: TimeInterval = 60

    // MARK: - 1. No busy time

    func testNoBusyTimeReturnsEveryWorkingWindowWhole() {
        let cal = calendar("America/New_York")
        // Mon 2026-03-02 .. Mon 2026-03-16: two working weeks, with the spring-forward Sunday (03-08) in between.
        let query = Query(
            busy: [], from: date(2026, 3, 2, in: cal), to: date(2026, 3, 16, in: cal),
            calendar: cal)
        let result = assertMatchesReference(query)

        let workingDays = [2, 3, 4, 5, 6, 9, 10, 11, 12, 13]
        XCTAssertEqual(
            result,
            workingDays.map {
                slot(date(2026, 3, $0, 9, 0, in: cal), date(2026, 3, $0, 17, 0, in: cal))
            })
    }

    // MARK: - 2. Busy only on the first day

    func testBusyOnlyOnFirstDayLeavesLaterWindowsWhole() {
        let cal = calendar("America/New_York")
        let busy = [
            slot(date(2026, 3, 2, 10, 0, in: cal), date(2026, 3, 2, 11, 0, in: cal)),
            slot(date(2026, 3, 2, 13, 0, in: cal), date(2026, 3, 2, 14, 30, in: cal)),
        ]
        // Three weeks: 15 working days.
        let query = Query(
            busy: busy, from: date(2026, 3, 2, in: cal), to: date(2026, 3, 23, in: cal),
            calendar: cal)
        let result = assertMatchesReference(query)

        XCTAssertEqual(result.count, 3 + 14)
        XCTAssertEqual(
            Array(result.prefix(4)),
            [
                slot(date(2026, 3, 2, 9, 0, in: cal), date(2026, 3, 2, 10, 0, in: cal)),
                slot(date(2026, 3, 2, 11, 0, in: cal), date(2026, 3, 2, 13, 0, in: cal)),
                slot(date(2026, 3, 2, 14, 30, in: cal), date(2026, 3, 2, 17, 0, in: cal)),
                slot(date(2026, 3, 3, 9, 0, in: cal), date(2026, 3, 3, 17, 0, in: cal)),
            ])
        XCTAssertEqual(
            result.last,
            slot(date(2026, 3, 20, 9, 0, in: cal), date(2026, 3, 20, 17, 0, in: cal)))
    }

    // MARK: - 3. One interval spanning several windows

    func testMultiDayIntervalBlocksEveryWindowItOverlaps() {
        let cal = calendar("America/New_York")
        let busy = [
            // Starts in Monday's window, swallows Tuesday and Wednesday whole, ends inside Thursday's.
            slot(date(2026, 3, 2, 15, 0, in: cal), date(2026, 3, 5, 11, 0, in: cal)),
            slot(date(2026, 3, 5, 14, 0, in: cal), date(2026, 3, 5, 15, 0, in: cal)),
            slot(date(2026, 3, 6, 10, 0, in: cal), date(2026, 3, 6, 10, 30, in: cal)),
        ]
        let query = Query(
            busy: busy, from: date(2026, 3, 2, in: cal), to: date(2026, 3, 9, in: cal),
            calendar: cal)
        let result = assertMatchesReference(query)

        XCTAssertEqual(
            result,
            [
                slot(date(2026, 3, 2, 9, 0, in: cal), date(2026, 3, 2, 15, 0, in: cal)),
                // Tuesday 03-03 and Wednesday 03-04: nothing.
                slot(date(2026, 3, 5, 11, 0, in: cal), date(2026, 3, 5, 14, 0, in: cal)),
                slot(date(2026, 3, 5, 15, 0, in: cal), date(2026, 3, 5, 17, 0, in: cal)),
                slot(date(2026, 3, 6, 9, 0, in: cal), date(2026, 3, 6, 10, 0, in: cal)),
                slot(date(2026, 3, 6, 10, 30, in: cal), date(2026, 3, 6, 17, 0, in: cal)),
            ])
    }

    // MARK: - 4. Many short intervals, buffer and rounding

    /// Several meetings a day for 30 days from Mon 2026-03-02, at offsets that drift from day to day, plus an early
    /// block every third day that runs into 09:00 and a late one every fifth day that runs past 17:00.
    private func busyMonth(in cal: Calendar) -> [TimeSlot] {
        let base = date(2026, 3, 2, in: cal)
        var busy: [TimeSlot] = []
        for day in 0..<30 {
            let dayStart = cal.date(byAdding: .day, value: day, to: base)!
            func at(_ minutes: Int, for length: Int) -> TimeSlot {
                let start = cal.date(byAdding: .minute, value: minutes, to: dayStart)!
                return slot(start, start.addingTimeInterval(Double(length) * minute))
            }
            busy.append(at(9 * 60 + (day * 13) % 50, for: 20 + (day % 3) * 10))
            busy.append(at(11 * 60 + (day * 7) % 45, for: 45))
            busy.append(at(13 * 60 + 30 + (day * 11) % 30, for: 15))
            busy.append(at(15 * 60 + (day * 17) % 60, for: 30 + (day % 4) * 5))
            if day % 3 == 0 { busy.append(at(7 * 60, for: 130)) }
            if day % 5 == 0 { busy.append(at(16 * 60 + 50, for: 70)) }
        }
        return busy
    }

    func testManyShortIntervalsWithBufferAndRoundingFromInsideAWindow() {
        let cal = calendar("America/New_York")
        let busy = busyMonth(in: cal)
        // Tue 03-03 10:07 — inside the working window, not at midnight.
        let from = date(2026, 3, 3, 10, 7, in: cal)
        let to = date(2026, 3, 31, in: cal)
        let query = Query(
            busy: busy, from: from, to: to,
            bufferMinutes: 10, roundToMinutes: 15, calendar: cal)
        let result = assertMatchesReference(query)

        // Tuesday (day 1), busy padded by 10 minutes: 09:03-09:53, 10:57-12:02, 13:31-14:06, 15:07-16:02.
        XCTAssertEqual(
            Array(result.prefix(4)),
            [
                slot(date(2026, 3, 3, 10, 15, in: cal), date(2026, 3, 3, 10, 57, in: cal)),
                slot(date(2026, 3, 3, 12, 15, in: cal), date(2026, 3, 3, 13, 31, in: cal)),
                slot(date(2026, 3, 3, 14, 15, in: cal), date(2026, 3, 3, 15, 7, in: cal)),
                slot(date(2026, 3, 3, 16, 15, in: cal), date(2026, 3, 3, 17, 0, in: cal)),
            ])
    }

    // MARK: - 5. Overnight working hours

    func testOvernightWindowsWithBusyTimeStraddlingMidnight() {
        let cal = calendar("America/New_York")
        let busy = [
            // Inside the window that opened 06-10 22:00, partly before `from`.
            slot(date(2026, 6, 10, 23, 0, in: cal), date(2026, 6, 11, 0, 40, in: cal)),
            slot(date(2026, 6, 11, 1, 0, in: cal), date(2026, 6, 11, 1, 15, in: cal)),
            slot(date(2026, 6, 11, 23, 30, in: cal), date(2026, 6, 12, 0, 45, in: cal)),
            // Ends at midnight, covering the first half of a window.
            slot(date(2026, 6, 12, 21, 0, in: cal), date(2026, 6, 13, 0, 0, in: cal)),
            // Runs past the window's 02:00 close.
            slot(date(2026, 6, 13, 23, 50, in: cal), date(2026, 6, 14, 3, 0, in: cal)),
        ]
        let query = Query(
            busy: busy,
            from: date(2026, 6, 11, 0, 30, in: cal),
            to: date(2026, 6, 15, in: cal),
            workingHours: WorkingHours(startMinutes: 22 * 60, endMinutes: 2 * 60),
            weekdays: Weekdays.all,
            minimumDurationMinutes: 15,
            calendar: cal)
        let result = assertMatchesReference(query)

        XCTAssertEqual(
            result,
            [
                slot(date(2026, 6, 11, 0, 40, in: cal), date(2026, 6, 11, 1, 0, in: cal)),
                slot(date(2026, 6, 11, 1, 15, in: cal), date(2026, 6, 11, 2, 0, in: cal)),
                slot(date(2026, 6, 11, 22, 0, in: cal), date(2026, 6, 11, 23, 30, in: cal)),
                slot(date(2026, 6, 12, 0, 45, in: cal), date(2026, 6, 12, 2, 0, in: cal)),
                slot(date(2026, 6, 13, 0, 0, in: cal), date(2026, 6, 13, 2, 0, in: cal)),
                slot(date(2026, 6, 13, 22, 0, in: cal), date(2026, 6, 13, 23, 50, in: cal)),
                // Last window clipped to `to`.
                slot(date(2026, 6, 14, 22, 0, in: cal), date(2026, 6, 15, 0, 0, in: cal)),
            ])
    }

    // MARK: - 6. Full days across a DST change

    func testAllDayAcrossMidnightSpringForwardInSantiago() {
        let cal = calendar("America/Santiago")
        // Chile springs forward at midnight into Sunday 2026-09-06: with no 00:00-00:59, the day starts at 01:00.
        let sep6Start = cal.startOfDay(for: date(2026, 9, 6, 12, 0, in: cal))
        XCTAssertEqual(cal.component(.hour, from: sep6Start), 1, "tzdata assumption")

        let busy = [
            slot(date(2026, 9, 5, 10, 0, in: cal), date(2026, 9, 5, 11, 0, in: cal)),
            slot(date(2026, 9, 5, 22, 0, in: cal), date(2026, 9, 5, 23, 30, in: cal)),
            slot(date(2026, 9, 6, 1, 30, in: cal), date(2026, 9, 6, 2, 0, in: cal)),
            slot(date(2026, 9, 7, 12, 0, in: cal), date(2026, 9, 7, 13, 0, in: cal)),
        ]
        let query = Query(
            busy: busy, from: date(2026, 9, 4, in: cal), to: date(2026, 9, 9, in: cal),
            workingHours: .allDay, weekdays: Weekdays.all, calendar: cal)
        let result = assertMatchesReference(query)

        let sep7 = date(2026, 9, 7, in: cal)
        XCTAssertEqual(
            result,
            [
                slot(date(2026, 9, 4, in: cal), date(2026, 9, 5, in: cal)),
                slot(date(2026, 9, 5, in: cal), date(2026, 9, 5, 10, 0, in: cal)),
                slot(date(2026, 9, 5, 11, 0, in: cal), date(2026, 9, 5, 22, 0, in: cal)),
                // 23:30 to the missing midnight: half an hour, ending where 09-06 starts.
                slot(date(2026, 9, 5, 23, 30, in: cal), sep6Start),
                slot(sep6Start, date(2026, 9, 6, 1, 30, in: cal)),
                slot(date(2026, 9, 6, 2, 0, in: cal), sep7),
                slot(sep7, date(2026, 9, 7, 12, 0, in: cal)),
                slot(date(2026, 9, 7, 13, 0, in: cal), date(2026, 9, 8, in: cal)),
                slot(date(2026, 9, 8, in: cal), date(2026, 9, 9, in: cal)),
            ])
        XCTAssertEqual(result[3].durationMinutes, 30)
    }

    // MARK: - 7. limit

    func testLimitReturnsPrefixOfUnlimitedResult() {
        let cal = calendar("America/New_York")
        let base = date(2026, 3, 2, in: cal)
        // Lunch every day for two weeks: two slots per working day.
        let busy = (0..<14).map { day -> TimeSlot in
            let dayStart = cal.date(byAdding: .day, value: day, to: base)!
            return slot(
                cal.date(bySettingHour: 12, minute: 0, second: 0, of: dayStart)!,
                cal.date(bySettingHour: 13, minute: 0, second: 0, of: dayStart)!)
        }
        var query = Query(busy: busy, from: base, to: date(2026, 3, 16, in: cal), calendar: cal)
        let unlimited = assertMatchesReference(query)
        XCTAssertEqual(unlimited.count, 20)

        for limit in [1, 2, 3, 7, 19, 20, 25] {
            query.limit = limit
            let limited = assertMatchesReference(query)
            XCTAssertEqual(limited, Array(unlimited.prefix(limit)), "limit \(limit)")
        }

        // A limit that stops partway through a day's gaps.
        query.limit = 3
        XCTAssertEqual(
            query.slots(),
            [
                slot(date(2026, 3, 2, 9, 0, in: cal), date(2026, 3, 2, 12, 0, in: cal)),
                slot(date(2026, 3, 2, 13, 0, in: cal), date(2026, 3, 2, 17, 0, in: cal)),
                slot(date(2026, 3, 3, 9, 0, in: cal), date(2026, 3, 3, 12, 0, in: cal)),
            ])
    }
}
