import Foundation
import MCP
import ekcliCore

/// The one tool that runs no command: the date and time, which a model has no other way to learn. Without it a
/// model worked out the weekday of a date and got it wrong, and could not say what `tomorrow` was before it asked.
///
/// It is answered here, with no child process and no Calendar access. Not `today`: that command lists events.
enum NowTool {
    static let tool = Tool(
        name: "now",
        description:
            "The current date and time, with the weekday and the time zone. Call it before you work out a date.",
        inputSchema: ["type": "object", "properties": [:]],
        annotations: [.readOnly])

    /// A call with a property is refused, as for every other tool, rather than answered.
    static func result(_ arguments: [String: Value], now: Date = Date(), calendar: Calendar = .current) throws
        -> String
    {
        guard arguments.allSatisfy(\.value.isNull) else {
            throw ToolArgumentError(message: "`now` takes no properties.")
        }
        return CommandOutput.success(clock(now: now, calendar: calendar)).format(.sparseJSON)
    }

    /// `now` as a model needs it, in `calendar`'s time zone, the one every other tool reads and writes dates in.
    ///
    /// The moment has the form records show and every date property takes, local time to the minute: one kind of date
    /// for a model to read. The date is its first ten characters, so it isn't said again. As in a record, the offset
    /// stays in the hour the clocks repeat in autumn, where local time alone would be read back as the hour before.
    static func clock(now: Date, calendar: Calendar) -> [String: Any] {
        func text(_ pattern: String) -> String {
            let formatter = DateFormatter()
            // POSIX, so `HH` is 24-hour whatever the user's settings say.
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = pattern
            formatter.timeZone = calendar.timeZone
            return formatter.string(from: now)
        }
        let minute = text("yyyy-MM-dd'T'HH:mm")
        let readBack = DateParsing.parse(minute, now: now, calendar: calendar)
        let isThisMinute = readBack.map { abs($0.timeIntervalSince(now)) < 60 } ?? false
        return [
            "now": isThisMinute ? minute : text(TimeFormat.rfc3339.dateFormatPattern),
            "weekday": Weekdays.name(of: now, calendar: calendar),
            "timeZone": calendar.timeZone.identifier,
        ]
    }
}
