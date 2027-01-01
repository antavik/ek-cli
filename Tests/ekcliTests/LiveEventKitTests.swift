import EventKit
import Foundation
import Testing

/// ek-cli against the real Calendar and Reminders of this Mac: the commands
/// that read and change the stores, which nothing else in the tests runs.
///
/// Off unless `EK_CLI_LIVE_TESTS=1` is set (`make test-live`). Each test makes a calendar or reminder list of its own,
/// named `ek-cli-test-…`, works only in it and removes it again; see `LiveStore`. Every command names that calendar or
/// an ID that came out of it, so nothing a person keeps is read or changed. One test at a time: they share the stores.
@Suite("ek-cli against Calendar and Reminders", .serialized, .enabled(if: LiveStore.isEnabled))
struct LiveEventKitTests {
    init() throws {
        try LiveStore.requireReady()
    }

    // MARK: - Events

    @Test("an event: add, update, preview its delete, delete")
    func eventRoundTrip() throws {
        try LiveStore.withScratch(.event) { calendar in
            let (start, end) = (LiveDates.monday(at: 10), LiveDates.monday(at: 11))
            let added = try record(
                "event",
                of: try ekcli(
                    "event", "add", "--calendar", calendar, "--title", "ek-cli-test round trip", "--start",
                    argument(start),
                    "--end", argument(end), "--notes", "Bring slides", "--location", "Room 4", "--url",
                    "https://example.com/agenda", "--alarms", "10", "--availability", "free", "--travel-time", "15"))
            let id = try #require(added["id"] as? String)
            #expect(added["notes"] == nil && added["location"] == nil, "a record is brief unless --include asks")

            var stored = try LiveStore.events(in: calendar)
            // Stops unless the ID is of the event in the test's own calendar: the commands below change and delete it.
            try #require(stored.map(\.id) == [id])
            #expect(stored[0].title == "ek-cli-test round trip")
            #expect(stored[0].start == start && stored[0].end == end)
            #expect(stored[0].notes == "Bring slides")
            #expect(stored[0].location == "Room 4")
            #expect(stored[0].url?.absoluteString == "https://example.com/agenda")
            #expect(stored[0].alarmOffsets == [-600])
            #expect(stored[0].availability == .free)
            // Travel time has no public API to read it with either.
            let shown = try record("event", of: try ekcli("event", "show", id, "--include", "location"))
            #expect(shown["travelTimeMinutes"] as? Int == 15)

            let (later, laterEnd) = (LiveDates.monday(at: 14), LiveDates.monday(at: 15))
            try ekcli(
                "event", "update", id, "--title", "ek-cli-test moved", "--start", argument(later), "--end",
                argument(laterEnd))
            stored = try LiveStore.events(in: calendar)
            try #require(stored.count == 1)
            #expect(stored[0].title == "ek-cli-test moved")
            #expect(stored[0].start == later && stored[0].end == laterEnd)
            #expect(stored[0].notes == "Bring slides", "what wasn't passed must stay")
            #expect(stored[0].url?.absoluteString == "https://example.com/agenda")

            // An empty string is a value: it takes the link away.
            try ekcli("event", "update", id, "--url", "")
            stored = try LiveStore.events(in: calendar)
            try #require(stored.count == 1)
            #expect(stored[0].url == nil, "an empty --url left the link")
            #expect(stored[0].notes == "Bring slides")

            let preview = try ekcli("event", "delete", id, "--dry-run")
            #expect(preview["dryRun"] as? Bool == true)
            #expect((preview["wouldDelete"] as? [String: Any])?["id"] as? String == id)
            #expect(try LiveStore.events(in: calendar).count == 1, "a dry run deleted the event")

            try ekcli("event", "delete", id, "--yes")
            #expect(try LiveStore.events(in: calendar).isEmpty)
            #expect(try refusal("event", "show", id).contains("Event not found"))
        }
    }

    /// The refusal without a terminal needs no store and is in `CLIContractTests`.
    @Test("an event: its delete asks at a terminal, and only a yes deletes it")
    func deleteAsksAtATerminal() throws {
        try LiveStore.withScratch(.event) { calendar in
            let added = try record(
                "event",
                of: try ekcli(
                    "event", "add", "--calendar", calendar, "--title", "ek-cli-test asked about", "--start",
                    argument(LiveDates.monday(at: 10)), "--end", argument(LiveDates.monday(at: 11))))
            let id = try #require(added["id"] as? String)
            // Stops unless the ID is of the event in the test's own calendar: a yes below deletes it.
            try #require(try LiveStore.events(in: calendar).map(\.id) == [id])

            let kept = try runEkcliAtATerminal(["event", "delete", id], answer: "n", environment: environment)
            #expect(kept.stderr.contains("ek-cli-test asked about"), "asked without naming the event.\n\(kept)")
            #expect(kept.stderr.contains("[y/N]"), "\(kept)")
            #expect(kept.status == 1, "\(kept)")
            #expect(try kept.payload()["error"] as? String == "Cancelled: nothing was deleted.", "\(kept)")
            try #require(try LiveStore.events(in: calendar).map(\.id) == [id], "a no deleted the event")

            let deleted = try runEkcliAtATerminal(["event", "delete", id], answer: "y", environment: environment)
            #expect(deleted.stderr.contains("[y/N]"), "deleted without asking.\n\(deleted)")
            #expect(deleted.status == 0, "\(deleted)")
            #expect(try deleted.payload()["deletedEventID"] as? String == id, "\(deleted)")
            #expect(try LiveStore.events(in: calendar).isEmpty, "a yes left the event")
        }
    }

