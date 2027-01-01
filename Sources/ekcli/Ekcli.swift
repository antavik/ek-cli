import ArgumentParser
import EventKit
import Foundation
import ekcliCore

// MARK: - Shared Option Parsing

private func parseDateOption(_ value: String, flag: String, format: OutputFormat) throws -> Date {
    guard let date = DateParsing.parse(value) else { throw invalidDate(value, flag: flag, format: format) }
    return date
}

/// Parses `--to`, the end of a range: a day without a time includes that whole day (`DateParsing.parseRangeEnd`).
private func parseRangeEndOption(_ value: String, format: OutputFormat) throws -> DateParsing.RangeEnd {
    guard let end = DateParsing.parseRangeEnd(value) else { throw invalidDate(value, flag: "--to", format: format) }
    return end
}

private func invalidDate(_ value: String, flag: String, format: OutputFormat) -> Error {
    // Echo what was rejected: a script that built the value from a variable can't otherwise tell what reached the
    // flag. A bare number is turned away on purpose, so explain that here and not only in the README.
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    let hint =
        !trimmed.isEmpty && trimmed.allSatisfy(\.isNumber)
        ? " A bare number is ambiguous — write a time as 9am or 09:00, "
            + "or a date as 2026-02-09."
        : ""
    return failure(
        "Invalid \(flag) date format. Got \"\(value)\".\(hint) "
            + "Use \(DateParsing.acceptedFormats).",
        format: format)
}

/// For the model, fails the command when a name resolved as an alias is also the title of another calendar: see
/// `EventKitManager.titleClash`. Called once access is granted, since it takes the calendars to tell.
private func rejectTitleClash(
    of names: [String], resolvedTo ids: [String], in scope: AccessScope = .events, _ manager: EventKitManager,
    format: OutputFormat
) throws {
    if let refusal = manager.titleClash(ofAliases: names, for: ids, in: scope) {
        try emit(refusal, format: format)
    }
}

private func rejectTitleClash(
    of name: String?, resolvedTo id: String?, in scope: AccessScope = .events, _ manager: EventKitManager,
    format: OutputFormat
) throws {
    guard let name, let id else { return }
    try rejectTitleClash(of: [name], resolvedTo: [id], in: scope, manager, format: format)
}

/// Prints a command's result and fails the command if it's an error, so the exit code agrees with its `status`.
private func emit(_ result: CommandOutput, format: OutputFormat) throws {
    result.write(format)
    if result.isError { throw ExitCode.failure }
}

/// Prints `message` as the error payload and returns the failure to throw: `throw failure(...)` keeps the exit visible.
func failure(_ message: String, format: OutputFormat) -> ExitCode {
    CommandOutput.error(message).write(format)
    return .failure
}

/// Any invalid entry of an alarm list fails the command.
private func parseAlarmsOption(_ value: String?, flag: String, format: OutputFormat) throws -> [Double]? {
    do {
        return try AlarmParsing.parse(value)
    } catch {
        throw failure("Invalid \(flag) value. \(error)", format: format)
    }
}

/// `--travel-time` in whole minutes, as seconds for EventKit. A bad value fails the command instead of being dropped.
private func parseTravelTimeOption(_ value: String?, format: OutputFormat) throws -> TimeInterval? {
    guard let value = value else { return nil }
    guard let minutes = Int(value.trimmingCharacters(in: .whitespaces)), (0...1440).contains(minutes) else {
        throw failure(
            "Invalid --travel-time value. Got \"\(value)\". Use whole minutes from 0 to 1440, e.g. 30.",
            format: format)
    }
    return TimeInterval(minutes * 60)
}

/// `--color`, checked before any write: ignoring a bad value would report success for a calendar in the default colour.
private func parseColorOption(_ value: String?, format: OutputFormat) throws -> String? {
    guard let value = value else { return nil }
    let hex = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
    guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else {
        throw failure("Invalid --color value. Got \"\(value)\". Use a hex colour such as #FF5500.", format: format)
    }
    return value
}

/// Resolves an optional `--calendar`: omitted means every event calendar (nil). Given but naming nothing, such as
/// an unset shell variable, it is an error rather than a widening to every calendar.
private func parseCalendarSelection(_ value: String?, format: OutputFormat) throws -> [String]? {
    guard let value = value else { return nil }
    // A blank entry in a list ("work,$UNSET") stays as an unfindable ID so it fails loudly; see `resolveCalendarIDs`.
    let ids: [String]
    do {
        ids = try ConfigManager.resolveCalendarIDs(value)
    } catch {
        throw failure(error.localizedDescription, format: format)
    }
    guard !ids.isEmpty else {
        throw failure(
            "--calendar was given but names no calendar. Omit it to use every calendar, "
                + "or pass an ID, alias or title.",
            format: format)
    }
    return ids
}

/// The ID a calendar or list argument stands for when it is an alias, and the argument itself otherwise. Fails the
/// command when the aliases can't be read; see `ConfigManager.resolveAlias`.
private func resolveAliasOption(_ value: String, format: OutputFormat) throws -> String {
    do {
        return try ConfigManager.resolveAlias(value)
    } catch {
        throw failure(error.localizedDescription, format: format)
    }
}

struct RecurrenceOptions: ParsableArguments {
    @Option(
        name: .long,
        help: "Recurrence frequency (\(RecurrenceParsing.frequencyValues)). On update, 'none' removes the recurrence.")
    var recurrenceFrequency: String?

    @Option(name: .long, help: "Recurrence interval, e.g. 2 for every other week (default: 1).")
    var recurrenceInterval: String?

    @Option(name: .long, help: "End the recurrence after this many occurrences.")
    var recurrenceEndCount: String?

