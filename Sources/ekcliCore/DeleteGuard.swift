import Foundation

/// How a delete in `EventKitManager` goes about it. It has no default, so no caller deletes without having chosen.
public enum DeleteMode {
    case preview
    /// `shown` is the prompt the user said yes to; nil when `--yes` was given.
    case confirmed(shown: String?)
    /// Gets the prompt, returns whether the user agreed.
    case ask((String) -> Bool)

    var isConfirmed: Bool {
        if case .confirmed = self { return true }
        return false
    }
}

/// The one confirmation rule of `event delete`, `reminder delete` and `calendar delete`: `--yes` deletes without a
/// question, and without it the user is asked in the terminal. Where there is no terminal to ask in, the command
/// refuses. `--dry-run` only previews, so it needs no confirmation and wins over `--yes`.
public enum DeleteGuard {
    /// The raw value is what the prompt calls it.
    public enum Kind: String {
        case event = "Event"
        case reminder = "Reminder"
        case calendar = "Calendar"
    }

    static let calendarWarning =
        "Deleting a calendar also deletes every event or reminder in it and can't be undone."

    /// nil: refuse with `refusal(_:)`.
    public static func mode(
        yes: Bool, dryRun: Bool, interactive: Bool, ask: @escaping (String) -> Bool
    ) -> DeleteMode? {
        if dryRun { return .preview }
        if yes { return .confirmed(shown: nil) }
        return interactive ? .ask(ask) : nil
    }

    public static func refusal(_ kind: Kind) -> String {
        let howTo =
            "Nothing was deleted: there is no terminal to ask for confirmation in. "
            + "Preview with --dry-run, then pass --yes to delete."
        return kind == .calendar ? "\(calendarWarning) \(howTo)" : howTo
    }

    /// Only `y` and `yes` agree, in any case. nil is the end of the input, which is no answer.
    public static func isYes(_ answer: String?) -> Bool {
        let answer = answer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return answer == "y" || answer == "yes"
    }

    /// The one prompt builder. `details` are label/value rows. Ends with "Delete? [y/N] " and no line break.
    static func prompt(
        _ kind: Kind, title: String, details: [(label: String, value: String)], warning: String? = nil
    ) -> String {
        let width = details.map(\.label.count).max() ?? 0
        var lines = ["\(kind.rawValue) \"\(printable(title))\""]
        lines += details.map { label, value in
            "  " + label.padding(toLength: width + 2, withPad: " ", startingAt: 0) + printable(value)
        }
        if let warning { lines.append(warning) }
        lines.append("Delete? [y/N] ")
        return lines.joined(separator: "\n")
    }

    /// The "When" row. An all-day event names days only, never times.
    static func when(start: Date, end: Date, allDay: Bool, timeZone: TimeZone, locale: Locale) -> String {
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.calendar = locale.calendar
        guard allDay else {
            formatter.timeZone = timeZone
            formatter.dateTemplate = "EEEdMMMyjmm"
            return formatter.string(from: start, to: max(start, end))
        }
        // The days are settled first, each as its midnight in UTC, and then only put into words.
        let days = ISO8601DateFormatter()
        days.formatOptions = .withFullDate
        func day(_ date: Date) -> Date {
            days.date(from: EventKitManager.day(ofAllDay: date, in: timeZone)) ?? date
        }
        formatter.timeZone = days.timeZone
        formatter.dateTemplate = "EEEdMMMy"
        return formatter.string(from: day(start), to: max(day(start), day(end)))
    }

    /// Text from an event, reminder or calendar, made safe for the prompt. Whoever sent the invitation chose it: it
    /// must not add lines, send escape sequences or push the question off the screen. Counted in scalars, since any
    /// number of combining marks is one `Character`.
    private static func printable(_ text: String) -> String {
        let limit = 80
        let scalars = OutputFormatter.escapeControls(text).unicodeScalars
        guard scalars.count > limit else { return String(scalars) }
        return String(String.UnicodeScalarView(scalars.prefix(limit))) + "…"
    }
}