    /// Every occurrence of a series has the same ID, so an ID alone must not be taken for the first one.
    @Test("a series: one occurrence is deleted or changed, the others stay")
    func oneOccurrenceOfASeries() throws {
        try LiveStore.withScratch(.event) { calendar in
            let id = try addWeeklyStandup(in: calendar)
            let listed = try ekcli(
                "event", "list", "--calendar", calendar, "--from", argument(LiveDates.monday(at: 0)), "--days", "28")
            let ids = (listed["events"] as? [[String: Any]] ?? []).map { $0["id"] as? String }
            #expect(ids == [id, id, id, id])
            #expect((listed["searchedFrom"] as? String)?.hasPrefix(argument(LiveDates.monday(at: 0))) == true)
            #expect(listed["searchedFromWeekday"] as? String == "monday")
            #expect((listed["searchedTo"] as? String)?.hasPrefix(argument(LiveDates.monday(4, at: 0))) == true)

            #expect(try refusal("event", "delete", id, "--yes").contains("--occurrence"))
            #expect(try LiveStore.events(in: calendar).count == 4, "a delete that was refused deleted something")

            try ekcli("event", "delete", id, "--occurrence", argument(LiveDates.monday(1, at: 10)), "--yes")
            let left = [LiveDates.monday(0, at: 10), LiveDates.monday(2, at: 10), LiveDates.monday(3, at: 10)]
            #expect(try LiveStore.events(in: calendar).map(\.start) == left)

            try ekcli(
                "event", "update", id, "--occurrence", argument(LiveDates.monday(2, at: 10)), "--title",
                "ek-cli-test moved")
            let stored = try LiveStore.events(in: calendar)
            #expect(stored.map(\.title) == ["ek-cli-test standup", "ek-cli-test moved", "ek-cli-test standup"])
            #expect(stored.map(\.start) == left)

            let next = try ekcli("next", "--calendar", calendar, "--count", "2", "--days", "120")
            let titles = (next["events"] as? [[String: Any]] ?? []).map { $0["title"] as? String }
            // Compared outside `#expect`, which would print a person's titles should `next` ever look past --calendar.
            let areTheTwoThatComeFirst = titles == ["ek-cli-test standup", "ek-cli-test moved"]
            #expect(areTheTwoThatComeFirst, "next didn't give the test's two events, earliest first")
        }
    }