    @Option(
        name: .long,
        help:
            "End the recurrence on this date, in \(DateParsing.acceptedFormats). On update, 'none' makes it open-ended."
    )
    var recurrenceEndDate: String?

    // `.unconditional` on the lists that take negative values: without it `-1fri` looks like a flag and has to be
    // written `--recurrence-days=-1fri`.
    @Option(
        name: .long, parsing: .unconditional,
        help: "Days of week (e.g., 'mon,tue', '1mon' for 1st Monday, '-1fri' for last Friday).")
    var recurrenceDays: String?

    @Option(name: .long, help: "Months of the year (comma-separated: 1-12 or jan,feb...).")
    var recurrenceMonths: String?

    @Option(name: .long, parsing: .unconditional, help: "Days of the month (comma-separated: 1-31 or -1 for last).")
    var recurrenceDaysOfMonth: String?

    @Option(name: .long, parsing: .unconditional, help: "Weeks of the year (comma-separated: 1-53 or -1 for last).")
    var recurrenceWeeksOfYear: String?

    @Option(name: .long, parsing: .unconditional, help: "Days of the year (comma-separated: 1-366 or -1 for last).")
    var recurrenceDaysOfYear: String?

    @Option(
        name: .long, parsing: .unconditional, help: "Set positions (comma-separated: 1 for 1st, -1 for last, etc.).")
    var recurrenceSetPositions: String?

    /// Bad input prints the error and fails the command before the permission prompt, as for dates.
    func spec(forUpdate: Bool, format: OutputFormat) throws -> RecurrenceSpec {
        func fail(_ message: String) -> Error {
            failure(message, format: format)
        }
        // An empty value is the flag left unset: scripts pass "$VAR" whether or not it's set.
        func given(_ value: String?) -> String? {
            guard let value = value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return value
        }
        var endDate: Date?
        var clearEndDate = false
        if let value = given(recurrenceEndDate) {
            if forUpdate && value.trimmingCharacters(in: .whitespaces).lowercased() == "none" {
                clearEndDate = true
            } else {
                endDate = try parseDateOption(value, flag: "--recurrence-end-date", format: format)
                // EventKit ends a series at an instant, so a bare date (local midnight) would leave that day's
                // occurrence out. "Ends on 1 December" includes 1 December, as in Calendar.
                if let date = endDate, Calendar.current.startOfDay(for: date) == date {
                    endDate = Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: date)
                }
            }
        }
        let spec: RecurrenceSpec
        do {
            spec = try RecurrenceParsing.parse(
                frequency: given(recurrenceFrequency),
                interval: given(recurrenceInterval),
                endCount: given(recurrenceEndCount),
                endDate: endDate,
                clearEndDate: clearEndDate,
                days: given(recurrenceDays),
                months: given(recurrenceMonths),
                daysOfMonth: given(recurrenceDaysOfMonth),
                weeksOfYear: given(recurrenceWeeksOfYear),
                daysOfYear: given(recurrenceDaysOfYear),
                setPositions: given(recurrenceSetPositions),
                allowNone: forUpdate)
        } catch {
            throw fail("\(error)")
        }
        // A new event has no rule for these to modify, so they need a frequency; an update may be adjusting the
        // event's existing rule, which only the store knows.
        if !forUpdate && spec.frequency == nil && spec.hasRuleDetails {
            throw fail("--recurrence-* flags need --recurrence-frequency to say how often the event repeats.")
        }
        if spec.frequency != nil {
            do { try spec.validate(against: spec) } catch { throw fail("\(error)") }
        }
        return spec
    }
}

private func parseOccurrenceOption(_ value: String?, format: OutputFormat) throws -> Date? {
    try value.map { try parseDateOption($0, flag: "--occurrence", format: format) }
}

/// Refuses a `--search` when `--fields` leaves the title out: matching a title the record doesn't show would reveal
/// it by probing. An empty search filters nothing, so it is fine.
private func rejectSearchWithoutTitle(_ search: String?, fields: FieldSelection?) throws {
    guard let search, !search.isEmpty, let fields, !fields.names.contains("title") else { return }
    throw ValidationError("--search looks in the title, so --fields must include title when both are given.")
}

/// Refuses `--dry-run` with `--fields` on the delete commands, whose preview is what the user confirms.
private func rejectNarrowedPreview(dryRun: Bool, fields: FieldSelection?) throws {
    guard dryRun, fields != nil else { return }
    throw ValidationError(
        "--dry-run can't be combined with --fields: the preview is what gets confirmed, so it shows the whole record.")
}

private let eventSearchHelp: ArgumentHelp = """
    Case-insensitive substring filter on the title, and on location or notes when --include adds them; \
    with --fields, title must be among the fields.
    """

private let dryRunHelp: ArgumentHelp =
    "Show what would be deleted without deleting anything. Can't be combined with --fields."

private let deleteYesHelp: ArgumentHelp = """
    Delete without asking in the terminal. Required when there is no terminal, unless --dry-run is given.
    """

private let deleteDiscussion =
    "Asks in the terminal first; --yes deletes without asking. Use --dry-run to see what would be deleted."

/// How a delete command goes about it (see `DeleteGuard`). Called before access is requested, so a delete nobody can
/// confirm never triggers a permission prompt either.
///
/// Both ends must be a terminal: the question is shown on stderr, since stdout has only the result, and answered on
/// stdin.
private func deleteMode(
    _ kind: DeleteGuard.Kind, yes: Bool, dryRun: Bool, format: OutputFormat
) throws -> DeleteMode {
    let interactive = isatty(STDIN_FILENO) == 1 && isatty(STDERR_FILENO) == 1
    let mode = DeleteGuard.mode(yes: yes, dryRun: dryRun, interactive: interactive) { prompt in
        // Keys pressed before the question was on the screen are no answer to it.
        tcflush(STDIN_FILENO, TCIFLUSH)
        FileHandle.standardError.write(Data(prompt.utf8))
        let answer = readLine()
        // At the end of the input nobody pressed Return, and the result would go on the line of the question.
        if answer == nil { FileHandle.standardError.write(Data("\n".utf8)) }
        return DeleteGuard.isYes(answer)
    }
    guard let mode else { throw failure(DeleteGuard.refusal(kind), format: format) }
    return mode
}

