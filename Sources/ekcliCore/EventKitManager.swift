import ArgumentParser
import CoreGraphics
import CoreLocation
import EventKit
import Foundation

/// What macOS needs before it lets a command-line tool at Calendar and Reminders:
///
/// 1. The privacy usage descriptions (`NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription`)
///    of the program macOS holds responsible. Run from a terminal, that is the terminal app. Started by a program that
///    hands the responsibility over (Claude Desktop does this for MCP servers), it is ek-cli itself, which is why
///    `Info.plist` is linked into the executable (see `Package.swift`).
/// 2. The entitlements in `ek-cli.entitlements`, signed into release builds.
///
/// The first run asks the user for access; a command granted none of the stores it asks for fails with a permission
/// error. Permissions are managed in System Settings > Privacy & Security > Calendars / Reminders.

/// Which EventKit stores a command touches, and so which TCC permission prompts the user sees on first run. Commands
/// request the narrowest scope they can, so a reminders-only workflow never triggers the Calendar prompt and a denied
/// permission it doesn't need causes no "not found" errors. The raw values are the `--type` words of `calendar list`
/// and match the `type` each entry is printed with.
public enum AccessScope: String, CaseIterable, ExpressibleByArgument {
    case events = "event"
    case reminders = "reminder"
    /// Mixed-store commands such as `calendar list`: proceeds on the accessible store if either permission is granted.
    case all

    var includesEvents: Bool { self != .reminders }
    var includesReminders: Bool { self != .events }
}

public class EventKitManager {
    /// `timeFormat` is how event and reminder records render timestamps (see `TimeFormat`, ekctl issue #3). `include`
    /// names the details records carry; everything else is left out (see `Detail`). `fields` names the basic fields
    /// they keep, nil meaning all of them; it has no default, so a caller can't forget to pass on what the user chose.
    ///
    /// `forModel` makes the records lighter for the MCP server's model, which reads every character and is misled by
    /// what it has no use for:
    /// - `calendar` and `list` are the name alone, unless `fields` names a part of one. The ID, type and account are in
    ///   `calendar list`, and a second `title` was taken for the event's place.
    /// - `occurrenceDate` is left out where it repeats `startDate`: a second date read as the day the event belongs to.
    /// - In a listing an attendee is a name and a status, and the user's own entry says so. `event show` has the
    ///   address and the role.
    /// - A moment is local time to the minute, and an all-day event has days (`dateText`): a date is read a token a
    ///   digit, and the offset and the seconds were more than half of them.
    /// - A flag that is false and an `availability` of busy are left out, unless `fields` names them (`lighter`).
    /// - A calendar in `calendar list` is what it is picked by (`calendarDict`).
    public init(
        timeFormat: TimeFormat = .rfc3339, include: Set<Detail> = [], fields: FieldSelection?, forModel: Bool = false
    ) {
        self.timeFormat = timeFormat
        self.include = include
        self.fields = fields
        self.forModel = forModel
    }

    /// As a command builds it: the time format and the reader are both in `output`.
    public convenience init(output: OutputFormatOptions, include: Set<Detail> = [], fields: FieldSelection?) {
        self.init(timeFormat: output.timeFormat, include: include, fields: fields, forModel: output.isForModel)
    }

    private let timeFormat: TimeFormat
    private let forModel: Bool
    private let include: Set<Detail>
    private let fields: FieldSelection?
    private let eventStore = EKEventStore()
    private var calendarAccessGranted = false
    private var reminderAccessGranted = false

    /// Requests access to the stores named by `scope`; must be called before any other EventKit operation. Denial of
    /// a *needed* permission prints an error (in `format`) and exits with `ExitCode.permissionDenied` so scripts can
    /// tell it from other failures. `AccessOutcome` decides what counts as a failure.
    ///
    /// With `EK_CLI_ACCESS_TIMEOUT` set, both requests share one deadline: it limits the whole call, not each prompt.
    public func requestAccess(_ scope: AccessScope = .all, format: OutputFormat = .json) throws {
        let deadline = Self.answerDeadline()
        var events: StoreAccess?
        var reminders: StoreAccess?

        if scope.includesEvents {
            events = try askAccess(to: .event, by: deadline, format: format) { [eventStore] completion in
                eventStore.requestFullAccessToEvents(completion: completion)
            }
            calendarAccessGranted = events == .granted
        }
        if scope.includesReminders {
            reminders = try askAccess(to: .reminder, by: deadline, format: format) { [eventStore] completion in
                eventStore.requestFullAccessToReminders(completion: completion)
            }
            reminderAccessGranted = reminders == .granted
        }

        if let failure = AccessOutcome.failure(scope: scope, events: events, reminders: reminders) {
            print(CommandOutput.error(failure.message).format(format))
            throw failure.exitCode
        }
    }

    /// Past the deadline, prints the error and throws without reading the answer: the callback may still be writing it.
    private func askAccess(
        to entityType: EKEntityType, by deadline: DispatchTime, format: OutputFormat,
        request: (@escaping (Bool, Error?) -> Void) -> Void
    ) throws -> StoreAccess {
        var accessGranted = false
        var accessError: Error?
        let semaphore = DispatchSemaphore(value: 0)
        request { granted, error in
            accessGranted = granted
            accessError = error
            semaphore.signal()
        }
        guard semaphore.wait(timeout: deadline) == .success else {
            print(CommandOutput.error(AccessOutcome.timedOutMessage).format(format))
            throw ExitCode.failure
        }

        if accessGranted { return .granted }
        // Before the error: macOS may give one for a refusal without a prompt too, hiding what the user can do.
        if EKEventStore.authorizationStatus(for: entityType) == .notDetermined { return .undetermined }
        if let accessError = accessError { return .failed(accessError.localizedDescription) }
        return .denied
    }

    /// When to stop waiting for macOS: never, unless `EK_CLI_ACCESS_TIMEOUT` limits it (see `AccessOutcome.timeout`).
    private static func answerDeadline() -> DispatchTime {
        AccessOutcome.timeout(environment: ProcessInfo.processInfo.environment).map { DispatchTime.now() + $0 }
            ?? .distantFuture
    }

    // MARK: - Calendar Operations