    /// Moving a series makes EventKit forget which occurrences were deleted; `event update` deletes them again.
    @Test("a series: moved as a whole, cut short, deleted")
    func aWholeSeries() throws {
        try LiveStore.withScratch(.event) { calendar in
            let id = try addWeeklyStandup(in: calendar)
            try ekcli("event", "delete", id, "--occurrence", argument(LiveDates.monday(1, at: 10)), "--yes")

            try ekcli(
                "event", "update", id, "--span", "all", "--start", argument(LiveDates.monday(at: 11)), "--end",
                argument(LiveDates.monday(at: 12)))
            var stored = try LiveStore.events(in: calendar)
            try #require(
                stored.map(\.start)
                    == [LiveDates.monday(0, at: 11), LiveDates.monday(2, at: 11), LiveDates.monday(3, at: 11)],
                "every occurrence an hour later, and the deleted one still gone")

            try ekcli(
                "event", "delete", stored[1].id, "--span", "future", "--occurrence",
                argument(LiveDates.monday(2, at: 11)), "--yes")
            stored = try LiveStore.events(in: calendar)
            try #require(stored.map(\.start) == [LiveDates.monday(0, at: 11)])

            try ekcli("event", "delete", stored[0].id, "--span", "all", "--yes")
            #expect(try LiveStore.events(in: calendar).isEmpty)
        }
    }

    /// EventKit is asked for both ends of a range, and `--to` a day is searched to the start of the next: what starts
    /// at that moment, the next day's all-day event first of all, belongs to the next day.
    @Test("a range that ends with a day has nothing of the next day")
    func rangeEndsBeforeTheNextDay() throws {
        try LiveStore.withScratch(.event) { calendar in
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test monday", "--start",
                argument(LiveDates.monday(at: 10)), "--end", argument(LiveDates.monday(at: 11)))
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test tuesday all day", "--start",
                argument(LiveDates.tuesday(at: 0)), "--end", argument(LiveDates.tuesday(at: 23)), "--all-day",
                "--availability", "busy")
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test tuesday midnight", "--start",
                argument(LiveDates.tuesday(at: 0)), "--end", argument(LiveDates.tuesday(at: 1)))
            try #require(try LiveStore.events(in: calendar).count == 3)

            let monday = String(argument(LiveDates.monday(at: 0)).prefix(10))
            let listed = try ekcli("event", "list", "--calendar", calendar, "--from", monday, "--to", monday)
            let titles = (listed["events"] as? [[String: Any]] ?? []).map { $0["title"] as? String }
            // Compared outside `#expect`, as in `oneOccurrenceOfASeries`.
            let isMondayAlone = titles == ["ek-cli-test monday"]
            #expect(isMondayAlone, "\(titles.count) events listed for a day that has one")

            let found = try ekcli("free", "--calendar", calendar, "--from", monday, "--to", monday)
            #expect(found["daysBlockedByAllDayEvents"] == nil, "Tuesday's all-day event took Monday")
            #expect((found["count"] as? Int ?? 0) > 0, "Monday has free time around its one meeting")
        }
    }

    /// A wrong "you are free" is the worst answer `free` can give, so its slots are checked against real events.
    @Test("free: a busy event blocks its time, one marked free doesn't")
    func freeSlots() throws {
        try LiveStore.withScratch(.event) { calendar in
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test busy", "--start",
                argument(LiveDates.monday(at: 10)), "--end", argument(LiveDates.monday(at: 11)))
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test marked free", "--start",
                argument(LiveDates.monday(at: 13)), "--end", argument(LiveDates.monday(at: 14)), "--availability",
                "free")

            let found = try ekcli(
                "free", "--calendar", calendar, "--from", argument(LiveDates.monday(at: 9)), "--to",
                argument(LiveDates.monday(at: 17)), "--duration", "60")
            let slots = found["slots"] as? [[String: Any]] ?? []
            // Printed with seconds and an offset after the minutes.
            let starts = slots.map { ($0["startDate"] as? String).map { String($0.prefix(16)) } }
            #expect(starts == [argument(LiveDates.monday(at: 9)), argument(LiveDates.monday(at: 11))])
            #expect(slots.map { $0["durationMinutes"] as? Int } == [60, 360])
            #expect(found["busyEventCount"] as? Int == 1)
        }
    }

    /// A model got "no slots" for a whole week, and nothing said that one
    /// all-day event a day was behind it. A day of meetings is not such a day.
    @Test("free: a busy all-day event takes its day, and the answer says how many days went that way")
    func freeAllDay() throws {
        try LiveStore.withScratch(.event) { calendar in
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test offsite", "--start",
                argument(LiveDates.monday(at: 0)), "--end", argument(LiveDates.monday(at: 23)), "--all-day",
                "--availability", "busy")
            try ekcli(
                "event", "add", "--calendar", calendar, "--title", "ek-cli-test workshop", "--start",
                argument(LiveDates.tuesday(at: 9)), "--end", argument(LiveDates.tuesday(at: 17)))

            let search = [
                "free", "--calendar", calendar, "--from", argument(LiveDates.monday(at: 9)), "--to",
                argument(LiveDates.tuesday(at: 17)),
            ]
            let blocked = try runEkcli(search, environment: environment).payload()
            #expect(blocked["count"] as? Int == 0)
            #expect(blocked["daysBlockedByAllDayEvents"] as? Int == 1)
            #expect(blocked["daysWithIgnoredAllDayEvents"] == nil)

            let ignored = try runEkcli(search + ["--ignore-all-day"], environment: environment).payload()
            #expect(ignored["count"] as? Int == 1)
            #expect(ignored["daysWithIgnoredAllDayEvents"] as? Int == 1)
            #expect(ignored["daysBlockedByAllDayEvents"] == nil)
        }
    }

    // MARK: - Reminders

    @Test("a reminder: add, complete, preview its delete, delete")
    func reminderRoundTrip() throws {
        try LiveStore.withScratch(.reminder) { list in
            let due = LiveDates.monday(at: 9)
            let added = try record(
                "reminder",
                of: try ekcli(
                    "reminder", "add", "--list", list, "--title", "ek-cli-test buy milk", "--due", argument(due),
                    "--priority",
                    "1", "--notes", "2 litres"))
            let id = try #require(added["id"] as? String)

            var stored = try LiveStore.reminders(in: list)
            try #require(stored.map(\.id) == [id], "not the reminder in the test's own list")
            #expect(stored[0].title == "ek-cli-test buy milk")
            #expect(stored[0].due == due)
            #expect(stored[0].priority == 1)
            #expect(stored[0].notes == "2 litres")
            #expect(!stored[0].isCompleted)

            try ekcli("reminder", "complete", id)
            stored = try LiveStore.reminders(in: list)
            #expect(stored.map(\.isCompleted) == [true])
            #expect(try ekcli("reminder", "list", "--list", list)["count"] as? Int == 0, "open ones only by default")
            #expect(try ekcli("reminder", "list", "--list", list, "--completed", "true")["count"] as? Int == 1)

            let preview = try ekcli("reminder", "delete", id, "--dry-run")
            #expect((preview["wouldDelete"] as? [String: Any])?["id"] as? String == id)
            #expect(try LiveStore.reminders(in: list).count == 1, "a dry run deleted the reminder")

            try ekcli("reminder", "delete", id, "--yes")
            #expect(try LiveStore.reminders(in: list).isEmpty)
            #expect(try refusal("reminder", "show", id).contains("Reminder not found"))

            // A list holds no events, so `free` would call all of its time free.
            #expect(try refusal("free", "--calendar", list).contains("is a Reminders list"))
        }
    }

    // MARK: - Calendars

    /// The one test whose calendar ek-cli makes itself. That a delete without
    /// `--yes` is refused needs no store and is in `CLIContractTests`.
    @Test("a calendar: add, rename, preview its delete, delete")
    func calendarRoundTrip() throws {
        let title = LiveStore.scratchTitle()
        try LiveStore.cleaningUp(title) {
            let id = try #require(try ekcli("calendar", "add", "--title", title)["id"] as? String)
            // Stops unless the ID is of the calendar just made: the commands below rename and delete it.
            try #require(LiveStore.title(of: id) == title)
            let listed = try ekcli("calendar", "list", "--type", "event", "--fields", "id,allowsModifications")
            let own = (listed["calendars"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id }
            #expect(own?["allowsModifications"] as? Bool == true, "calendar list doesn't have the new calendar")

            // The new title keeps the old one in front, which the cleanup goes by.
            try ekcli("calendar", "update", id, "--title", "\(title)-renamed")
            #expect(LiveStore.title(of: id) == "\(title)-renamed")

            let preview = try ekcli("calendar", "delete", id, "--dry-run")
            #expect((preview["wouldDelete"] as? [String: Any])?["id"] as? String == id)
            #expect(LiveStore.title(of: id) != nil, "a dry run deleted the calendar")

            try ekcli("calendar", "delete", id, "--yes")
            #expect(LiveStore.title(of: id) == nil)
        }
    }

}