private let occurrenceHelp: ArgumentHelp = """
    For a recurring event, which occurrence: its start time (the startDate shown by event list) \
    or its occurrenceDate. Every occurrence shares one ID.
    """

private let spanHelp: ArgumentHelp = """
    For a recurring event: this (just the occurrence), future (it and every later one), or all \
    (the whole series).
    """

// MARK: - Main Command

@main
struct Ekcli: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ek-cli",
        abstract:
            "A command-line tool for managing macOS Calendar events and Reminders using EventKit.",
        // Written once, in the Info.plist linked into the program: dist.sh stamps a release's version there.
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
        subcommands: [
            EventCmd.self, ReminderCmd.self, CalendarCmd.self, Alias.self, InstallCommand.self,
            UninstallCommand.self, MCPCommand.self,
        ],
        // The parser appends "SUBCOMMANDS" to the name in help.
        groupedSubcommands: [
            CommandGroup(name: "Event shortcut", subcommands: [Today.self, Tomorrow.self, Next.self, Free.self])
        ]
    )

    /// 1.x path -> 2.0 path, both without the program name.
    static let movedCommands: [String: String] = [
        "list calendars": "calendar list",
        "calendars": "calendar list",
        "list events": "event list",
        "events": "event list",
        "list reminders": "reminder list",
        "reminders": "reminder list",
        "show event": "event show",
        "show reminder": "reminder show",
        "add event": "event add",
        "add reminder": "reminder add",
        "update event": "event update",
        "update reminder": "reminder update",
        "delete event": "event delete",
        "delete reminder": "reminder delete",
        "complete reminder": "reminder complete",
        "calendar create": "calendar add",
    ]

    /// The 2.0 names of commands that have another name since 2.1 -> the new name, both without the program name.
    static let renamedCommands: [String: String] = [
        "init": "install",
        "mcp init": "mcp install",
    ]

    /// The error for a command line that starts with a 1.x path or a renamed 2.0 one, or nil. `arguments` is argv
    /// without the program name.
    static func movedError(for arguments: [String]) -> ValidationError? {
        let candidates = [arguments.prefix(2).joined(separator: " ")] + arguments.prefix(1)
        for old in candidates {
            if let new = movedCommands[old] {
                return ValidationError(
                    "`ekctl \(old)` is now `ek-cli \(new)`. Other defaults changed in 2.0 too: "
                        + "see \"Coming from ekctl\" in the README.")
            }
            if let new = renamedCommands[old] {
                return ValidationError("`ek-cli \(old)` is now `ek-cli \(new)`.")
            }
        }
        return nil
    }

    /// Checked before parsing: the parser doesn't know the old names, so it can only name the first thing it didn't
    /// expect, which for a 1.x line with flags is the flag.
    static func main() {
        if let error = movedError(for: Array(CommandLine.arguments.dropFirst())) {
            exit(withError: error)
        }
        main(nil)
    }
}

struct EventCmd: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "event",
        abstract: "Manage calendar events.",
        discussion:
            "For a quick read of what is coming up or when you are free, see `ek-cli today`, `tomorrow`, `next` and `free`.",
        subcommands: [ListEvents.self, ShowEvent.self, AddEvent.self, UpdateEvent.self, DeleteEvent.self]
    )
}

struct ReminderCmd: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reminder",
        abstract: "Manage reminders.",
        discussion: "Reminder list IDs come from `ek-cli calendar list --type reminder`.",
        subcommands: [
            ListReminders.self, ShowReminder.self, AddReminder.self, UpdateReminder.self,
            DeleteReminder.self, CompleteReminder.self,
        ]
    )
}

// MARK: - List Commands

struct ListCalendars: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List event calendars and reminder lists."
    )

    @Option(
        name: .long,
        help:
            "What to list: event calendars (event), reminder lists (reminder) or both (all). Access is requested only for what is listed."
    )
    var type: AccessScope = .all

    @OptionGroup var selection: FieldOptions<CalendarFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let manager = EventKitManager(output: outputFormat, fields: selection.fields)
        try manager.requestAccess(type, format: outputFormat.format)
        let result = manager.listCalendars(type)
        try emit(result, format: outputFormat.format)
    }
}

