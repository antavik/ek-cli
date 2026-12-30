import EventKit
import Foundation

/// The live tests' own way into Calendar and Reminders, beside ek-cli.
///
/// The live tests run ek-cli against the real stores of this Mac, so they only write into a calendar or reminder
/// list they made themselves. Those are made and removed here, with EventKit directly: the cleanup must not depend
/// on the commands under test. What a command wrote is read back here too, so a mistake that `event add` and
/// `event show` share doesn't hide itself.
///
/// Every read opens a store of its own: one that stays open doesn't see at once what another process, such as
/// ek-cli, has just saved.
enum LiveStore {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["EK_CLI_LIVE_TESTS"] == "1"
    }

    /// Every calendar and list the tests make starts with this, and nothing that doesn't is ever removed.
    static let titlePrefix = "ek-cli-test-"

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Event {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let notes: String?
        let location: String?
        let url: URL?
        /// Seconds from the start, negative for before it.
        let alarmOffsets: [TimeInterval]
        let availability: EKEventAvailability
    }

    struct Reminder {
        let id: String
        let title: String
        let isCompleted: Bool
        let priority: Int
        let notes: String?
        let due: Date?
    }

    // MARK: - Before the first test

    /// Throws unless both stores are open to this process and nothing of an earlier run is left that a person has to
    /// look at. Checked once, before the first test makes anything.
    static func requireReady() throws {
        try readiness.get()
    }

    private static let readiness = Result { try checkReadiness() }

    private static func checkReadiness() throws {
        let store = EKEventStore()
        let requests: [(String, (@escaping (Bool, Error?) -> Void) -> Void)] = [
            ("Calendar", store.requestFullAccessToEvents), ("Reminders", store.requestFullAccessToReminders),
        ]
        for (name, request) in requests {
            let answered = DispatchSemaphore(value: 0)
            var granted = false
            request { isGranted, _ in
                granted = isGranted
                answered.signal()
            }
            guard answered.wait(timeout: .now() + 60) == .success, granted else {
                throw Failure(
                    description: "No access to \(name). Allow it for the app the tests run in, under "
                        + "System Settings > Privacy & Security, then run the live tests again.")
            }
        }

        // Without these two `ek-cli calendar add` falls back to any account; no test calendar may land in a work one.
        _ = try account(for: .event, in: store)

        try clearLeftovers(in: store)
    }

    /// Removes what an earlier run left behind, and throws for what it can't tell to be that, naming it for a person.
    ///
    /// A syncing account can bring a calendar back minutes after a test removed it: seen with iCloud, where removing a
    /// just-made calendar didn't always reach the server. Only what `isAbandoned` takes for such a one is removed.
    private static func clearLeftovers(in store: EKEventStore) throws {
        var unclear: [EKCalendar] = []
        for calendar in store.calendars(for: .event) + store.calendars(for: .reminder)
        where calendar.title.hasPrefix(titlePrefix) {
            guard try isAbandoned(calendar, in: store) else {
                unclear.append(calendar)
                continue
            }
            print("Live tests: removing '\(calendar.title)', which an earlier run left behind empty.")
            try store.removeCalendar(calendar, commit: true)
        }
        guard unclear.isEmpty else {
            let named = unclear.map { "'\($0.title)' (\($0.calendarIdentifier))" }.joined(separator: ", ")
            throw Failure(
                description: "An earlier run left behind: \(named). Not removed: each holds something, is in "
                    + "another account than the tests use, or has a title they don't make. Look at each, "
                    + "delete it with `ek-cli calendar delete <id> --yes`, then run the live tests again.")
        }
    }

    /// Whether a calendar or list is one the tests made and nothing has used since: titled as `scratchTitle` titles
    /// one (or as the calendar test renames it), in the account the tests use, and empty.
    private static func isAbandoned(_ calendar: EKCalendar, in store: EKEventStore) throws -> Bool {
        let type: EKEntityType = calendar.allowedEntityTypes.contains(.reminder) ? .reminder : .event
        let pattern = "^\(titlePrefix)[0-9a-f]{8}(-renamed)?$"
        guard calendar.title.range(of: pattern, options: .regularExpression) != nil,
            let account = try? account(for: type, in: store),
            calendar.source?.sourceIdentifier == account.sourceIdentifier
        else { return false }

        if type == .reminder {
            return try reminders(in: calendar.calendarIdentifier).isEmpty
        }
        // A predicate is cut off after four years, so two: eight years around today.
        let fourYears: TimeInterval = 4 * 365 * 86_400
        return [-fourYears, 0].allSatisfy { offset in
            let start = Date().addingTimeInterval(offset)
            let predicate = store.predicateForEvents(
                withStart: start, end: start.addingTimeInterval(fourYears), calendars: [calendar])
            return store.events(matching: predicate).isEmpty
        }
    }

    // MARK: - Calendars and lists of a test

    /// Runs `body` with the ID of a new, empty calendar (`.event`) or reminder list (`.reminder`), and removes it
    /// afterwards with all that is in it, also when `body` throws.
    static func withScratch(_ type: EKEntityType, _ body: (String) throws -> Void) throws {
        let title = scratchTitle()
        let store = EKEventStore()
        let scratch = EKCalendar(for: type, eventStore: store)
        scratch.title = title
        scratch.source = try account(for: type, in: store)
        try store.saveCalendar(scratch, commit: true)
        let removed = try cleaningUp(title) { try body(scratch.calendarIdentifier) }
        guard removed > 0 else {
            throw Failure(description: "'\(title)' was not there to remove after the test; look for it in Calendar.")
        }
    }

    /// Runs `body`, then removes what is titled `title`, also when `body` throws, and returns how many calendars and
    /// lists that was. For a calendar that `body` has ek-cli make: the title is known before there is an ID, so
    /// nothing is left behind when the command fails half-way.
    @discardableResult
    static func cleaningUp(_ title: String, _ body: () throws -> Void) throws -> Int {
        do {
            try body()
        } catch {
            do {
                _ = try remove(titled: title)
            } catch let cleanup {
                throw Failure(description: "\(error)\nAnd the cleanup failed: \(cleanup)")
            }
            throw error
        }
        return try remove(titled: title)
    }

    /// A title no other test and no earlier run has used.
    static func scratchTitle() -> String {
        titlePrefix + UUID().uuidString.prefix(8).lowercased()
    }

    /// The account a test calendar or list goes to: iCloud, else this Mac's own, and never just any, since a work or
    /// shared account is no place for one. Looked for among the accounts that already hold a calendar of this kind,
    /// because iCloud keeps reminders in an account of their own and its calendar account refuses a list.
    private static func account(for type: EKEntityType, in store: EKEventStore) throws -> EKSource {
        let accounts = store.calendars(for: type).compactMap(\.source)
        guard
            let account = accounts.first(where: { $0.title == "iCloud" })
                ?? accounts.first(where: { $0.sourceType == .local })
        else {
            let kind = type == .event ? "calendar" : "reminder list"
            throw Failure(description: "This Mac has no iCloud or local account to make a test \(kind) in.")
        }
        return account
    }

    /// Removes every calendar and list whose title starts with `title`, which must be one `scratchTitle` made: random,
    /// so it names nothing else. By title and not by ID, because an ID can change when an account syncs.
    private static func remove(titled title: String) throws -> Int {
        guard title.hasPrefix(titlePrefix), title.count == scratchTitle().count else {
            throw Failure(description: "'\(title)' is not a title of the tests; nothing removed.")
        }
        let store = EKEventStore()
        let found = (store.calendars(for: .event) + store.calendars(for: .reminder))
            .filter { $0.title.hasPrefix(title) }
        for calendar in found {
            try store.removeCalendar(calendar, commit: true)
        }
        return found.count
    }

    static func title(of id: String) -> String? {
        EKEventStore().calendar(withIdentifier: id)?.title
    }

    // MARK: - What the stores hold

    /// Every occurrence in the calendar from yesterday on, earliest first.
    static func events(in calendarID: String) throws -> [Event] {
        let store = EKEventStore()
        guard let calendar = store.calendar(withIdentifier: calendarID) else {
            throw Failure(description: "No calendar \(calendarID) to read events from.")
        }
        // A predicate is cut off after four years; the tests stay within one.
        let predicate = store.predicateForEvents(
            withStart: Date().addingTimeInterval(-86_400), end: Date().addingTimeInterval(365 * 86_400),
            calendars: [calendar])
        return store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map { event in
                Event(
                    id: event.eventIdentifier ?? "", title: event.title ?? "", start: event.startDate,
                    end: event.endDate, notes: event.notes, location: event.location, url: event.url,
                    alarmOffsets: (event.alarms ?? []).map(\.relativeOffset), availability: event.availability)
            }
    }

    /// Every reminder in the list, completed or not.
    static func reminders(in listID: String) throws -> [Reminder] {
        let store = EKEventStore()
        guard let list = store.calendar(withIdentifier: listID) else {
            throw Failure(description: "No reminder list \(listID) to read reminders from.")
        }
        let fetched = DispatchSemaphore(value: 0)
        var found: [EKReminder]?
        store.fetchReminders(matching: store.predicateForReminders(in: [list])) { reminders in
            found = reminders
            fetched.signal()
        }
        guard fetched.wait(timeout: .now() + 30) == .success, let found else {
            throw Failure(description: "Reminders did not answer within 30 seconds.")
        }
        return found.map { reminder in
            Reminder(
                id: reminder.calendarItemIdentifier, title: reminder.title ?? "", isCompleted: reminder.isCompleted,
                priority: reminder.priority, notes: reminder.notes,
                due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) })
        }
    }
}

/// The dates the live tests use: Mondays at least 60 days from now, so no alarm goes off and nothing shows up in the
/// weeks a person looks at. All on the local wall clock, as ek-cli reads a date without an offset.
enum LiveDates {
    /// Worked out once, so that a run that goes past midnight keeps its Monday.
    private static let first = Calendar.current.nextDate(
        after: Date().addingTimeInterval(60 * 86_400), matching: DateComponents(hour: 0, weekday: 2),
        matchingPolicy: .nextTime)!

    static func monday(_ week: Int = 0, at hour: Int) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: 7 * week, to: first)!
        return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    static func tuesday(at hour: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: 1, to: monday(at: hour))!
    }

    /// `date` as a command line takes it: `2027-03-01T10:00`.
    static func argument(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.string(from: date)
    }
}