// MARK: - Running ek-cli

extension LiveEventKitTests {
    /// As the tests' own, but for the time a command may wait for macOS: a Mac
    /// that still has to ask must fail the test, not hold it up.
    private var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["EK_CLI_ACCESS_TIMEOUT": "10"]) { $1 }
    }

    /// Runs a command that has to succeed, and returns what it printed.
    @discardableResult
    private func ekcli(
        _ arguments: String..., sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [String: Any] {
        let run = try runEkcli(arguments, environment: environment, sourceLocation: sourceLocation)
        try #require(run.status == 0, "\(run)", sourceLocation: sourceLocation)
        return try run.payload(sourceLocation: sourceLocation)
    }

    /// Runs a command that has to be turned down, and returns its error.
    private func refusal(
        _ arguments: String..., sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String {
        let run = try runEkcli(arguments, environment: environment, sourceLocation: sourceLocation)
        #expect(run.status == 1, "\(run)", sourceLocation: sourceLocation)
        return try run.payload(sourceLocation: sourceLocation)["error"] as? String ?? ""
    }

    /// The event or reminder inside what a command printed.
    private func record(
        _ key: String, of payload: [String: Any], sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [String: Any] {
        try #require(payload[key] as? [String: Any], "no \(key) in \(payload)", sourceLocation: sourceLocation)
    }

    private func argument(_ date: Date) -> String {
        LiveDates.argument(date)
    }

    /// Four Mondays, 10 to 11. Returns the ID they share.
    private func addWeeklyStandup(in calendar: String) throws -> String {
        let added = try ekcli(
            "event", "add", "--calendar", calendar, "--title", "ek-cli-test standup", "--start",
            argument(LiveDates.monday(at: 10)), "--end", argument(LiveDates.monday(at: 11)),
            "--recurrence-frequency", "weekly", "--recurrence-end-count", "4")
        let id = try #require(try record("event", of: added)["id"] as? String)
        try #require(
            try LiveStore.events(in: calendar).map(\.id) == [id, id, id, id],
            "not the series in the test's own calendar")
        return id
    }
}