struct ListEvents: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List events that overlap a date range (default: today and the 6 days after it)."
    )

    @Option(
        name: .long,
        help:
            "Calendar ID, alias or title. Pass multiple comma-separated values to fetch events from several calendars (e.g., work,personal). Omit for every calendar. Each event's source calendar is reported in its JSON output."
    )
    var calendar: String?

    @Option(name: .long, help: "Start date in \(DateParsing.acceptedFormats). Defaults to the start of today.")
    var from: String?

    @Option(
        name: .long,
        help:
            "End date in \(DateParsing.acceptedFormats). A day without a time includes that whole day. Defaults to --days after the start."
    )
    var to: String?

    @Option(name: .long, help: "How many days to list when --to is omitted (default: 7).")
    var days: Int?

    @Option(name: .long, help: eventSearchHelp)
    var search: String?

    @Option(
        name: .long,
        help: "Filter events by EventKit availability (busy, free, tentative, unavailable, notSupported)."
    )
    var availability: AvailabilityFilter?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectSearchWithoutTitle(search, fields: selection.fields)
    }

    func run() throws {
        // Validate before the TCC permission prompt, so a typo'd flag doesn't cost the user a permission dialog.
        func fail(_ message: String) -> Error {
            failure(message, format: outputFormat.format)
        }
        if let days = days {
            guard to == nil else { throw fail("Pass --to or --days, not both.") }
            guard (1...DateRanges.maximumDays).contains(days) else {
                throw fail("--days must be from 1 to \(DateRanges.maximumDays).")
            }
        }
        let startDate =
            try from.map {
                try parseDateOption($0, flag: "--from", format: outputFormat.format)
            } ?? DateRanges.today().start
        let end = try to.map { try parseRangeEndOption($0, format: outputFormat.format) }
        let endDate = end?.date ?? DateRanges.nextWindow(now: startDate, days: days ?? 7).end
        // Equal moments are an empty range; reversed ones are a mistake worth
        // reporting, and so is a day that is over where the range starts.
        guard startDate <= endDate, !(end?.isWholeDay == true && startDate == endDate) else {
            throw fail("--to is earlier than --from.")
        }
        guard !DateRanges.exceedsMaximumSpan(from: startDate, to: endDate) else {
            throw fail("The range from --from to --to is longer than \(DateRanges.maximumDays) days.")
        }
        let calendarIDs = try parseCalendarSelection(calendar, format: outputFormat.format)

        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(
            of: calendar.map(ConfigManager.calendarNames) ?? [], resolvedTo: calendarIDs ?? [], manager,
            format: outputFormat.format)

        let result = manager.listEvents(
            calendarIDs: calendarIDs,
            from: startDate,
            to: endDate,
            search: search,
            availability: availability)
        try emit(result, format: outputFormat.format)
    }
}

struct ListReminders: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List reminders in a reminder list."
    )

    @Option(name: .long, help: "The reminder list ID, alias or title.")
    var list: String

    @OptionGroup var completion: ReminderCompletionOptions

    @Option(
        name: .long,
        help: """
            Case-insensitive substring filter on the title, and on notes when --include adds them; \
            with --fields, title must be among the fields.
            """
    )
    var search: String?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectSearchWithoutTitle(search, fields: selection.fields)
    }

    func run() throws {
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        // Before the prompt: aliases that can't be read need no access to say so.
        let listID = try resolveAliasOption(list, format: outputFormat.format)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        try rejectTitleClash(of: list, resolvedTo: listID, in: .reminders, manager, format: outputFormat.format)
        let result = manager.listReminders(
            listID: listID, completed: completion.completed, search: search)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Show Commands

struct ShowEvent: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show details of a specific event."
    )

    @Argument(help: "The event ID to show.")
    var eventID: String

    @Option(name: .long, help: occurrenceHelp)
    var occurrence: String?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let occurrenceDate = try parseOccurrenceOption(occurrence, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        let result = manager.showEvent(eventID: eventID, occurrence: occurrenceDate)
        try emit(result, format: outputFormat.format)
    }
}

struct ShowReminder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Show details of a specific reminder."
    )

    @Argument(help: "The reminder ID to show.")
    var reminderID: String

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        let result = manager.showReminder(reminderID: reminderID)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Add Commands

struct AddEvent: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Create a new calendar event."
    )

    @Option(
        name: .long,
        help: "The calendar ID, alias or title. Defaults to the calendar Calendar.app uses for new events.")
    var calendar: String?

    @Option(name: .long, help: "The event title.")
    var title: String

    @Option(name: .long, help: "Start date in \(DateParsing.acceptedFormats).")
    var start: String

    @Option(name: .long, help: "End date in \(DateParsing.acceptedFormats).")
    var end: String

    @OptionGroup var place: LocationOptions

    @Option(name: .long, help: "Optional notes.")
    var notes: String?
    @OptionGroup var agent: AgentStampOptions

    @Flag(name: .long, help: "Mark as all-day event.")
    var allDay: Bool = false

    // MARK: - Recurrence & Travel Time

    @OptionGroup var recurrence: RecurrenceOptions

    @Option(name: .long, help: "Travel time in minutes.")
    var travelTime: String?

    // MARK: - Alarms, URL & Availability

    @Option(
        name: .long, parsing: .unconditional,
        help: "Alarms relative to the start: \(AlarmParsing.acceptedFormats)."
    )
    var alarms: String?

    @Option(name: .long, help: "URL for the event.")
    var url: String?

    @Option(name: .long, help: "Availability (busy, free, tentative, unavailable).")
    var availability: AvailabilitySetting?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let startDate = try parseDateOption(start, flag: "--start", format: outputFormat.format)
        let endDate = try parseDateOption(end, flag: "--end", format: outputFormat.format)

        let recurrenceSpec = try recurrence.spec(forUpdate: false, format: outputFormat.format)

        let travelTimeSeconds = try parseTravelTimeOption(travelTime, format: outputFormat.format)

        let alarmsList = try parseAlarmsOption(alarms, flag: "--alarms", format: outputFormat.format)
            .map(AlarmParsing.dedupe)
        let calendarID = try calendar.map { try resolveAliasOption($0, format: outputFormat.format) }

        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(of: calendar, resolvedTo: calendarID, manager, format: outputFormat.format)
        let result = manager.addEvent(
            calendarID: calendarID,
            title: title,
            startDate: startDate,
            endDate: endDate,
            location: place.location,
            notes: notes,
            allDay: allDay,
            recurrence: recurrenceSpec,
            travelTime: travelTimeSeconds,
            alarms: alarmsList,
            url: url,
            availability: availability,
            geocodeLocation: place.geocode,
            stamp: agent.stamp
        )
        try emit(result, format: outputFormat.format)
    }
}