    public func createCalendar(title: String, color: String?) -> CommandOutput {
        let sources = eventStore.sources
        guard
            let source = sources.first(where: { $0.sourceType == .calDAV && $0.title == "iCloud" })
                ?? sources.first(where: { $0.sourceType == .local })
                ?? sources.first
        else {
            return CommandOutput.error("No suitable calendar source found")
        }

        let newCalendar = EKCalendar(for: .event, eventStore: eventStore)
        newCalendar.title = title
        newCalendar.source = source

        if let colorHex = color {
            if let cgColor = CGColor.fromHex(colorHex) {
                newCalendar.cgColor = cgColor
            }
        }

        do {
            try eventStore.saveCalendar(newCalendar, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Calendar created successfully",
                "id": newCalendar.calendarIdentifier,
            ])
        } catch {
            return CommandOutput.error("Failed to create calendar: \(error.localizedDescription)")
        }
    }

    public func updateCalendar(calendarID: String, title: String?, color: String?) -> CommandOutput {
        guard let calendar = eventStore.calendar(withIdentifier: calendarID) else {
            return Self.calendarNotFound(id: calendarID)
        }

        if let title = title { calendar.title = title }
        if let colorHex = color {
            if let cgColor = CGColor.fromHex(colorHex) {
                calendar.cgColor = cgColor
            }
        }

        do {
            try eventStore.saveCalendar(calendar, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Calendar updated successfully",
            ])
        } catch {
            return CommandOutput.error("Failed to update calendar: \(error.localizedDescription)")
        }
    }

    /// Deletes everything in the calendar too, which the prompt and the refusal say (see `DeleteGuard`).
    public func deleteCalendar(calendarID: String, mode: DeleteMode) -> CommandOutput {
        guard let calendar = eventStore.calendar(withIdentifier: calendarID) else {
            return Self.stopped(Self.calendarNotFound(id: calendarID), mode)
        }
        // Checked in every mode so neither a preview nor a question promises a delete that would fail.
        guard !calendar.isImmutable else {
            return Self.stopped(
                CommandOutput.error(
                    "Calendar '\(calendar.title)' can't be deleted: it is managed by the system or its account."),
                mode)
        }

        // Rendered before removal: a removed calendar no longer has its fields.
        let isReminderList = calendar.allowedEntityTypes.contains(.reminder)
        let described = calendarDict(
            calendar, type: isReminderList ? "reminder" : "event",
            defaultID: defaultCalendarID(forReminders: isReminderList))

        if let result = resultInsteadOfDeleting(
            mode,
            preview: { CommandOutput.success(Self.dryRunPreview(described)) },
            prompt: {
                DeleteGuard.prompt(
                    .calendar, title: calendar.title,
                    details: [
                        ("Type", isReminderList ? "reminder list" : "event calendar"),
                        ("Source", calendar.source?.title ?? "Unknown"),
                    ],
                    warning: DeleteGuard.calendarWarning)
            },
            again: { deleteCalendar(calendarID: calendarID, mode: $0) })
        {
            return result
        }

        do {
            try eventStore.removeCalendar(calendar, commit: true)
            return CommandOutput.success([
                "status": "success",
                // No title: the record below carries it, where `--fields` can leave it out.
                "message": "Calendar deleted successfully",
                "deletedCalendarID": calendarID,
                // Not `calendar`: CSV and text output render a top-level one as the row, hiding the status and message.
                "deletedCalendar": described,
            ])
        } catch {
            return CommandOutput.error("Failed to delete calendar: \(error.localizedDescription)")
        }
    }

    /// `scope` filters even after `requestAccess(scope)`: a store granted in an earlier run still lists its calendars.
    public func listCalendars(_ scope: AccessScope) -> CommandOutput {
        var calendars: [[String: Any]] = []

        if scope.includesEvents {
            let defaultID = defaultCalendarID(forReminders: false)
            for calendar in eventStore.calendars(for: .event) {
                calendars.append(calendarDict(calendar, type: "event", defaultID: defaultID))
            }
        }
        if scope.includesReminders {
            let defaultID = defaultCalendarID(forReminders: true)
            for calendar in eventStore.calendars(for: .reminder) {
                calendars.append(calendarDict(calendar, type: "reminder", defaultID: defaultID))
            }
        }

        // One kind was asked for, so `type` would say the same in every record.
        if forModel, fields == nil, scope != .all {
            calendars = calendars.map { $0.filter { $0.key != "type" } }
        }
        return CommandOutput.success(["calendars": calendars])
    }

    /// One calendar as `calendar list` and `calendar delete` report it, cut down to `fields` when given.
    func calendarDict(_ calendar: EKCalendar, type: String, defaultID: String?) -> [String: Any] {
        let dict: [String: Any] = [
            "id": calendar.calendarIdentifier,
            "title": calendar.title,
            "type": type,
            "source": calendar.source?.title ?? "Unknown",
            "calendarType": Self.calendarTypeString(calendar.type),
            "color": calendar.cgColor?.hexString ?? "#000000",
            "allowsModifications": calendar.allowsContentModifications,
            // Where `event add` / `reminder add` put things when no calendar is named.
            "isDefault": calendar.calendarIdentifier == defaultID,
        ]
        guard forModel, fields == nil else { return fields?.narrow(dict) ?? dict }
        // What a model picks a calendar by, and what sets few of them apart: the one new things go to, and the ones
        // that can't be written to. The colour and the account's protocol tell it nothing.
        var light = dict
        light["color"] = nil
        light["calendarType"] = nil
        if calendar.calendarIdentifier != defaultID { light["isDefault"] = nil }
        if calendar.allowsContentModifications { light["allowsModifications"] = nil }
        return light
    }

    /// The kind of account behind a calendar: `local` (On My Mac), `calDAV` (iCloud, Google, Fastmail...), `exchange`,
    /// `subscription` (a read-only feed such as public holidays), or `birthday` (generated from Contacts).
    static func calendarTypeString(_ type: EKCalendarType) -> String {
        switch type {
        case .local: return "local"
        case .calDAV: return "calDAV"
        case .exchange: return "exchange"
        case .subscription: return "subscription"
        case .birthday: return "birthday"
        @unknown default: return "unknown"
        }
    }

    // MARK: - Event Operations

    public func listEvents(
        calendarIDs: [String]?,
        from startDate: Date,
        to endDate: Date,
        search: String? = nil,
        availability: AvailabilityFilter? = nil,
        sortedByStartAscending: Bool = false,
        limit: Int? = nil
    ) -> CommandOutput {
        // nil, not an empty array, is EventKit's "all calendars"; an empty selection is an error the CLI catches first.
        var calendars: [EKCalendar]?
        if let calendarIDs = calendarIDs {
            var selected: [EKCalendar] = []
            for id in calendarIDs {
                switch calendar(id, for: .event) {
                case .success(let calendar): selected.append(calendar)
                case .failure(let error): return error
                }
            }
            calendars = selected
        }

        var filtered = fetchEvents(from: startDate, to: endDate, calendars: calendars).filter { event in
            Self.starts(event, before: endDate)
                && EventFilter.matchesSearch(search, in: searchFields(of: event))
                && EventFilter.matchesAvailability(
                    availability,
                    eventAvailability: Self.availabilityString(event.availability))
        }
        if sortedByStartAscending {
            filtered.sort { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
        }
        if let limit = limit, filtered.count > limit {
            filtered = Array(filtered.prefix(limit))
        }
        let eventDicts = filtered.map { eventToDict($0, inListing: true) }

        var listing: [String: Any] = ["events": eventDicts, "count": eventDicts.count]
        // The resolved range, so a reader learns what `today` or `--days 7` meant. Not beside a `limit`: the first few
        // events of a range would read as all there is in it.
        if limit == nil {
            listing["searchedFrom"] = dateText(startDate)
            // In words too: a day nothing starts on has no record to name it.
            listing["searchedFromWeekday"] = Weekdays.name(of: startDate)
            listing["searchedTo"] = rangeEndText(endDate, from: startDate)
        }
        return CommandOutput.success(listing)
    }

    /// Whether `event` starts inside a range that is searched to `end`. The range ends before that moment, but
    /// EventKit's predicate takes in both ends: `--to 2026-03-31` would list the all-day events of April 1.
    static func starts(_ event: EKEvent, before end: Date) -> Bool {
        (event.startDate ?? .distantPast) < end
    }

    /// Whether a blocking event has a place in a `free` search that ends at `end`. An all-day event that starts there
    /// is the next day's. A meeting that starts there stays in: with `--buffer` it takes the minutes before it.
    static func takesTime(_ event: EKEvent, inSearchUntil end: Date) -> Bool {
        !event.isAllDay || starts(event, before: end)
    }

    /// What `--search` looks through: a field only when the record carries it, or a caller could learn hidden text by
    /// probing. The CLI refuses `--search` when `--fields` leaves out the title; this is the backstop.
    func searchFields(of event: EKEvent) -> [String?] {
        [
            shows("title") ? event.title : nil,
            include.contains(.location) ? event.location : nil,
            include.contains(.notes) ? event.notes : nil,
        ]
    }

    /// As for an event, except that a reminder record never carries a location.
    func searchFields(of reminder: EKReminder) -> [String?] {
        [shows("title") ? reminder.title : nil, include.contains(.notes) ? reminder.notes : nil]
    }

    /// Whether records carry the basic field `name`: all of them without `--fields`.
    private func shows(_ name: String) -> Bool { fields?.names.contains(name) ?? true }

    /// Every event occurrence overlapping `[start, end]`, however long the range. EventKit silently truncates a
    /// predicate spanning more than four years to its first four, so the range is fetched in chunks; an event
    /// straddling a chunk boundary comes back from both, so occurrences are deduplicated by ID and start.
    func fetchEvents(from start: Date, to end: Date, calendars: [EKCalendar]?) -> [EKEvent] {
        let chunk: TimeInterval = 3 * 365 * 86_400
        var events: [EKEvent] = []
        struct Occurrence: Hashable {
            let id: String
            let start: TimeInterval
        }
        var seen = Set<Occurrence>()
        var chunkStart = start
        repeat {
            let chunkEnd = min(end, chunkStart.addingTimeInterval(chunk))
            let predicate = eventStore.predicateForEvents(
                withStart: chunkStart, end: chunkEnd, calendars: calendars)
            for event in eventStore.events(matching: predicate) {
                let key = Occurrence(
                    id: event.eventIdentifier ?? "",
                    start: event.startDate?.timeIntervalSinceReferenceDate ?? 0)
                if seen.insert(key).inserted { events.append(event) }
            }
            chunkStart = chunkEnd
        } while chunkStart < end
        return events
    }

    /// Shared by `eventToDict` (output) and `listEvents` (filtering) so the two can't drift apart.
    static func availabilityString(_ a: EKEventAvailability) -> String {
        switch a {
        case .busy: return "busy"
        case .free: return "free"
        case .tentative: return "tentative"
        case .unavailable: return "unavailable"
        case .notSupported: return "notSupported"
        @unknown default: return "unknown"
        }
    }

    /// Finds open time slots across `calendarIDs`, or across every event calendar when it is nil, for `ek-cli free`.
    ///
    /// An event blocks its interval unless it is marked *free*: availability is the user's own statement, so it is
    /// preferred to a guess based on titles. Cancelled events and invitations the user has declined aren't commitments
    /// and don't block. All-day events block by their availability like any other (a busy all-day "Offsite" is a
    /// conflict), except one whose calendar has none to give, such as a holiday; `ignoreAllDay` drops them all.
    ///
    /// When busy all-day events take whole days of the search, the answer says how many (`allDayNote`): without it a
    /// week of all-day markers reads as a week with no time, and nothing says why.
    public func findFreeSlots(
        calendarIDs: [String]?,
        from startDate: Date,
        to endDate: Date,
        durationMinutes: Int,
        workingHours: WorkingHours,
        weekdays: Set<Int>,
        bufferMinutes: Int = 0,
        roundToMinutes: Int = 0,
        limit: Int? = nil,
        ignoreAllDay: Bool = false
    ) -> CommandOutput {
        var calendars: [EKCalendar]?
        if let calendarIDs = calendarIDs {
            // With no calendars the whole window would read as open, worse than an error: guarded here and in the CLI.
            guard !calendarIDs.isEmpty else {
                return CommandOutput.error("No calendars given to search for free time.")
            }
            var selected: [EKCalendar] = []
            for id in calendarIDs {
                let calendar: EKCalendar
                switch self.calendar(id, for: .event) {
                case .success(let found): calendar = found
                case .failure(let error): return error
                }
                // An ID also finds a Reminders list, which holds no events: the window would be reported as free.
                guard calendar.allowedEntityTypes.contains(.event) else {
                    return CommandOutput.error(
                        "'\(calendar.title)' is a Reminders list, not an event calendar. "
                            + "Run `ek-cli calendar list` to find an event calendar.")
                }
                selected.append(calendar)
            }
            calendars = selected
        } else {
            // An account that has not loaded yet has none, nor has a new login: every window would be reported as open.
            guard !eventStore.calendars(for: .event).isEmpty else {
                return CommandOutput.error("No event calendars found to search for free time.")
            }
        }

        var busy: [TimeSlot] = []
        // Kept when they are ignored as well: the answer then says so.
        var allDayBusy: [TimeSlot] = []
        for event in fetchEvents(from: startDate, to: endDate, calendars: calendars) {
            guard Self.blocksTime(event, ignoreAllDay: false), Self.takesTime(event, inSearchUntil: endDate),
                let start = event.startDate,
                let end = event.endDate
            else { continue }
            let interval = TimeSlot(start: start, end: end)
            if event.isAllDay { allDayBusy.append(interval) }
            if Self.blocksTime(event, ignoreAllDay: ignoreAllDay) { busy.append(interval) }
        }

        let slots = FreeBusy.slots(
            busy: busy,
            from: startDate,
            to: endDate,
            workingHours: workingHours,
            weekdays: weekdays,
            minimumDurationMinutes: durationMinutes,
            bufferMinutes: bufferMinutes,
            roundToMinutes: roundToMinutes,
            limit: limit
        )

        let slotDicts = slots.map { slotDict($0) }

        let allDayDays = FreeBusy.daysBlocked(
            byAllDay: allDayBusy, from: startDate, to: endDate, workingHours: workingHours, weekdays: weekdays,
            minimumDurationMinutes: durationMinutes, bufferMinutes: bufferMinutes, roundToMinutes: roundToMinutes)

        return CommandOutput.success(
            [
                "slots": slotDicts,
                "count": slotDicts.count,
                // Named for the filter applied, so it can't be taken for the slot's length in a single-slot response.
                "minimumDurationMinutes": durationMinutes,
                "searchedFrom": dateText(startDate),
                "searchedTo": rangeEndText(endDate, from: startDate),
                "workingHours": workingHours.formatted,
                "weekdays": Weekdays.formatted(weekdays),
                "busyEventCount": busy.count,
            ].merging(allDayNote(days: allDayDays, ignored: ignoreAllDay)) { $1 })
    }

    /// What `free` adds to its answer when busy all-day events take `days` whole days of the search, or would if they
    /// were not `ignored`; nothing when there is no such day.
    ///
    /// The model is also told what to do. A day of leave is an all-day event too, so it must not search without them
    /// unasked, nor offer such a day as free without a word: a wrong "you are free" is the worst answer.
    func allDayNote(days: Int, ignored: Bool) -> [String: Any] {
        guard days > 0 else { return [:] }
        var note: [String: Any] = [ignored ? "daysWithIgnoredAllDayEvents" : "daysBlockedByAllDayEvents": days]
        if forModel {
            note["hint"] =
                ignored
                ? "Busy all-day events on those days were ignored: tell the user."
                : "Busy all-day events block those days: tell the user. "
                    + "Pass ignore_all_day true only if the user wants those days searched too."
        }
        return note
    }

    func slotDict(_ slot: TimeSlot) -> [String: Any] {
        // `startDate`/`endDate`, not `start`/`end`: slot rows sit alongside event and reminder rows in CSV and jq
        // pipelines, which use the longer names.
        let dict: [String: Any] = [
            "startDate": dateText(slot.start),
            "endDate": dateText(slot.end),
            "durationMinutes": slot.durationMinutes,
            "weekday": Weekdays.name(of: slot.start),
        ]
        return fields?.narrow(dict) ?? dict
    }

    /// The `findFreeSlots` rule on plain values, not an `EKEvent`, so it can be unit-tested without a live store: an
    /// in-memory `EKEvent` can't hold an availability, which lives on its calendar.
    public static func blocksTime(
        availability: EKEventAvailability,
        isAllDay: Bool,
        status: EKEventStatus,
        currentUserDeclined: Bool,
        ignoreAllDay: Bool
    ) -> Bool {
        // Without availability a calendar can't mark all-day events free: holidays and birthdays would take their days.
        if isAllDay && (ignoreAllDay || availability == .notSupported) { return false }
        if availability == .free { return false }
        if status == .canceled { return false }
        if currentUserDeclined { return false }
        return true
    }

    /// Whether an occurrence present after a series edit is one the user had deleted before it. All values are floating
    /// (zone-free) seconds, as `WallClockShift.floating` produces; `original` is the occurrence's slot shifted back by
    /// the series' move.
    ///
    /// It is, only if its slot lies in `lowest...highest` and matches none of the `previous` slots within `tolerance`.
    /// `observedUntil` is where the before-snapshot's window ended: a slot past it was never observed, so its absence
    /// from `previous` proves nothing (moving a series earlier pulls such slots into the fetch window).
    static func isReturnedDeletion(
        original: TimeInterval, previous: [TimeInterval],
        lowest: TimeInterval, highest: TimeInterval,
        observedUntil: TimeInterval, tolerance: TimeInterval
    ) -> Bool {
        guard original >= lowest - tolerance, original <= highest + tolerance,
            original <= observedUntil - tolerance
        else { return false }
        return !previous.contains { abs($0 - original) <= tolerance }
    }

    static func blocksTime(_ event: EKEvent, ignoreAllDay: Bool) -> Bool {
        let declined =
            event.attendees?.contains {
                $0.participantStatus == .declined && $0.isCurrentUser
            } ?? false
        return blocksTime(
            availability: event.availability,
            isAllDay: event.isAllDay,
            status: event.status,
            currentUserDeclined: declined,
            ignoreAllDay: ignoreAllDay)
    }

    enum EventLookup {
        case success(EKEvent)
        /// The error response to print, already worded for the user.
        case failure(CommandOutput)
    }

    /// Every occurrence of a recurring series shares one identifier, and `event(withIdentifier:)` always answers with
    /// the *first* one, so `occurrence` (the start time shown in `event list`, or its `occurrenceDate`) says which is
    /// meant. Occurrences edited on their own carry a `/RID=` suffix and resolve directly.
    ///
    /// - Parameter requireOccurrenceForSeries: when true, a bare series ID is refused rather than meaning its first
    ///   occurrence. Updates and deletes pass true unless the span is `all`; without the check, `event delete <id>` on
    ///   a listed weekly meeting would delete the first meeting of the series instead.
    func resolveEvent(
        eventID: String,
        occurrence: Date?,
        requireOccurrenceForSeries: Bool = false
    ) -> EventLookup {
        guard let event = eventStore.event(withIdentifier: eventID) else {
            return .failure(CommandOutput.error("Event not found with ID: \(eventID)"))
        }
        let series = EventIdentifiers.seriesID(eventID)
        guard let occurrence = occurrence else {
            // Judged by the ID's shape, not `isDetached`: when a series' first occurrence has been edited on its own,
            // the bare series ID resolves to that detached occurrence without being a choice of occurrence.
            if requireOccurrenceForSeries && series == eventID
                && (event.hasRecurrenceRules || event.isDetached)
            {
                return .failure(
                    CommandOutput.error(
                        "'\(event.title ?? "Untitled")' is a recurring event, and every occurrence shares "
                            + "this ID. Pass --occurrence with the occurrence's start time (its startDate in "
                            + "`ek-cli event list`) to choose one, or --span all for the whole series."))
            }
            return .success(event)
        }

        var candidates: [EKEvent] = []
        func consider(_ candidate: EKEvent) {
            let key = { (e: EKEvent) in "\(e.eventIdentifier ?? "")@\(e.startDate?.timeIntervalSinceReferenceDate ?? 0)"
            }
            if !candidates.contains(where: { key($0) == key(candidate) }) { candidates.append(candidate) }
        }
        func sameInstant(_ date: Date?) -> Bool {
            guard let date = date else { return false }
            return abs(date.timeIntervalSince(occurrence)) < 1
        }

        // An occurrence moved on its own is stored under its original slot: `<series>/RID=<seconds since 2001>`.
        // Looking that up directly finds it however far it was moved. A floating all-day event's slot is that date's
        // midnight in UTC rather than local midnight, so that spelling is tried as well.
        var slots = [occurrence]
        if event.isAllDay {
            let local = Calendar.current.dateComponents([.year, .month, .day], from: occurrence)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            if let midnight = utc.date(from: local) { slots.append(midnight) }
        }
        for slot in slots {
            let rid = "\(series)/RID=\(Int(slot.timeIntervalSinceReferenceDate.rounded()))"
            if let detached = eventStore.event(withIdentifier: rid),
                EventIdentifiers.seriesID(detached.eventIdentifier ?? "") == series,
                detached.eventIdentifier == rid || sameInstant(detached.occurrenceDate)
            {
                consider(detached)
            }
        }
        // Matching on startDate *or* occurrenceDate finds an occurrence whether the caller copied its current start
        // time or its original slot (they differ once it has been moved on its own).
        let window: TimeInterval = 24 * 60 * 60
        for candidate in fetchEvents(
            from: occurrence.addingTimeInterval(-window), to: occurrence.addingTimeInterval(window),
            calendars: event.calendar.map { [$0] })
        where EventIdentifiers.seriesID(candidate.eventIdentifier ?? "") == series
            && (sameInstant(candidate.startDate) || sameInstant(candidate.occurrenceDate))
        {
            consider(candidate)
        }

        switch candidates.count {
        case 0:
            return .failure(
                CommandOutput.error(
                    "No occurrence of '\(event.title ?? "Untitled")' starts at "
                        + "\(dateText(occurrence)). Run `ek-cli event list` to see "
                        + "when its occurrences start."))
        case 1:
            return .success(candidates[0])
        default:
            // An occurrence moved onto another's slot: both match, and either pick could edit or delete the wrong one.
            let listed = candidates.map {
                "\($0.eventIdentifier ?? "") (starts \(dateText($0.startDate)))"
            }.joined(separator: "; ")
            return .failure(
                CommandOutput.error(
                    "--occurrence \(dateText(occurrence)) matches "
                        + "\(candidates.count) occurrences of '\(event.title ?? "Untitled")': \(listed). "
                        + "Pass the ID of the one you mean instead (an occurrence moved on its own has an "
                        + "ID ending in /RID=…)."))
        }
    }

    public func showEvent(eventID: String, occurrence: Date? = nil) -> CommandOutput {
        switch resolveEvent(eventID: eventID, occurrence: occurrence) {
        case .failure(let error): return error
        case .success(let event): return CommandOutput.success(["event": eventToDict(event)])
        }
    }

    // MARK: Side effects of series edits

    /// What a calendar held before a series-wide change, to detect and report what EventKit changed beyond the request.
    ///
    /// EventKit keeps a series split off with `.futureEvents` linked to its original, and changes to the original can
    /// cascade into it: a `.futureEvents` removal also removes the split-off series, and moving the original's start
    /// can move it too and drop occurrences. No public API shows the link, so before and after are compared.
    private struct Snapshot {
        let from: Date
        let to: Date
        let calendars: [EKCalendar]
        /// Start times of each series' occurrences, keyed by series ID.
        var starts: [String: [TimeInterval]] = [:]
        var titles: [String: String] = [:]
        /// Original slots (`occurrenceDate`) of each series' occurrences.
        var slots: [String: Set<TimeInterval>] = [:]
        /// Start and title of each occurrence: a cascade can rename as well as move or delete.
        var signatures: [String: [String]] = [:]
    }

    /// Calendars by ID, fetched fresh: `eventStore.reset()` invalidates calendar objects as well as events.
    private func calendars(_ ids: [String]) -> [EKCalendar] {
        ids.compactMap { eventStore.calendar(withIdentifier: $0) }
    }

    private func snapshot(from: Date, to: Date, calendars: [EKCalendar]) -> Snapshot {
        var snap = Snapshot(from: from, to: to, calendars: calendars)
        for event in fetchEvents(from: from, to: to, calendars: calendars) {
            let series = EventIdentifiers.seriesID(event.eventIdentifier ?? "")
            snap.starts[series, default: []].append(event.startDate.timeIntervalSinceReferenceDate)
            snap.signatures[series, default: []].append(
                "\(event.startDate.timeIntervalSinceReferenceDate)|\(event.title ?? "")")
            snap.slots[series, default: []].insert(
                (event.occurrenceDate ?? event.startDate).timeIntervalSinceReferenceDate.rounded())
            snap.titles[series] = event.title ?? "Untitled"
        }
        return snap
    }

    /// Series other than `expected` whose occurrences changed between the two snapshots.
    private func sideEffects(before: Snapshot, after: Snapshot, expected: Set<String>) -> [[String: Any]] {
        before.starts.keys.filter { !expected.contains($0) }.sorted().compactMap { series in
            let was = (before.starts[series] ?? []).sorted()
            let now = (after.starts[series] ?? []).sorted()
            guard
                was != now
                    || (before.signatures[series] ?? []).sorted() != (after.signatures[series] ?? []).sorted()
            else { return nil }
            return [
                "id": series,
                "title": before.titles[series] ?? "Untitled",
                "change": now.isEmpty ? "deleted" : "changed",
                "occurrencesBefore": was.count,
                "occurrencesAfter": now.count,
            ]
        }
    }

    private static func sideEffectWarning(_ affected: [[String: Any]]) -> String? {
        guard !affected.isEmpty else { return nil }
        let names = affected.map { "'\($0["title"] ?? "")'" }.joined(separator: ", ")
        return "EventKit also changed \(affected.count == 1 ? "another series" : "\(affected.count) other series") "
            + "in this calendar: \(names), listed in alsoAffected. This happens to a series that was split off "
            + "this one with --span future. Check them with `ek-cli event list`."
    }

    // MARK: Update

    public func updateEvent(
        eventID: String,
        occurrence: Date? = nil,
        span: EventSpan = .this,
        title newTitle: String?,
        startDate: Date?,
        endDate: Date?,
        location: String?,
        notes: String?,
        allDay: Bool?,
        url: String?,
        availability: AvailabilitySetting?,
        travelTime: TimeInterval?,
        alarms: [Double]?,
        addAlarms: [Double]? = nil,
        calendarID: String? = nil,
        recurrence: RecurrenceSpec = RecurrenceSpec(),
        geocodeLocation: Bool,
        stamp: AgentStamp? = nil
    ) -> CommandOutput {
        let addressed: EKEvent
        switch resolveEvent(
            eventID: eventID, occurrence: occurrence, requireOccurrenceForSeries: span != .all)
        {
        case .failure(let error): return error
        case .success(let event): addressed = event
        }
        let partOfSeries = addressed.hasRecurrenceRules || addressed.isDetached
        let title = addressed.title ?? "Untitled"
        let seriesID = EventIdentifiers.seriesID(addressed.eventIdentifier ?? eventID)
        let first = partOfSeries ? eventStore.event(withIdentifier: seriesID) : addressed

        let target: EKEvent
        switch seriesTarget(for: addressed, span: span, partOfSeries: partOfSeries) {
        case .failure(let error): return error
        case .success(let event): target = event
        }
        guard let addressedStart = addressed.startDate, let addressedEnd = addressed.endDate,
            let targetStart = target.startDate, target.endDate != nil
        else {
            return CommandOutput.error("'\(title)' has no start or end date, so it can't be updated.")
        }

        // Validate everything that can be refused before changing anything.
        var newCalendar: EKCalendar?
        if let calendarID = calendarID {
            switch writableEventCalendar(calendarID) {
            case .failure(let error): return error
            case .success(let calendar): newCalendar = calendar
            }
            // EventKit keeps a series in one calendar: assigning a new one to a single occurrence and saving it with
            // `.thisEvent` silently moves every occurrence, detached ones included.
            if partOfSeries && span != .all
                && newCalendar?.calendarIdentifier != target.calendar?.calendarIdentifier
            {
                return CommandOutput.error(
                    "'\(title)' is part of a recurring series, and EventKit can only move a whole series "
                        + "between calendars. Pass --span all to move every occurrence.")
            }
        }

        // The rule the series has now; a detached occurrence carries none of its own, so it's read from the series.
        let currentRule = (target.recurrenceRules?.first ?? first?.recurrenceRules?.first)
            .map(RecurrenceSpec.init)
        var newRule: RecurrenceSpec?
        if !recurrence.isEmpty {
            // With `.thisEvent`, EventKit keeps the series' rule, detaches this one occurrence and reports success.
            if partOfSeries && span == .this {
                return CommandOutput.error(
                    "Changing the recurrence of '\(title)' needs --span future (this occurrence onwards) "
                        + "or --span all (the whole series).")
            }
            // EventKit mishandles a `.futureEvents` save of a rule through an occurrence that was edited on its own: it
            // splits the series but leaves the occurrence stranded in the old one.
            if addressed.isDetached && span == .future {
                return CommandOutput.error(
                    "This occurrence of '\(title)' was edited on its own, and EventKit can't start a new "
                        + "recurrence from it. Use --span all, or --span future from an occurrence that hasn't "
                        + "been edited.")
            }
            if recurrence.removesRecurrence {
                guard partOfSeries else {
                    return CommandOutput.error("'\(title)' doesn't repeat, so there's no recurrence to remove.")
                }
            } else {
                let rule = recurrence.applying(to: currentRule)
                guard rule.ekRule != nil else {
                    return CommandOutput.error(
                        "'\(title)' doesn't repeat, so there's no recurrence to change. "
                            + "Pass --recurrence-frequency to make it repeat.")
                }
                do {
                    try recurrence.validate(against: rule)
                } catch {
                    return CommandOutput.error("\(error)")
                }
                newRule = rule
            }
        }

        if travelTime != nil && !Self.supportsTravelTime(target) {
            // See `travelTimeKey` for why the guard is not optional.
            return CommandOutput.error(
                "Travel time is not supported by EventKit on this version of macOS; omit --travel-time.")
        }

        // Times are a clock-time shift of the addressed occurrence, in the event's own zone (see `WallClockShift`). For
        // `--span all` the same shift is applied to the series' first occurrence: moving "the 16 March standup" to
        // 11:00 moves every standup to 11:00 rather than restarting the series on 16 March.
        let timeZone = target.timeZone ?? .current
        let startShift = startDate.map { WallClockShift(from: addressedStart, to: $0, in: timeZone) }
        let endShift = endDate.map { WallClockShift(from: addressedEnd, to: $0, in: timeZone) }
        let seriesEdit = partOfSeries && span != .this
        // A series edit snapshots a window widened by the shift (below), so an unbounded move would be an unbounded
        // fetch. Moving a single event fetches nothing, however far it goes.
        let shiftLimit = TimeInterval(DateRanges.maximumDays) * 86_400
        if seriesEdit, abs(startShift?.seconds ?? 0) > shiftLimit || abs(endShift?.seconds ?? 0) > shiftLimit {
            return CommandOutput.error("--start/--end would move the event more than \(DateRanges.maximumDays) days.")
        }

        // A rule pinned to particular days keeps generating them: moving a Monday-only series to Tuesday would leave
        // its first occurrence on a Tuesday and every other on a Monday. Only the pinned part matters (a Monday series
        // moved a week later is still on Mondays), and only when the caller isn't replacing it.
        if seriesEdit, let shift = startShift, !shift.isZero, let rule = newRule ?? currentRule {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = timeZone
            let moved = shift.applied(to: addressedStart)
            func changes(_ component: Calendar.Component) -> Bool {
                gregorian.component(component, from: addressedStart) != gregorian.component(component, from: moved)
            }
            let pinned: [(Bool, Bool, String)] = [
                (
                    rule.daysOfTheWeek != nil && recurrence.daysOfTheWeek == nil, changes(.weekday),
                    "--recurrence-days"
                ),
                (
                    rule.daysOfTheMonth != nil && recurrence.daysOfTheMonth == nil, changes(.day),
                    "--recurrence-days-of-month"
                ),
                (
                    rule.monthsOfTheYear != nil && recurrence.monthsOfTheYear == nil, changes(.month),
                    "--recurrence-months"
                ),
                (
                    (rule.daysOfTheYear != nil && recurrence.daysOfTheYear == nil)
                        || (rule.weeksOfTheYear != nil && recurrence.weeksOfTheYear == nil),
                    changes(.day) || changes(.month), "--recurrence-days-of-year or --recurrence-weeks-of-year"
                ),
            ]
            if let (_, _, flag) = pinned.first(where: { $0.0 && $0.1 }) {
                return CommandOutput.error(
                    "This moves '\(title)' to a different day, but its recurrence is pinned to particular "
                        + "days, so EventKit would keep repeating on the old ones. Pass the new days with \(flag) "
                        + "as well, or move it to the same day of the week or month.")
            }
        }

        // "From this occurrence on, stop repeating": EventKit ignores a `.futureEvents` save that removes the rule
        // mid-series and strips it from the whole series instead, deleting every occurrence but the first. A
        // one-occurrence rule *does* split the series, so that's saved first and the new series' rule removed after.
        let isFirstOccurrence =
            first.map {
                abs(($0.occurrenceDate ?? $0.startDate).timeIntervalSince(addressed.occurrenceDate ?? addressedStart))
                    < 1
            } ?? true
        let endsSeriesHere = recurrence.removesRecurrence && span == .future && !isFirstOccurrence

        // The `Snapshot` before a series-wide change runs from the series' start to four years past now (or past its
        // start, if later), widened by any time shift so both snapshots cover the same occurrences.
        let shiftMargin = abs(startShift?.seconds ?? 0) + 2 * 86_400
        let windowStart = min(first?.startDate ?? targetStart, targetStart).addingTimeInterval(-shiftMargin)
        let windowEnd = max(windowStart, Date()).addingTimeInterval(4 * 365 * 86_400 + shiftMargin)
        let watchedCalendarIDs = [target.calendar, newCalendar].compactMap { $0?.calendarIdentifier }
        let before =
            seriesEdit
            ? snapshot(from: windowStart, to: windowEnd, calendars: calendars(watchedCalendarIDs)) : nil
        // The slot the target occupied, to measure how far EventKit moved the series (see the re-cancelling below).
        let targetSlot = target.occurrenceDate ?? targetStart

        if target === addressed {
            if let startDate = startDate { target.startDate = startDate }
            if let endDate = endDate { target.endDate = endDate }
        } else {
            if let shift = startShift { target.startDate = shift.applied(to: target.startDate) }
            if let shift = endShift { target.endDate = shift.applied(to: target.endDate) }
        }
        if let newTitle = newTitle { target.title = newTitle }
        if let location = location {
            target.location = location
            target.structuredLocation = resolveLocation(location, geocode: geocodeLocation)
        }
        // An agent's change ends the notes with its line even when it leaves them as they are.
        if let notes = AgentStamp.notes(new: notes, current: target.notes, stamp: stamp) { target.notes = notes }
        if let allDay = allDay { target.isAllDay = allDay }
        if let url = url { target.url = Self.link(from: url, keeping: target.url) }
        if let availability = availability {
            target.availability = availability.ekAvailability
        }
        if let travelTime = travelTime {
            target.setValue(travelTime, forKey: Self.travelTimeKey)
        }
        if let alarms = alarms {
            for alarm in target.alarms ?? [] { target.removeAlarm(alarm) }
            for offset in alarms { target.addAlarm(EKAlarm(relativeOffset: offset)) }
        }
        if let addAlarms = addAlarms {
            let existing = Set((target.alarms ?? []).filter { $0.absoluteDate == nil }.map(\.relativeOffset))
            for offset in addAlarms where !existing.contains(offset) {
                target.addAlarm(EKAlarm(relativeOffset: offset))
            }
        }
        if let newCalendar = newCalendar { target.calendar = newCalendar }
        if endsSeriesHere, var single = currentRule {
            single.end = .count(1)
            target.recurrenceRules = single.ekRule.map { [$0] }
        } else if recurrence.removesRecurrence {
            target.recurrenceRules = nil
        } else if let rule = newRule?.ekRule {
            target.recurrenceRules = [rule]
        }

        do {
            try eventStore.save(target, span: span == .this ? .thisEvent : .futureEvents)
        } catch {
            return CommandOutput.error("Failed to update event: \(error.localizedDescription)")
        }

        // Read everything back from the store from here on: objects fetched before a series save can be stale.
        let savedID = target.eventIdentifier ?? eventID
        let savedSeries = EventIdentifiers.seriesID(savedID)
        let addressedID = addressed.eventIdentifier
        let movedThroughFirst = target !== addressed && addressed.isDetached
        let savedStart = target.startDate ?? targetStart
        let split = span == .future && savedSeries != seriesID
        let finalCalendarID = (newCalendar ?? target.calendar)?.calendarIdentifier
        var warnings: [String] = []
        eventStore.reset()

        // `.futureEvents` from mid-series splits it: earlier occurrences keep the old ID, the rest become a new series
        // with a new one. When the save also carries a new rule, EventKit truncates the old series correctly but saves
        // the new one *without* the rule (observed on macOS 26), so it's applied again to the new series' first
        // occurrence. Ending the series here removes the one-occurrence rule saved above the same way.
        if split && (newRule != nil || endsSeriesHere) {
            if let head = eventStore.event(withIdentifier: savedID) {
                if endsSeriesHere {
                    head.recurrenceRules = nil
                } else if var rule = newRule {
                    // A series that ended after N occurrences still ends after N in total: the new series gets what the
                    // old one hadn't used, unless the caller set a new end or a new rule.
                    if recurrence.frequency == nil && recurrence.end == nil, case .count(let total) = rule.end,
                        case .count(let used)? = eventStore.event(withIdentifier: seriesID)?
                            .recurrenceRules?.first.map({ RecurrenceSpec($0).end })
                    {
                        rule.end = .count(max(1, total - used))
                    }
                    head.recurrenceRules = rule.ekRule.map { [$0] }
                }
                do {
                    try eventStore.save(head, span: .futureEvents)
                } catch {
                    // The ID ends with a UID its creator chose: it is named once, as data, never inside a command.
                    warnings.append(
                        "The series was split at this occurrence (new ID \(savedID)), but its new recurrence "
                            + "couldn't be applied: \(error.localizedDescription). Set it with "
                            + "`ek-cli event update` on that ID, `--span all` and the --recurrence-* flags.")
                }
            } else {
                warnings.append(
                    "The series was split at this occurrence, but the new series (\(savedID)) couldn't be read "
                        + "back to apply its recurrence. Check it with `ek-cli event list`.")
            }
            eventStore.reset()
        }

        // An occurrence edited on its own keeps its times when the series moves, but the caller gave *this* one a time.
        if movedThroughFirst, startDate != nil || endDate != nil, let id = addressedID,
            let occurrence = eventStore.event(withIdentifier: id)
        {
            if let startDate = startDate { occurrence.startDate = startDate }
            if let endDate = endDate { occurrence.endDate = endDate }
            do {
                try eventStore.save(occurrence, span: .thisEvent)
            } catch {
                warnings.append(
                    "The series moved, but this occurrence (edited on its own earlier) couldn't be moved to the "
                        + "time given: \(error.localizedDescription).")
            }
            eventStore.reset()
        }

        // Re-saving a series' rule or moving its start makes EventKit forget which occurrences were deleted from it
        // (their exclusions are keyed to the old times), so they come back. Any occurrence whose original slot wasn't
        // there before is one of those, and is deleted again. The shift is read from what EventKit did to the target's
        // slot, not the request: saving through an occurrence moved on its own rebuilds the series from where it sits.
        //
        // Slots are compared with a few hours' tolerance: EventKit repeats at most daily, so distinct slots are ~23
        // hours apart or more, while a slot moved into a DST gap lands up to an hour off. Only when the rule produces
        // the same slots as before (unchanged, or only its end changed), and only within the range the old slots
        // covered and the before-snapshot observed.
        var recancelled = 0
        let seriesShift = WallClockShift(from: targetSlot, to: savedStart, in: timeZone)
        let slotsKept = recurrence.isEmpty || recurrence.changesOnlyEnd
        if seriesEdit, slotsKept, !recurrence.removesRecurrence, newRule != nil || !seriesShift.isZero,
            let before = before, let previous = before.slots[seriesID], !previous.isEmpty
        {
            let tolerance: TimeInterval = 3 * 3600
            let floatingPrevious = previous.map {
                WallClockShift.floating(Date(timeIntervalSinceReferenceDate: $0), in: timeZone)
            }.sorted()
            // From the series' own first slot (which may itself have been deleted), or from the addressed occurrence
            // for `future`. An unchanged rule produces its old slots, so any newcomer is a returned deletion; a changed
            // end may add slots past the old last one.
            let lowest =
                span == .future
                ? WallClockShift.floating(addressed.occurrenceDate ?? addressedStart, in: timeZone)
                : min(floatingPrevious[0], WallClockShift.floating(targetSlot, in: timeZone))
            let highest = recurrence.isEmpty ? .infinity : floatingPrevious[floatingPrevious.count - 1]
            let observedUntil = WallClockShift.floating(windowEnd, in: timeZone)
            for event in fetchEvents(from: windowStart, to: windowEnd, calendars: calendars(watchedCalendarIDs))
            where EventIdentifiers.seriesID(event.eventIdentifier ?? "") == savedSeries && !event.isDetached {
                let slot = event.occurrenceDate ?? event.startDate!
                let original = WallClockShift.floating(slot, in: timeZone) - seriesShift.seconds
                if Self.isReturnedDeletion(
                    original: original, previous: floatingPrevious, lowest: lowest, highest: highest,
                    observedUntil: observedUntil, tolerance: tolerance)
                {
                    do {
                        try eventStore.remove(event, span: .thisEvent)
                        recancelled += 1
                    } catch {
                        warnings.append(
                            "An occurrence deleted earlier came back at \(dateText(slot)) "
                                + "and couldn't be removed again: \(error.localizedDescription).")
                    }
                }
            }
            if recancelled > 0 { eventStore.reset() }
        }

        var payload: [String: Any] = [
            "status": "success",
            "message": "Event updated successfully",
            "span": span.rawValue,
        ]
        // The occurrence the caller addressed, as it now stands: where they asked for it, or where the series' move put
        // it. The series' first occurrence (what a `--span all` save goes through) may itself be deleted or moved, so
        // it isn't reported.
        let expected = startDate ?? seriesShift.applied(to: addressed.occurrenceDate ?? addressedStart)
        let saved =
            fetchEvents(
                from: expected.addingTimeInterval(-2 * 86_400), to: expected.addingTimeInterval(2 * 86_400),
                calendars: calendars([finalCalendarID].compactMap { $0 })
            ).filter {
                $0.eventIdentifier == addressedID || EventIdentifiers.seriesID($0.eventIdentifier ?? "") == savedSeries
            }.min { abs($0.startDate.timeIntervalSince(expected)) < abs($1.startDate.timeIntervalSince(expected)) }
            ?? eventStore.event(withIdentifier: savedID)
        if let saved = saved { payload["event"] = eventToDict(saved) }
        if recancelled > 0 {
            payload["recancelledOccurrences"] = recancelled
            warnings.append(
                "Saving the series brought back \(recancelled) occurrence(s) that had been deleted; "
                    + "they were deleted again.")
        }
        if let before = before {
            let after = snapshot(from: windowStart, to: windowEnd, calendars: calendars(watchedCalendarIDs))
            let affected = sideEffects(before: before, after: after, expected: [seriesID, savedSeries])
            if !affected.isEmpty {
                payload["alsoAffected"] = affected
                if let warning = Self.sideEffectWarning(affected) { warnings.append(warning) }
            }
        }
        if !warnings.isEmpty { payload["warnings"] = warnings }
        return CommandOutput.success(payload)
    }

    /// The event a span-aware change acts on: the addressed occurrence, or, for `--span all` on a series, the series'
    /// first occurrence (saving or removing that with `.futureEvents` covers every occurrence).
    private func seriesTarget(
        for addressed: EKEvent, span: EventSpan, partOfSeries: Bool
    ) -> EventLookup {
        guard span == .all && partOfSeries else { return .success(addressed) }
        let series = EventIdentifiers.seriesID(addressed.eventIdentifier ?? "")
        guard let first = eventStore.event(withIdentifier: series) else {
            return .failure(
                CommandOutput.error("Couldn't find the series '\(addressed.title ?? "Untitled")' belongs to."))
        }
        return .success(first)
    }

    enum CalendarLookup {
        case success(EKCalendar)
        case failure(CommandOutput)
    }

    /// The calendar an option names among those for `entity`: the one with that ID, or else the only one with that
    /// title, whatever its case. An event record shows its calendar by title, and a reader passes that back.
    ///
    /// A title that several calendars have is refused with their IDs: any pick could read or write the wrong one. An ID
    /// is looked up first and finds a calendar of either kind, as it always has.
    func calendar(_ name: String, for entity: EKEntityType) -> CalendarLookup {
        if let calendar = eventStore.calendar(withIdentifier: name) { return .success(calendar) }
        let calendars = eventStore.calendars(for: entity)
        return Self.calendar(titled: name, among: calendars, isReminderList: entity == .reminder)
    }

    /// For the model, the refusal of a name that was resolved as an alias and is also the title of another calendar;
    /// nil when no name is.
    ///
    /// A record shows the model a calendar by its title, and it passes that back; an alias of that name would send the
    /// call to the alias's calendar. On a command line the alias wins, as it always has: whoever typed the name set it.
    ///
    /// `names` are as they were passed and `ids` what each was resolved to, in the same order. `scope` is the kind of
    /// calendar the command works on.
    public func titleClash(ofAliases names: [String], for ids: [String], in scope: AccessScope) -> CommandOutput? {
        guard forModel else { return nil }
        let calendars =
            (scope.includesEvents ? eventStore.calendars(for: .event) : [])
            + (scope.includesReminders ? eventStore.calendars(for: .reminder) : [])
        return zip(names, ids).lazy.compactMap { self.titleClash(ofAlias: $0, for: $1, among: calendars) }.first
    }

    func titleClash(ofAlias name: String, for id: String, among calendars: [EKCalendar]) -> CommandOutput? {
        // A name that came through as it was passed is no alias.
        guard forModel, name != id else { return nil }
        func isTitled(_ title: String) -> (EKCalendar) -> Bool {
            { $0.title.compare(title, options: .caseInsensitive) == .orderedSame }
        }
        // The alias's own calendar: by its ID, or by its title when that is what the alias holds.
        let byTitle = calendars.filter(isTitled(id))
        let own = calendars.first { $0.calendarIdentifier == id } ?? (byTitle.count == 1 ? byTitle[0] : nil)
        let others = calendars.filter { $0 !== own && isTitled(name)($0) }
        guard !others.isEmpty else { return nil }
        let choices = others.map { "\($0.calendarIdentifier) (titled '\($0.title)')" }
        return CommandOutput.error(
            "'\(name)' is an alias for \(id), and also the title of another calendar or list. "
                + "Pass the ID of the one you mean: \(id) (the alias), " + choices.joined(separator: ", ") + ".")
    }

    static func calendar(titled title: String, among calendars: [EKCalendar], isReminderList: Bool) -> CalendarLookup {
        // An empty or ID-shaped value is never a title: `--calendar "$UNSET"` must fail, not find an untitled calendar.
        let titled = calendars.filter {
            !ConfigManager.isLiteralID(title) && $0.title.compare(title, options: .caseInsensitive) == .orderedSame
        }
        switch titled.count {
        case 1: return .success(titled[0])
        case 0: return .failure(isReminderList ? reminderListNotFound(title) : calendarNotFound(title))
        default:
            let choices = titled.map { "\($0.calendarIdentifier) (\($0.source?.title ?? "Unknown"))" }
            let kind = isReminderList ? "reminder lists" : "calendars"
            return .failure(
                CommandOutput.error(
                    "\(titled.count) \(kind) are titled '\(title)'. Pass the ID of the one you mean: "
                        + choices.joined(separator: ", ") + "."))
        }
    }

    private func writableEventCalendar(_ calendarID: String) -> CalendarLookup {
        let calendar: EKCalendar
        switch self.calendar(calendarID, for: .event) {
        case .success(let found): calendar = found
        case .failure(let error): return .failure(error)
        }
        guard calendar.allowedEntityTypes.contains(.event) else {
            return .failure(
                CommandOutput.error(
                    "'\(calendar.title)' is a Reminders list, not an event calendar. "
                        + "Run `ek-cli calendar list` to find an event calendar."))
        }
        guard calendar.allowsContentModifications else {
            return .failure(CommandOutput.error("Calendar '\(calendar.title)' does not allow modifications."))
        }
        return .success(calendar)
    }

    /// With a nil `calendarID`, uses the calendar the user chose for new events in Calendar's settings.
    public func addEvent(
        calendarID: String?,
        title: String,
        startDate: Date,
        endDate: Date,
        location: String?,
        notes: String?,
        allDay: Bool,
        recurrence: RecurrenceSpec = RecurrenceSpec(),
        travelTime: TimeInterval? = nil,
        alarms: [Double]? = nil,
        url: String? = nil,
        availability: AvailabilitySetting? = nil,
        geocodeLocation: Bool,
        stamp: AgentStamp? = nil
    ) -> CommandOutput {
        let calendar: EKCalendar
        if let calendarID = calendarID {
            switch writableEventCalendar(calendarID) {
            case .failure(let error): return error
            case .success(let found): calendar = found
            }
        } else {
            guard let defaultCalendar = eventStore.defaultCalendarForNewEvents else {
                return CommandOutput.error(
                    "No default calendar is set for new events. Pass --calendar, or pick a default "
                        + "in Calendar > Settings > General.")
            }
            guard defaultCalendar.allowsContentModifications else {
                return CommandOutput.error(
                    "The default calendar '\(defaultCalendar.title)' does not allow modifications. "
                        + "Pass --calendar.")
            }
            calendar = defaultCalendar
        }

        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = title
        event.startDate = startDate
        event.endDate = endDate
        event.notes = AgentStamp.notes(new: notes, current: nil, stamp: stamp)
        event.isAllDay = allDay

        if let urlString = url, let urlObj = URL(string: urlString) {
            event.url = urlObj
        }

        if let availability = availability {
            event.availability = availability.ekAvailability
        }

        if let alarms = alarms {
            for offset in alarms {
                event.addAlarm(EKAlarm(relativeOffset: offset))
            }
        }

        if let locationString = location {
            event.location = locationString

            let structuredLocation = resolveLocation(locationString, geocode: geocodeLocation)
            event.structuredLocation = structuredLocation
        }

        // Parsed and validated by the CLI before the permission prompt (see `RecurrenceParsing`).
        if let rule = recurrence.ekRule {
            event.addRecurrenceRule(rule)
        }

        // See `travelTimeKey` for the KVC guard.
        if let tTime = travelTime {
            guard Self.supportsTravelTime(event) else {
                return CommandOutput.error(
                    "Travel time is not supported by EventKit on this version of macOS; omit --travel-time."
                )
            }
            event.setValue(tTime, forKey: Self.travelTimeKey)
        }

        do {
            try eventStore.save(event, span: .thisEvent)
            return CommandOutput.success([
                "status": "success",
                "message": "Event created successfully",
                "event": eventToDict(event),
            ])
        } catch {
            return CommandOutput.error("Failed to create event: \(error.localizedDescription)")
        }
    }

    /// For a preview every check still runs but nothing is removed; the result reports what would be.
    public func deleteEvent(
        eventID: String, occurrence: Date? = nil, span: EventSpan = .this, mode: DeleteMode
    ) -> CommandOutput {
        let addressed: EKEvent
        switch resolveEvent(
            eventID: eventID, occurrence: occurrence, requireOccurrenceForSeries: span != .all)
        {
        case .failure(let error): return Self.stopped(error, mode)
        case .success(let event): addressed = event
        }
        let partOfSeries = addressed.hasRecurrenceRules || addressed.isDetached
        let seriesID = EventIdentifiers.seriesID(addressed.eventIdentifier ?? eventID)

        let target: EKEvent
        switch seriesTarget(for: addressed, span: span, partOfSeries: partOfSeries) {
        case .failure(let error): return Self.stopped(error, mode)
        case .success(let event): target = event
        }

        // The preview and the question are what the user decides by, so both refuse up front; a confirmed delete lets
        // EventKit decide.
        if !mode.isConfirmed, let calendar = target.calendar, !calendar.allowsContentModifications {
            let title = target.title ?? "Untitled"
            return CommandOutput.error(
                "Event '\(title)' is in a read-only calendar ('\(calendar.title)') and can't be deleted.")
        }

        let deleted = eventToDict(target)
        if let result = resultInsteadOfDeleting(
            mode,
            preview: { Self.eventPreview(deleted, span: span, partOfSeries: partOfSeries) },
            prompt: { Self.eventPrompt(target, span: span, partOfSeries: partOfSeries) },
            again: { deleteEvent(eventID: eventID, occurrence: occurrence, span: span, mode: $0) })
        {
            return result
        }

        let message: String
        switch (span, partOfSeries) {
        case (.this, _), (_, false): message = "Event deleted successfully"
        case (.future, true): message = "Event and its later occurrences deleted successfully"
        case (.all, true): message = "All occurrences of the event deleted successfully"
        }

        // A series-wide removal can cascade into a series split off this one earlier; see `Snapshot`.
        let watch = partOfSeries && span != .this
        let windowStart = (target.startDate ?? Date()).addingTimeInterval(-86_400)
        let windowEnd = max(windowStart, Date()).addingTimeInterval(4 * 365 * 86_400)
        let calendarIDs = [target.calendar].compactMap { $0?.calendarIdentifier }
        let before = watch ? snapshot(from: windowStart, to: windowEnd, calendars: calendars(calendarIDs)) : nil

        do {
            try eventStore.remove(target, span: span == .this ? .thisEvent : .futureEvents)
        } catch {
            return CommandOutput.error("Failed to delete event: \(error.localizedDescription)")
        }

        var payload: [String: Any] = [
            "status": "success",
            "message": message,
            "deletedEventID": eventID,
            "span": span.rawValue,
            // Not `event`, for the same reason as `deletedCalendar`.
            "deletedEvent": deleted,
        ]
        if let before = before {
            eventStore.reset()
            let after = snapshot(from: windowStart, to: windowEnd, calendars: calendars(calendarIDs))
            let affected = sideEffects(before: before, after: after, expected: [seriesID])
            if !affected.isEmpty {
                payload["alsoAffected"] = affected
                payload["warnings"] = [Self.sideEffectWarning(affected)].compactMap { $0 }
            }
        }
        return CommandOutput.success(payload)
    }

    /// Said before a delete of more than one occurrence, by the dry run and by the prompt.
    private static let splitOffWarning =
        "EventKit can also remove a series split off from this one earlier; "
        + "the result of the delete then lists it in alsoAffected."

    private static func eventPreview(_ deleted: [String: Any], span: EventSpan, partOfSeries: Bool) -> CommandOutput {
        var preview = dryRunPreview(deleted)
        preview["span"] = span.rawValue
        // `wouldDelete` shows one occurrence; say when more would go.
        switch (span, partOfSeries) {
        case (.all, true):
            preview["warnings"] = ["--span all would delete every occurrence of this series. " + splitOffWarning]
        case (.future, true):
            preview["warnings"] = ["--span future would delete this occurrence and every later one. " + splitOffWarning]
        default: break
        }
        return CommandOutput.success(preview)
    }

    /// `event` is the one `seriesTarget` gives: for the whole series its first occurrence, and labelled so.
    private static func eventPrompt(_ event: EKEvent, span: EventSpan, partOfSeries: Bool) -> String {
        var details: [(label: String, value: String)] = []
        if let start = event.startDate {
            let when = DeleteGuard.when(
                start: start, end: event.endDate ?? start, allDay: event.isAllDay, timeZone: .current, locale: .current)
            details.append((partOfSeries && span == .all ? "First" : "When", when))
        }
        if let calendar = event.calendar {
            details.append(("Calendar", "\(calendar.title) (\(calendar.source?.title ?? "Unknown"))"))
        }
        if partOfSeries {
            let scope =
                switch span {
                case .this: "only this occurrence"
                case .future: "this occurrence and every later one"
                case .all: "every occurrence"
                }
            details.append(("Scope", scope))
        }
        return DeleteGuard.prompt(
            .event, title: event.title ?? "Untitled", details: details,
            warning: partOfSeries && span != .this ? splitOffWarning : nil)
    }

    // MARK: - Reminder Operations

    public func listReminders(
        listID: String, completed: ReminderCompletion, search: String? = nil
    ) -> CommandOutput {
        let calendar: EKCalendar
        switch self.calendar(listID, for: .reminder) {
        case .success(let found): calendar = found
        case .failure(let error): return error
        }

        // Picked by the predicate, not filtered after the fetch: the default never loads years of completed reminders.
        let predicate =
            switch completed {
            case .open:
                eventStore.predicateForIncompleteReminders(
                    withDueDateStarting: nil, ending: nil, calendars: [calendar])
            case .completed:
                eventStore.predicateForCompletedReminders(
                    withCompletionDateStarting: nil, ending: nil, calendars: [calendar])
            case .all:
                eventStore.predicateForReminders(in: [calendar])
            }

        var reminders: [EKReminder] = []
        let semaphore = DispatchSemaphore(value: 0)

        eventStore.fetchReminders(matching: predicate) { fetchedReminders in
            if let fetchedReminders = fetchedReminders {
                reminders = fetchedReminders
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: Self.answerDeadline()) == .success else {
            return CommandOutput.error("Reminders did not answer in time. Try again.")
        }

        reminders = reminders.filter { reminder in
            EventFilter.matchesSearch(search, in: searchFields(of: reminder))
        }

        let reminderDicts = reminders.map { reminderToDict($0) }

        return CommandOutput.success(["reminders": reminderDicts, "count": reminderDicts.count])
    }

    public func showReminder(reminderID: String) -> CommandOutput {
        guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
        else {
            return CommandOutput.error("Reminder not found with ID: \(reminderID)")
        }

        return CommandOutput.success(["reminder": reminderToDict(reminder)])
    }

    public func addReminder(
        listID: String,
        title: String,
        dueDate: Date?,
        priority: Int,
        notes: String?,
        stamp: AgentStamp? = nil
    ) -> CommandOutput {
        let calendar: EKCalendar
        switch self.calendar(listID, for: .reminder) {
        case .success(let found): calendar = found
        case .failure(let error): return error
        }

        guard calendar.allowsContentModifications else {
            return CommandOutput.error(
                "Reminder list '\(calendar.title)' does not allow modifications.")
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        reminder.title = title
        reminder.priority = priority
        reminder.notes = AgentStamp.notes(new: notes, current: nil, stamp: stamp)

        if let dueDate = dueDate {
            var dueComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: dueDate
            )
            // Stored zoned: floating dueDateComponents (timeZone == nil) are rendered shifted by the host's UTC offset
            // on iCloud Web, while native EventKit clients treat them as local time.
            dueComponents.timeZone = TimeZone.current
            reminder.dueDateComponents = dueComponents
        }

        do {
            try eventStore.save(reminder, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Reminder created successfully",
                "reminder": reminderToDict(reminder),
            ])
        } catch {
            return CommandOutput.error("Failed to create reminder: \(error.localizedDescription)")
        }
    }

    public func updateReminder(
        reminderID: String,
        title: String?,
        dueDate: Date?,
        priority: Int?,
        notes: String?,
        completed: Bool?,
        stamp: AgentStamp? = nil
    ) -> CommandOutput {
        guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
        else {
            return CommandOutput.error("Reminder not found with ID: \(reminderID)")
        }

        if let title = title { reminder.title = title }
        if let notes = AgentStamp.notes(new: notes, current: reminder.notes, stamp: stamp) {
            reminder.notes = notes
        }
        if let priority = priority { reminder.priority = priority }
        if let completed = completed {
            reminder.isCompleted = completed
            reminder.completionDate = completed ? Date() : nil
        }
        if let dueDate = dueDate {
            var dueComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: dueDate
            )
            // The due date is stored zoned, not floating (see addReminder).
            dueComponents.timeZone = TimeZone.current
            reminder.dueDateComponents = dueComponents
        }

        do {
            try eventStore.save(reminder, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Reminder updated successfully",
                "reminder": reminderToDict(reminder),
            ])
        } catch {
            return CommandOutput.error("Failed to update reminder: \(error.localizedDescription)")
        }
    }

    public func completeReminder(reminderID: String) -> CommandOutput {
        guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
        else {
            return CommandOutput.error("Reminder not found with ID: \(reminderID)")
        }

        reminder.isCompleted = true
        reminder.completionDate = Date()

        do {
            try eventStore.save(reminder, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Reminder marked as completed",
                "reminder": reminderToDict(reminder),
            ])
        } catch {
            return CommandOutput.error("Failed to complete reminder: \(error.localizedDescription)")
        }
    }

    public func deleteReminder(reminderID: String, mode: DeleteMode) -> CommandOutput {
        guard let reminder = eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder
        else {
            return Self.stopped(CommandOutput.error("Reminder not found with ID: \(reminderID)"), mode)
        }

        // Refused up front for the same reason as in `deleteEvent`.
        if !mode.isConfirmed, let list = reminder.calendar, !list.allowsContentModifications {
            let title = reminder.title ?? "Untitled"
            return CommandOutput.error(
                "Reminder '\(title)' is in a read-only list ('\(list.title)') and can't be deleted.")
        }

        let deleted = reminderToDict(reminder)
        if let result = resultInsteadOfDeleting(
            mode,
            preview: { CommandOutput.success(Self.dryRunPreview(deleted)) },
            prompt: { Self.reminderPrompt(reminder) },
            again: { deleteReminder(reminderID: reminderID, mode: $0) })
        {
            return result
        }

        do {
            try eventStore.remove(reminder, commit: true)
            return CommandOutput.success([
                "status": "success",
                "message": "Reminder deleted successfully",
                "deletedReminderID": reminderID,
                // Not `reminder`, for the same reason as `deletedCalendar`.
                "deletedReminder": deleted,
            ])
        } catch {
            return CommandOutput.error("Failed to delete reminder: \(error.localizedDescription)")
        }
    }

    private static func reminderPrompt(_ reminder: EKReminder) -> String {
        var details: [(label: String, value: String)] = []
        if let components = reminder.dueDateComponents, let due = Calendar.current.date(from: components) {
            // A reminder can be due on a day without a time.
            let when = DeleteGuard.when(
                start: due, end: due, allDay: components.hour == nil, timeZone: .current, locale: .current)
            details.append(("Due", when))
        }
        if let list = reminder.calendar { details.append(("List", list.title)) }
        return DeleteGuard.prompt(.reminder, title: reminder.title ?? "Untitled", details: details)
    }

    // MARK: - Helper Methods

    /// Every delete calls this right before it removes anything, and goes on only when it returns nil: after `--yes`,
    /// or after a yes to a prompt that still describes the item. Anything else is the result to end with.
    ///
    /// After a yes, `again` runs the whole delete a second time on a store read afresh. The question can stay open for
    /// long, and the item may have been changed or removed on another device meanwhile.
    private func resultInsteadOfDeleting(
        _ mode: DeleteMode, preview: () -> CommandOutput, prompt: () -> String, again: (DeleteMode) -> CommandOutput
    ) -> CommandOutput? {
        switch mode {
        case .preview: return preview()
        case .ask(let ask):
            let shown = prompt()
            guard ask(shown) else { return CommandOutput.error("Cancelled: nothing was deleted.") }
            // Invalidates every object fetched so far: only `again`, which fetches its own, may run after it.
            eventStore.reset()
            return again(.confirmed(shown: shown))
        case .confirmed(let shown):
            guard let shown, shown != prompt() else { return nil }
            return CommandOutput.error(
                "Nothing was deleted: the item changed while the question was open. Run the command again.")
        }
    }

    /// The error of a delete that finds its item gone. After a yes it also says that nothing was deleted: the item was
    /// there when the question was asked.
    private static func stopped(_ error: CommandOutput, _ mode: DeleteMode) -> CommandOutput {
        guard case .confirmed(.some) = mode, let reason = error.toDictionary()["error"] as? String else {
            return error
        }
        return CommandOutput.error("Nothing was deleted. \(reason)")
    }

    private static func dryRunPreview(_ wouldDelete: [String: Any]) -> [String: Any] {
        [
            "status": "success",
            "dryRun": true,
            "message": "Dry run: nothing was deleted.",
            "wouldDelete": wouldDelete,
        ]
    }

    /// Only consults a store whose permission was granted: asking a store we can't read just logs noise.
    private func defaultCalendarID(forReminders: Bool) -> String? {
        if forReminders {
            return reminderAccessGranted
                ? eventStore.defaultCalendarForNewReminders()?.calendarIdentifier : nil
        }
        return calendarAccessGranted
            ? eventStore.defaultCalendarForNewEvents?.calendarIdentifier : nil
    }

    /// `resolve` performs the network lookup; it is never called when `geocode` is false.
    static func structuredLocation(
        for address: String, geocode: Bool, resolve: (String) -> CLLocation?
    ) -> EKStructuredLocation {
        let structured = EKStructuredLocation(title: address)
        if geocode, let location = resolve(address) {
            structured.geoLocation = location
            structured.radius = 0
        }
        return structured
    }

    /// Geocodes with CLGeocoder (a network call to Apple) only with `--geocode`.
    private func resolveLocation(_ address: String, geocode: Bool) -> EKStructuredLocation {
        Self.structuredLocation(for: address, geocode: geocode) { address in
            let group = DispatchGroup()
            group.enter()
            var result: CLLocation?

            let geocoder = CLGeocoder()
            geocoder.geocodeAddressString(address) { placemarks, error in
                result = placemarks?.first?.location
                group.leave()
            }

            let timeout = Date(timeIntervalSinceNow: 5.0)
            while group.wait(timeout: .now()) == .timedOut {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
                if Date() > timeout { break }
            }
            return result
        }
    }

    /// A moment as the output shows it: in `timeFormat` for a script.
    ///
    /// `forModel` it is local time without an offset, to the minute: `2026-03-09T16:00`. A model pays for every digit,
    /// dates were a third of a listing, and every date option reads this form back as the same moment. Seconds stay
    /// when they aren't zero, so two moments never get one text.
    ///
    /// Where the short form would read back as another moment it is not used: in the hour the clocks repeat in autumn
    /// only the offset says which of the two it is.
    func dateText(_ date: Date) -> String {
        let whole = localDateFormatter.string(from: date)
        guard forModel else { return whole }
        // Both time formats begin with the date and the time to the second.
        var text = String(whole.prefix(19))
        if text.hasSuffix(":00") { text.removeLast(3) }
        // To the second: neither form shows a part of one.
        guard let read = DateParsing.parse(text), abs(read.timeIntervalSince(date)) < 1 else { return whole }
        return text
    }

    /// The end of a searched range as the output shows it. `forModel` a range that ends where a day starts is shown by
    /// its last day, `2026-03-31`, the form `to` takes for it: the moment, the start of April 1, was read as a search
    /// that went through April 1.
    ///
    /// Not for a range with nothing in it: its last day would be before `start`.
    func rangeEndText(_ end: Date, from start: Date) -> String {
        guard forModel, end > start, Calendar.current.startOfDay(for: end) == end else { return dateText(end) }
        // The second before the end is on the last day, and every form of a moment begins with its day.
        return String(dateText(end - 1).prefix(10))
    }

    /// The link `--url` leaves an event with: none for an empty string, `current` for text that is no URL.
    static func link(from text: String, keeping current: URL?) -> URL? {
        text.isEmpty ? nil : URL(string: text) ?? current
    }

    /// For all timestamp output (see `dateText`): ISO 8601 in the user's local timezone. Built once per manager, not
    /// per item: DateFormatter construction is expensive and `listEvents` renders two timestamps for every event.
    private lazy var localDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        // POSIX locale forces `HH` to mean 24-hour, regardless of the user's "Use 24-hour time" system preference
        // (Apple QA1480). Without it, PM times render as 12-hour with no AM/PM marker on locales like en_GB: 16:00
        // becomes "4:00" (ekctl issue #8).
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = timeFormat.dateFormatPattern
        formatter.timeZone = TimeZone.current
        return formatter
    }()

    /// The day a date of an all-day event is on. A floating all-day slot is its day's midnight in UTC, still the
    /// evening before west of Greenwich: read in local time it would name the day before, and so another occurrence.
    static func day(ofAllDay date: Date, in zone: TimeZone = .current) -> String {
        let isMidnightInUTC = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) == 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = isMidnightInUTC ? TimeZone(secondsFromGMT: 0) ?? zone : zone
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// The undocumented EventKit property backing an event's travel time; with no public API, reads and writes go
    /// through KVC. `responds(to:)` guards every access: KVC on an undefined key raises `NSUnknownKeyException`, an
    /// Objective-C exception Swift cannot catch, so an unguarded call would crash the CLI if Apple drops the property.
    private static let travelTimeKey = "travelTime"

    static func supportsTravelTime(_ event: EKEvent) -> Bool {
        event.responds(to: Selector((travelTimeKey)))
    }

    /// The event's travel time in whole minutes, like `--travel-time`, or nil when unset or unsupported on this OS.
    static func travelTimeMinutes(of event: EKEvent) -> Int? {
        guard supportsTravelTime(event),
            let seconds = event.value(forKey: travelTimeKey) as? Double,
            seconds > 0
        else { return nil }
        return Int((seconds / 60).rounded())
    }

    /// Renders alarms in the same units the `--alarms` flag accepts, so output round-trips back into input: a relative
    /// alarm 10 minutes *before* the start reads `minutesBeforeStart: 10`, matching `--alarms "10"`, and one 15 minutes
    /// *after* reads `-15`, matching `--alarms "+15"`.
    ///
    /// Exposed for tests; `formatter` renders absolute alarm dates so this stays free of the manager's instance state.
    public static func alarmDicts(
        _ alarms: [EKAlarm]?,
        formatter: (Date) -> String
    ) -> [[String: Any]] {
        guard let alarms = alarms else { return [] }
        return alarms.map { alarm in
            if let absoluteDate = alarm.absoluteDate {
                return ["type": "absolute", "date": formatter(absoluteDate)]
            }
            // EventKit stores "before start" as negative seconds, the flag takes it as positive, so the sign flips.
            let minutes = Int((-alarm.relativeOffset / 60).rounded())
            return ["type": "relative", "minutesBeforeStart": minutes]
        }
    }

    /// The address in a participant's `mailto:` URL, or nil for any other scheme. Servers write the scheme in any
    /// letter case, and only the scheme is removed: the address is returned as the URL has it.
    static func emailAddress(fromParticipantURL url: URL) -> String? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        return String(url.absoluteString.dropFirst("mailto:".count))
    }

    /// Location, notes, URL, people, alarms and recurrence rules appear only when `include` names them, so personal
    /// details stay out of output nobody asked for. Details left out are not built at all.
    ///
    /// `fields` cuts the basic fields down before the details are added, so it never drops a requested detail.
    ///
    /// `inListing` is for one record of many, which matters to `forModel` only.
    func eventToDict(_ event: EKEvent, inListing: Bool = false) -> [String: Any] {
        let calendar = event.calendar

        var dict: [String: Any] = [
            "id": event.eventIdentifier ?? "",
            "title": event.title ?? "",
            "calendar": [
                "id": calendar?.calendarIdentifier ?? "",
                "title": calendar?.title ?? "",
                "calendarType": calendar.map { Self.calendarTypeString($0.type) } ?? "",
                "source": calendar.map { $0.source?.title ?? "Unknown" } ?? "",
            ],
            "allDay": event.isAllDay,
        ]

        // `forModel` an all-day event has days, not moments, and ends on its last: midnight and 23:59:59 said no more.
        let asDays = forModel && event.isAllDay
        func text(_ date: Date) -> String { asDays ? Self.day(ofAllDay: date) : dateText(date) }

        if let startDate = event.startDate {
            dict["startDate"] = text(startDate)
            // Of the start, in words: a reader that works the day out from the date gets it wrong.
            dict["weekday"] = Weekdays.name(of: startDate)
        }
        if let endDate = event.endDate {
            dict["endDate"] = text(endDate)
        }
        dict["hasRecurrenceRules"] = event.hasRecurrenceRules
        // Every occurrence of a series shares `id`, so this tells them apart, and is what `--occurrence` takes back.
        if let occurrenceDate = event.occurrenceDate {
            dict["occurrenceDate"] = text(occurrenceDate)
        } else {
            dict["occurrenceDate"] = NSNull()
        }
        dict["isDetached"] = event.isDetached

        dict["availability"] = Self.availabilityString(event.availability)

        // Read once: `myStatus` and the `attendees` detail both need it.
        let attendees = (readsAttendees ? event.attendees : nil) ?? []
        if let me = attendees.first(where: { $0.isCurrentUser }) {
            dict["myStatus"] = participantStatusString(me.participantStatus)
        } else {
            dict["myStatus"] = NSNull()
        }

        if let fields { dict = fields.narrow(dict) }
        if forModel { dict = lighter(dict, nameOf: "calendar") }

        // Details only from here on: a basic field set below would escape `fields`.
        if include.contains(.location) {
            if let location = event.location, !location.isEmpty {
                dict["location"] = location
            } else {
                dict["location"] = NSNull()
            }
            if let travelTimeMinutes = Self.travelTimeMinutes(of: event) {
                dict["travelTimeMinutes"] = travelTimeMinutes
            } else {
                dict["travelTimeMinutes"] = NSNull()
            }
        }
        if include.contains(.notes) {
            if let notes = event.notes, !notes.isEmpty {
                dict["notes"] = notes
            } else {
                dict["notes"] = NSNull()
            }
        }
        if include.contains(.url), let url = event.url {
            dict["url"] = url.absoluteString
        }

        if include.contains(.alarms) {
            dict["hasAlarms"] = event.hasAlarms
            dict["alarms"] = Self.alarmDicts(event.alarms) { dateText($0) }
        }
        if include.contains(.recurrence) {
            dict["recurrenceRules"] = (event.recurrenceRules ?? []).map {
                RecurrenceSpec($0).outputDict { dateText($0) }
            }
        }
        if include.contains(.attendees) {
            let entries = attendees.map { participant -> [String: Any] in
                var entry: [String: Any] = [
                    "name": participant.name ?? "",
                    "status": participantStatusString(participant.participantStatus),
                    "role": participantRoleString(participant.participantRole),
                    "isCurrentUser": participant.isCurrentUser,
                ]
                if let email = Self.emailAddress(fromParticipantURL: participant.url) {
                    entry["email"] = email
                }
                return entry
            }
            dict["attendees"] = attendeeRecords(entries, inListing: inListing)
        }

        // Provenance: `calendarType`/`source` (above), `organizer` and `myStatus` tell the user's own entries from
        // invitations and subscribed feeds. Hints only: an organizer's name is as sender-controlled as the title.
        if include.contains(.organizer) {
            if let organizer = event.organizer {
                var entry: [String: Any] = [
                    "name": organizer.name ?? "",
                    "isCurrentUser": organizer.isCurrentUser,
                ]
                if let email = Self.emailAddress(fromParticipantURL: organizer.url) {
                    entry["email"] = email
                }
                dict["organizer"] = entry
            } else {
                dict["organizer"] = NSNull()
            }
        }

        return dict
    }

    /// For `calendar update` and `calendar delete`, which take no title: a slip renames or deletes a whole calendar.
    private static func calendarNotFound(id: String) -> CommandOutput {
        CommandOutput.error(
            "No calendar has the ID or alias '\(id)'. This command takes no title: "
                + "run `ek-cli calendar list` to find the ID.")
    }

    /// Says where the calendars are: a reader that guessed a name sees the ones there are.
    private static func calendarNotFound(_ name: String) -> CommandOutput {
        CommandOutput.error(
            "No calendar has the ID, alias or title '\(name)'. Run `ek-cli calendar list` to see the calendars.")
    }

    private static func reminderListNotFound(_ name: String) -> CommandOutput {
        CommandOutput.error(
            "No reminder list has the ID, alias or title '\(name)'. "
                + "Run `ek-cli calendar list --type reminder` to see the lists.")
    }

    /// The attendees of a record as its reader gets them: whole, or `forModel` in a listing who each is and whether
    /// they are coming (see `init`). The address stands in for a missing name, or nobody could tell who it is.
    func attendeeRecords(_ attendees: [[String: Any]], inListing: Bool) -> [[String: Any]] {
        guard forModel, inListing else { return attendees }
        return attendees.map { attendee in
            let name = (attendee["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var brief: [String: Any] = ["name": name ?? attendee["email"] ?? "", "status": attendee["status"] ?? ""]
            // Only on the user's own entry, so "who else is coming?" can leave it out.
            if attendee["isCurrentUser"] as? Bool == true { brief["isCurrentUser"] = true }
            return brief
        }
    }

    /// The basic fields of a record as `forModel` has them (see `init`): the calendar or list at `key` is its title, an
    /// `occurrenceDate` that repeats `startDate` is gone, and so are a flag that is false and an `availability` of
    /// busy: what holds for most records goes without saying. A caller that named a flag, `availability` or a part of
    /// the calendar in `fields` keeps what it named.
    func lighter(_ record: [String: Any], nameOf key: String) -> [String: Any] {
        let named = fields?.names ?? []
        // Only a real false: a priority of 0 is a value.
        var record = record.filter { $0.value as? Bool != false || named.contains($0.key) }
        let namesAPart = fields?.names.contains { $0.hasPrefix("\(key).") } ?? false
        if !namesAPart, let title = (record[key] as? [String: Any])?["title"] { record[key] = title }
        if let occurrence = record["occurrenceDate"] as? String, occurrence == record["startDate"] as? String {
            record["occurrenceDate"] = nil
        }
        if !named.contains("availability"), record["availability"] as? String == "busy" {
            record["availability"] = nil
        }
        return record
    }

    /// Other people's names aren't read unless the record needs them.
    var readsAttendees: Bool {
        shows("myStatus") || include.contains(.attendees)
    }

    /// `include` and `fields` work as for an event, but only the notes and URL details apply.
    func reminderToDict(_ reminder: EKReminder) -> [String: Any] {
        var dict: [String: Any] = [
            "id": reminder.calendarItemIdentifier,
            "title": reminder.title ?? "",
            "list": [
                "id": reminder.calendar?.calendarIdentifier ?? "",
                "title": reminder.calendar?.title ?? "",
            ],
            "completed": reminder.isCompleted,
            "priority": reminder.priority,
        ]

        if let dueDateComponents = reminder.dueDateComponents,
            let dueDate = Calendar.current.date(from: dueDateComponents)
        {
            dict["dueDate"] = dateText(dueDate)
        } else {
            dict["dueDate"] = NSNull()
        }

        if let completionDate = reminder.completionDate {
            dict["completionDate"] = dateText(completionDate)
        }

        if let fields { dict = fields.narrow(dict) }
        if forModel { dict = lighter(dict, nameOf: "list") }

        if include.contains(.notes) {
            if let notes = reminder.notes, !notes.isEmpty {
                dict["notes"] = notes
            } else {
                dict["notes"] = NSNull()
            }
        }

        if include.contains(.url), let url = reminder.url {
            dict["url"] = url.absoluteString
        }

        return dict
    }
}

// MARK: - AvailabilitySetting → EventKit

extension AvailabilitySetting {
    /// Lives here, not in Filters.swift, so the CLI-string enum stays EventKit-free.
    public var ekAvailability: EKEventAvailability {
        switch self {
        case .busy: return .busy
        case .free: return .free
        case .tentative: return .tentative
        case .unavailable: return .unavailable
        }
    }
}

// MARK: - RecurrenceSpec ↔ EventKit

extension RecurrenceSpec {
    /// Reads an existing rule into the CLI's terms, so an update can change one part and rebuild the rest unchanged.
    init(_ rule: EKRecurrenceRule) {
        self.init()
        switch rule.frequency {
        case .daily: frequency = .some(.daily)
        case .weekly: frequency = .some(.weekly)
        case .monthly: frequency = .some(.monthly)
        case .yearly: frequency = .some(.yearly)
        @unknown default: frequency = nil
        }
        interval = rule.interval
        if let end = rule.recurrenceEnd {
            if let date = end.endDate {
                self.end = .date(date)
            } else {
                self.end = .count(end.occurrenceCount)
            }
        } else {
            self.end = .never
        }
        daysOfTheWeek = rule.daysOfTheWeek?.map {
            RecurrenceDay(weekday: $0.dayOfTheWeek.rawValue, week: $0.weekNumber)
        }
        monthsOfTheYear = rule.monthsOfTheYear?.map(\.intValue)
        daysOfTheMonth = rule.daysOfTheMonth?.map(\.intValue)
        weeksOfTheYear = rule.weeksOfTheYear?.map(\.intValue)
        daysOfTheYear = rule.daysOfTheYear?.map(\.intValue)
        setPositions = rule.setPositions?.map(\.intValue)
    }

    /// The EventKit rule this spec describes, or nil when it names no frequency or removes the recurrence.
    var ekRule: EKRecurrenceRule? {
        guard case .some(.some(let frequency)) = frequency else { return nil }
        let ekFrequency: EKRecurrenceFrequency
        switch frequency {
        case .daily: ekFrequency = .daily
        case .weekly: ekFrequency = .weekly
        case .monthly: ekFrequency = .monthly
        case .yearly: ekFrequency = .yearly
        }
        let ekEnd: EKRecurrenceEnd?
        switch end {
        case .count(let count): ekEnd = EKRecurrenceEnd(occurrenceCount: count)
        case .date(let date): ekEnd = EKRecurrenceEnd(end: date)
        case .never, nil: ekEnd = nil
        }
        func numbers(_ values: [Int]?) -> [NSNumber]? { values.map { $0.map(NSNumber.init(value:)) } }
        return EKRecurrenceRule(
            recurrenceWith: ekFrequency,
            interval: interval ?? 1,
            daysOfTheWeek: daysOfTheWeek?.compactMap { day in
                guard let weekday = EKWeekday(rawValue: day.weekday) else { return nil }
                return day.week == 0
                    ? EKRecurrenceDayOfWeek(weekday)
                    : EKRecurrenceDayOfWeek(weekday, weekNumber: day.week)
            },
            daysOfTheMonth: numbers(daysOfTheMonth),
            monthsOfTheYear: numbers(monthsOfTheYear),
            weeksOfTheYear: numbers(weeksOfTheYear),
            daysOfTheYear: numbers(daysOfTheYear),
            setPositions: numbers(setPositions),
            end: ekEnd
        )
    }

    /// In the flags' vocabulary, so a rule read from one event can be handed back to `--recurrence-*` on another.
    func outputDict(formatDate: (Date) -> String) -> [String: Any] {
        var dict: [String: Any] = [:]
        if case .some(.some(let frequency)) = frequency { dict["frequency"] = frequency.rawValue }
        dict["interval"] = interval ?? 1
        func list<T>(_ values: [T]?) -> Any { values.map { $0 as Any } ?? NSNull() }
        dict["daysOfTheWeek"] = list(daysOfTheWeek?.map(\.formatted))
        dict["monthsOfTheYear"] = list(monthsOfTheYear)
        dict["daysOfTheMonth"] = list(daysOfTheMonth)
        dict["weeksOfTheYear"] = list(weeksOfTheYear)
        dict["daysOfTheYear"] = list(daysOfTheYear)
        dict["setPositions"] = list(setPositions)
        switch end {
        case .count(let count):
            dict["endCount"] = count
            dict["endDate"] = NSNull()
        case .date(let date):
            dict["endCount"] = NSNull()
            dict["endDate"] = formatDate(date)
        case .never, nil:
            dict["endCount"] = NSNull()
            dict["endDate"] = NSNull()
        }
        return dict
    }
}

// MARK: - EKParticipant Helpers

private func participantStatusString(_ status: EKParticipantStatus) -> String {
    switch status {
    case .accepted: return "accepted"
    case .declined: return "declined"
    case .tentative: return "tentative"
    case .pending: return "pending"
    case .delegated: return "delegated"
    case .completed: return "completed"
    case .inProcess: return "inProcess"
    default: return "unknown"
    }
}

private func participantRoleString(_ role: EKParticipantRole) -> String {
    switch role {
    case .required: return "required"
    case .optional: return "optional"
    case .chair: return "chair"
    case .nonParticipant: return "nonParticipant"
    default: return "unknown"
    }
}

// MARK: - CGColor Extension for Hex String

extension CGColor {
    public var hexString: String {
        guard let components = components, components.count >= 3 else {
            return "#000000"
        }

        let r = Int(components[0] * 255)
        let g = Int(components[1] * 255)
        let b = Int(components[2] * 255)

        return String(format: "#%02X%02X%02X", r, g, b)
    }

    public static func fromHex(_ hex: String) -> CGColor? {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0

        guard Scanner(string: hexSanitized).scanHexInt64(&rgb) else { return nil }

        let r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(rgb & 0x0000FF) / 255.0

        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}