struct AddReminder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Create a new reminder."
    )

    @Option(name: .long, help: "The reminder list ID, alias or title.")
    var list: String

    @Option(name: .long, help: "The reminder title.")
    var title: String

    @Option(name: .long, help: "Optional due date in \(DateParsing.acceptedFormats).")
    var due: String?

    @Option(name: .long, help: "Priority (0=none, 1=high, 5=medium, 9=low).")
    var priority: String?

    @Option(name: .long, help: "Optional notes.")
    var notes: String?
    @OptionGroup var agent: AgentStampOptions

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        var dueDate: Date?
        if let due = due {
            dueDate = try parseDateOption(due, flag: "--due", format: outputFormat.format)
        }

        var priorityInt: Int = 0
        if let priority = priority {
            if let p = Int(priority) {
                priorityInt = p
            } else {
                throw failure(
                    "Invalid --priority value. Must be an integer (e.g., 0,1,5,9). Please use numeric priorities.",
                    format: outputFormat.format)
            }
        }

        let listID = try resolveAliasOption(list, format: outputFormat.format)

        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        try rejectTitleClash(of: list, resolvedTo: listID, in: .reminders, manager, format: outputFormat.format)
        let result = manager.addReminder(
            listID: listID,
            title: title,
            dueDate: dueDate,
            priority: priorityInt,
            notes: notes,
            stamp: agent.stamp
        )
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Update Commands

struct UpdateEvent: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Update a calendar event.",
        discussion: "Only the options you pass are changed."
    )

    @Argument(help: "The event ID to update.")
    var eventID: String

    @Option(name: .long, help: occurrenceHelp)
    var occurrence: String?

    @Option(name: .long, help: spanHelp)
    var span: EventSpan = .this

    @Option(
        name: .long,
        help:
            "Move the event to this calendar (ID, alias or title). A recurring series can only move as a whole: pass --span all."
    )
    var calendar: String?

    @Option(name: .long, help: "New title.")
    var title: String?

    @Option(name: .long, help: "New start date in \(DateParsing.acceptedFormats).")
    var start: String?

    @Option(name: .long, help: "New end date in \(DateParsing.acceptedFormats).")
    var end: String?

    @OptionGroup var place: LocationOptions

    @Option(name: .long, help: "New notes.")
    var notes: String?
    @OptionGroup var agent: AgentStampOptions

    @Option(name: .long, help: "Mark as all-day event (true/false).")
    var allDay: Bool?

    @Option(name: .long, help: "New URL.")
    var url: String?

    @Option(name: .long, help: "New availability (busy, free, tentative, unavailable).")
    var availability: AvailabilitySetting?

    @Option(name: .long, help: "Travel time in minutes.")
    var travelTime: String?

    @Option(
        name: .long, parsing: .unconditional,
        help: "Alarms relative to the start, replacing any existing ones: \(AlarmParsing.acceptedFormats)."
    )
    var alarms: String?

    @Option(
        name: .long, parsing: .unconditional,
        help:
            "Alarms to add, keeping the existing ones (same format as --alarms). An alarm already on the event isn't added twice."
    )
    var addAlarms: String?

    @OptionGroup var recurrence: RecurrenceOptions

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let occurrenceDate = try parseOccurrenceOption(occurrence, format: outputFormat.format)
        let recurrenceSpec = try recurrence.spec(forUpdate: true, format: outputFormat.format)
        let startDate = try start.map { try parseDateOption($0, flag: "--start", format: outputFormat.format) }
        let endDate = try end.map { try parseDateOption($0, flag: "--end", format: outputFormat.format) }

        let alarmsList = try parseAlarmsOption(alarms, flag: "--alarms", format: outputFormat.format)
            .map(AlarmParsing.dedupe)
        let addAlarmsList = try parseAlarmsOption(addAlarms, flag: "--add-alarms", format: outputFormat.format)
            .map(AlarmParsing.dedupe)
        if addAlarmsList?.isEmpty == true {
            throw failure(
                "--add-alarms needs at least one alarm to add. To remove every alarm, use --alarms none.",
                format: outputFormat.format)
        }
        if alarmsList != nil && addAlarmsList != nil {
            throw failure(
                "Pass --alarms (replace every alarm) or --add-alarms (keep them and add more), not both.",
                format: outputFormat.format)
        }

        let travelTimeSeconds = try parseTravelTimeOption(travelTime, format: outputFormat.format)

        let calendarID = try calendar.map { try resolveAliasOption($0, format: outputFormat.format) }

        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(of: calendar, resolvedTo: calendarID, manager, format: outputFormat.format)
        let result = manager.updateEvent(
            eventID: eventID,
            occurrence: occurrenceDate,
            span: span,
            title: title,
            startDate: startDate,
            endDate: endDate,
            location: place.location,
            notes: notes,
            allDay: allDay,
            url: url,
            availability: availability,
            travelTime: travelTimeSeconds,
            alarms: alarmsList,
            addAlarms: addAlarmsList,
            calendarID: calendarID,
            recurrence: recurrenceSpec,
            geocodeLocation: place.geocode,
            stamp: agent.stamp
        )
        try emit(result, format: outputFormat.format)
    }
}

struct UpdateReminder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Update an existing reminder.",
        discussion: "Only the options you pass are changed."
    )

    @Argument(help: "The reminder ID to update.")
    var reminderID: String

    @Option(name: .long, help: "New title.")
    var title: String?

    @Option(name: .long, help: "New due date in \(DateParsing.acceptedFormats).")
    var due: String?

    @Option(name: .long, help: "New priority (0=none, 1=high, 5=medium, 9=low).")
    var priority: String?

    @Option(name: .long, help: "New notes.")
    var notes: String?
    @OptionGroup var agent: AgentStampOptions

    @Option(name: .long, help: "Mark as completed (true/false).")
    var completed: Bool?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        var dueDate: Date?
        if let due = due {
            dueDate = try parseDateOption(due, flag: "--due", format: outputFormat.format)
        }

        var priorityInt: Int?
        if let priority = priority {
            guard let p = Int(priority) else {
                throw failure(
                    "Invalid --priority value. Must be an integer (0, 1, 5, or 9).", format: outputFormat.format)
            }
            priorityInt = p
        }

        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        let result = manager.updateReminder(
            reminderID: reminderID,
            title: title,
            dueDate: dueDate,
            priority: priorityInt,
            notes: notes,
            completed: completed,
            stamp: agent.stamp
        )
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Calendar Management Commands

struct CalendarCmd: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "calendar",
        abstract: "Manage event calendars and reminder lists.",
        subcommands: [ListCalendars.self, AddCalendar.self, UpdateCalendar.self, DeleteCalendar.self]
    )
}

struct AddCalendar: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Create a new event calendar."
    )

    @Option(name: .long, help: "Title of the new calendar.")
    var title: String

    @Option(name: .long, help: "Color hex code (e.g. #FF0000).")
    var color: String?

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let color = try parseColorOption(color, format: outputFormat.format)
        let manager = EventKitManager(output: outputFormat, fields: nil)
        try manager.requestAccess(.events, format: outputFormat.format)
        let result = manager.createCalendar(title: title, color: color)
        try emit(result, format: outputFormat.format)
    }
}

struct UpdateCalendar: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Update a calendar."
    )

    @Argument(help: "Calendar ID to update.")
    var calendarID: String

    @Option(name: .long, help: "New title.")
    var title: String?

    @Option(name: .long, help: "New color hex code.")
    var color: String?

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let color = try parseColorOption(color, format: outputFormat.format)
        let manager = EventKitManager(output: outputFormat, fields: nil)
        let resolvedID = try resolveAliasOption(calendarID, format: outputFormat.format)
        // .all: the ID may name an event calendar or a reminder list.
        try manager.requestAccess(.all, format: outputFormat.format)
        try rejectTitleClash(of: calendarID, resolvedTo: resolvedID, in: .all, manager, format: outputFormat.format)
        let result = manager.updateCalendar(calendarID: resolvedID, title: title, color: color)
        try emit(result, format: outputFormat.format)
    }
}

struct DeleteCalendar: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a calendar and everything in it, after asking.",
        discussion: """
            Deleting a calendar also deletes every event or reminder in it and \
            can't be undone. The command asks in the terminal first; --yes \
            deletes without asking. Preview with --dry-run.

            Examples:
              ek-cli calendar delete CALENDAR_ID --dry-run
              ek-cli calendar delete CALENDAR_ID --yes
            """
    )

    @Argument(help: "Calendar ID to delete.")
    var calendarID: String

    @Flag(name: .long, help: deleteYesHelp)
    var yes = false

    @Flag(name: .long, help: dryRunHelp)
    var dryRun = false

    @OptionGroup var selection: FieldOptions<CalendarFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectNarrowedPreview(dryRun: dryRun, fields: selection.fields)
    }

    func run() throws {
        let mode = try deleteMode(.calendar, yes: yes, dryRun: dryRun, format: outputFormat.format)
        let resolvedID = try resolveAliasOption(calendarID, format: outputFormat.format)
        let manager = EventKitManager(output: outputFormat, fields: selection.fields)
        try manager.requestAccess(.all, format: outputFormat.format)
        // The one place a wrong calendar can't be put right again.
        try rejectTitleClash(of: calendarID, resolvedTo: resolvedID, in: .all, manager, format: outputFormat.format)
        let result = manager.deleteCalendar(calendarID: resolvedID, mode: mode)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Delete Commands

struct DeleteEvent: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a calendar event, after asking.",
        discussion: deleteDiscussion
    )

    @Argument(help: "The event ID to delete.")
    var eventID: String

    @Option(name: .long, help: occurrenceHelp)
    var occurrence: String?

    @Option(name: .long, help: spanHelp)
    var span: EventSpan = .this

    @Flag(name: .long, help: deleteYesHelp)
    var yes = false

    @Flag(name: .long, help: dryRunHelp)
    var dryRun = false

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectNarrowedPreview(dryRun: dryRun, fields: selection.fields)
    }

    func run() throws {
        let occurrenceDate = try parseOccurrenceOption(occurrence, format: outputFormat.format)
        let mode = try deleteMode(.event, yes: yes, dryRun: dryRun, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        let result = manager.deleteEvent(
            eventID: eventID, occurrence: occurrenceDate, span: span, mode: mode)
        try emit(result, format: outputFormat.format)
    }
}

struct DeleteReminder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a reminder, after asking.",
        discussion: deleteDiscussion
    )

    @Argument(help: "The reminder ID to delete.")
    var reminderID: String

    @Flag(name: .long, help: deleteYesHelp)
    var yes = false

    @Flag(name: .long, help: dryRunHelp)
    var dryRun = false

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectNarrowedPreview(dryRun: dryRun, fields: selection.fields)
    }

    func run() throws {
        let mode = try deleteMode(.reminder, yes: yes, dryRun: dryRun, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        let result = manager.deleteReminder(reminderID: reminderID, mode: mode)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Complete Command

struct CompleteReminder: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "complete",
        abstract: "Mark a reminder as completed."
    )

    @Argument(help: "The reminder ID to complete.")
    var reminderID: String

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<ReminderFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.reminders, format: outputFormat.format)
        let result = manager.completeReminder(reminderID: reminderID)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Alias Commands

struct Alias: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Manage calendar and reminder list aliases.",
        subcommands: [AliasSet.self, AliasRemove.self, AliasList.self]
    )
}

struct AliasSet: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Create or update an alias for a calendar or reminder list."
    )

    @Argument(help: "The alias name (e.g., 'work', 'personal', 'groceries').")
    var name: String

    @Argument(help: "The calendar or reminder list ID.")
    var id: String

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        do {
            try ConfigManager.setAlias(name: name, id: id)
            print(
                CommandOutput.success([
                    "status": "success",
                    "message": "Alias '\(name)' set successfully",
                    "alias": [
                        "name": name,
                        "id": id,
                    ],
                ]).format(outputFormat.format))
        } catch {
            throw failure("Failed to save alias: \(error.localizedDescription)", format: outputFormat.format)
        }
    }
}

struct AliasRemove: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "remove",
        abstract: "Remove an alias."
    )

    @Argument(help: "The alias name to remove.")
    var name: String

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        do {
            let removed = try ConfigManager.removeAlias(name: name)
            if removed {
                print(
                    CommandOutput.success([
                        "status": "success",
                        "message": "Alias '\(name)' removed successfully",
                    ]).format(outputFormat.format))
            } else {
                throw failure("Alias '\(name)' not found", format: outputFormat.format)
            }
        } catch let error where !(error is ExitCode) {
            throw failure("Failed to remove alias: \(error.localizedDescription)", format: outputFormat.format)
        }
    }
}

struct AliasList: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List all configured aliases."
    )

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let aliases: [String: String]
        do {
            aliases = try ConfigManager.aliases()
        } catch {
            throw failure("Failed to read aliases: \(error.localizedDescription)", format: outputFormat.format)
        }
        var aliasList: [[String: String]] = []

        for (name, id) in aliases.sorted(by: { $0.key < $1.key }) {
            aliasList.append(["name": name, "id": id])
        }

        print(
            CommandOutput.success([
                "aliases": aliasList,
                "count": aliasList.count,
                "configPath": ConfigManager.configPath(),
            ]).format(outputFormat.format))
    }
}

// MARK: - Quick Date-Range Commands
//
// `event list` with a pre-computed local date range, which spares scripts the BSD-only `date -v+1d …` prelude.
// All three take the filter and format flags of `event list`: `--search`, `--availability` and `--format`.

struct Today: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "today",
        abstract: "List events occurring today (local time)."
    )

    @Option(
        name: .long,
        help:
            "Calendar ID, alias or title. Pass multiple comma-separated values to fetch events from several calendars (e.g., work,personal). Omit for every calendar."
    )
    var calendar: String?

    @Option(name: .long, help: eventSearchHelp)
    var search: String?

    @Option(
        name: .long,
        help: "Filter events by EventKit availability (busy, free, tentative, unavailable, notSupported)."
    )
    var availability: AvailabilityFilter?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectSearchWithoutTitle(search, fields: selection.fields)
    }

    func run() throws {
        let calendarIDs = try parseCalendarSelection(calendar, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(
            of: calendar.map(ConfigManager.calendarNames) ?? [], resolvedTo: calendarIDs ?? [], manager,
            format: outputFormat.format)

        let (start, end) = DateRanges.today()

        let result = manager.listEvents(
            calendarIDs: calendarIDs,
            from: start,
            to: end,
            search: search,
            availability: availability)
        try emit(result, format: outputFormat.format)
    }
}

struct Tomorrow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tomorrow",
        abstract: "List events occurring tomorrow (local time)."
    )

    @Option(
        name: .long,
        help:
            "Calendar ID, alias or title. Pass multiple comma-separated values to fetch events from several calendars (e.g., work,personal). Omit for every calendar."
    )
    var calendar: String?

    @Option(name: .long, help: eventSearchHelp)
    var search: String?

    @Option(
        name: .long,
        help: "Filter events by EventKit availability (busy, free, tentative, unavailable, notSupported)."
    )
    var availability: AvailabilityFilter?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectSearchWithoutTitle(search, fields: selection.fields)
    }

    func run() throws {
        let calendarIDs = try parseCalendarSelection(calendar, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(
            of: calendar.map(ConfigManager.calendarNames) ?? [], resolvedTo: calendarIDs ?? [], manager,
            format: outputFormat.format)

        let (start, end) = DateRanges.tomorrow()

        let result = manager.listEvents(
            calendarIDs: calendarIDs,
            from: start,
            to: end,
            search: search,
            availability: availability)
        try emit(result, format: outputFormat.format)
    }
}

struct Next: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "next",
        abstract: "Show upcoming events from now, sorted by start time."
    )

    @Option(
        name: .long,
        help:
            "Calendar ID, alias or title. Pass multiple comma-separated values to fetch events from several calendars (e.g., work,personal). Omit for every calendar."
    )
    var calendar: String?

    @Option(
        name: .long,
        help: "Number of upcoming events to return (default: 1)."
    )
    var count: Int = 1

    @Option(
        name: .long,
        help: "Lookahead window in days. Events further out than this are ignored (default: 90)."
    )
    var days: Int = 90

    @Option(name: .long, help: eventSearchHelp)
    var search: String?

    @Option(
        name: .long,
        help: "Filter events by EventKit availability (busy, free, tentative, unavailable, notSupported)."
    )
    var availability: AvailabilityFilter?

    @OptionGroup var detail: DetailOptions
    @OptionGroup var selection: FieldOptions<EventFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func validate() throws {
        try rejectSearchWithoutTitle(search, fields: selection.fields)
    }

    func run() throws {
        guard count > 0 else {
            throw failure("--count must be a positive integer.", format: outputFormat.format)
        }
        guard (1...DateRanges.maximumDays).contains(days) else {
            throw failure("--days must be from 1 to \(DateRanges.maximumDays).", format: outputFormat.format)
        }

        let calendarIDs = try parseCalendarSelection(calendar, format: outputFormat.format)
        let manager = EventKitManager(
            output: outputFormat, include: detail.include, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(
            of: calendar.map(ConfigManager.calendarNames) ?? [], resolvedTo: calendarIDs ?? [], manager,
            format: outputFormat.format)

        let (start, end) = DateRanges.nextWindow(days: days)

        let result = manager.listEvents(
            calendarIDs: calendarIDs,
            from: start,
            to: end,
            search: search,
            availability: availability,
            sortedByStartAscending: true,
            limit: count)
        try emit(result, format: outputFormat.format)
    }
}

// MARK: - Free/Busy Command

/// `ek-cli free`: the inverse of `event list`, what isn't booked. It lives here because a jq pipeline can't reasonably
/// merge busy intervals across calendars and clip them to working hours day by day without DST errors.
struct Free: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "free",
        abstract: "Find open time slots in your calendars.",
        discussion: """
            Reports the gaps between your commitments, in chronological order. \
            An event blocks its time unless it is marked free, cancelled, an \
            invitation you declined, or an all-day event of a calendar without \
            a free/busy setting, such as holidays.

            Examples:
              ek-cli free --duration 30
              ek-cli free --calendar work --duration 30
              ek-cli free --calendar work,personal --duration 60 --days 14 --buffer 15
              ek-cli free --calendar work --working-hours 08:00-18:00 --weekdays mon-thu --round 15
            """
    )

    @Option(
        name: .long,
        help:
            "Calendar ID, alias or title. Pass multiple comma-separated values to search several calendars at once (e.g., work,personal). Omit for every calendar."
    )
    var calendar: String?

    @Option(name: .long, help: "Minimum length of a usable slot, in minutes.")
    var duration: Int = 30

    @Option(name: .long, help: "Search start in \(DateParsing.acceptedFormats). Defaults to now.")
    var from: String?

    @Option(
        name: .long,
        help:
            "Search end in \(DateParsing.acceptedFormats). A day without a time includes that whole day. Defaults to --days after the start."
    )
    var to: String?

    @Option(name: .long, help: "How many days to search when --to is omitted.")
    var days: Int = 7

    @Option(
        name: .long,
        help:
            "Daily window to search: \(WorkingHours.acceptedFormats). Overnight windows such as 22:00-02:00 are supported."
    )
    var workingHours: String = "09:00-17:00"

    @Option(
        name: .long,
        help:
            "Days to consider: \(Weekdays.acceptedFormats). An overnight window belongs to the day it opens, so 22:00-02:00 with mon-fri includes Friday night into Saturday morning."
    )
    var weekdays: String = "weekdays"

    @Option(
        name: .long,
        help: "Minutes of breathing room to leave either side of every meeting."
    )
    var buffer: Int = 0

    @Option(
        name: .long,
        help: "Round slot starts up to the next multiple of this many minutes, e.g. 15. Zero keeps the exact gap edges."
    )
    var round: Int = 0

    @Option(name: .long, help: "Maximum number of slots to return.")
    var limit: Int = 20

    @Flag(
        name: .long,
        help: "Ignore all-day events entirely. By default a busy all-day event blocks its days."
    )
    var ignoreAllDay: Bool = false

    @OptionGroup var selection: FieldOptions<SlotFields>
    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        func fail(_ message: String) -> Error {
            failure(message, format: outputFormat.format)
        }

        guard duration > 0 else { throw fail("--duration must be a positive number of minutes.") }
        guard (1...DateRanges.maximumDays).contains(days) else {
            throw fail("--days must be from 1 to \(DateRanges.maximumDays).")
        }
        guard buffer >= 0 else { throw fail("--buffer cannot be negative.") }
        guard round >= 0 else { throw fail("--round cannot be negative.") }
        guard limit > 0 else { throw fail("--limit must be a positive integer.") }

        guard let hours = WorkingHours.parse(workingHours) else {
            throw fail("Invalid --working-hours value. Use \(WorkingHours.acceptedFormats).")
        }
        guard let selectedWeekdays = Weekdays.parse(weekdays) else {
            throw fail("Invalid --weekdays value. Use \(Weekdays.acceptedFormats).")
        }

        let startDate =
            try from.map {
                try parseDateOption($0, flag: "--from", format: outputFormat.format)
            } ?? Date()
        let endDate: Date
        if let to = to {
            endDate = try parseRangeEndOption(to, format: outputFormat.format).date
        } else {
            endDate = DateRanges.nextWindow(now: startDate, days: days).end
        }
        guard startDate < endDate else {
            throw fail("The search range is empty: --to must be later than --from.")
        }
        guard !DateRanges.exceedsMaximumSpan(from: startDate, to: endDate) else {
            throw fail("The search range is longer than \(DateRanges.maximumDays) days.")
        }

        let calendarIDs = try parseCalendarSelection(calendar, format: outputFormat.format)

        let manager = EventKitManager(output: outputFormat, fields: selection.fields)
        try manager.requestAccess(.events, format: outputFormat.format)
        try rejectTitleClash(
            of: calendar.map(ConfigManager.calendarNames) ?? [], resolvedTo: calendarIDs ?? [], manager,
            format: outputFormat.format)

        let result = manager.findFreeSlots(
            calendarIDs: calendarIDs,
            from: startDate,
            to: endDate,
            durationMinutes: duration,
            workingHours: hours,
            weekdays: selectedWeekdays,
            bufferMinutes: buffer,
            roundToMinutes: round,
            limit: limit,
            ignoreAllDay: ignoreAllDay)
        try emit(result, format: outputFormat.format)
    }
}
