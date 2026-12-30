import Foundation
import ekcliCore

/// The help in fewer words, for a model.
///
/// A client sends the description of every tool and property to its model with every request, and a model that
/// runs on the user's own Mac is slow to read them. The help is written for a person who looks at one command, so
/// each option spells out what many of them share. Only that shared text is reworded here.
enum ToolWording {
    /// Text in the help of several options, and what stands for it. The command gives the formats in full on refusal.
    static let phrases: [(help: String, brief: String)] = [
        (
            // The form the records show dates in, so a model sends back what it read.
            DateParsing.acceptedFormats,
            "local time (2026-02-01 or 2026-02-01T09:30) or a shorthand (today, fri, +2h)"
        ),
        (
            AlarmParsing.acceptedFormats,
            "comma-separated offsets before the start, in minutes or with a unit (10, 15m, 1.5h, 2d, 1w); "
                + "+30m is after it; 'none' for no alarms"
        ),
    ]

    /// What stands for the help of an option that means the same in every command that has it; nil for any other.
    ///
    /// `fields` doesn't list the names, which differ by record and would be most of the text: the records show
    /// them, and the command answers a wrong one with the list.
    ///
    /// `include` doesn't offer `all`: a model takes it to be safe, and then reads the attendees of every meeting.
    /// It names the details the tool's records can have: a reminder has two of an event's seven, and a model asked
    /// for the other five.
    static func shared(_ property: String, inTool tool: String) -> String? {
        switch property {
        case "fields": return "Comma-separated fields to keep in each record. Default: all."
        case "include":
            let details = tool.hasPrefix("reminder_") ? Detail.ofReminders : Detail.allCases
            return "Comma-separated details to add to each record: "
                + details.map(\.rawValue).joined(separator: ", ") + "."
        default: return nil
        }
    }

    /// What a tool says after its help, by tool: how to make the call that a command left out of the tools would
    /// have made (`CommandTool.shortcuts`), and what a model got wrong about the answer.
    static let advice: [String: String] = [
        "event_list": """
        For today alone pass `days` 1; for tomorrow also pass `from` tomorrow. An event that began earlier and \
        runs into the range is listed too: it counts for those days.

        Pass `include` only for what the user asks about: a detail without a value is left out, and attendees \
        are long. `event_show` with `include` has their addresses.
        """
    ]

    static func description(ofTool tool: String, help: String) -> String {
        [namingProperties(help), advice[tool] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The description of the property an option of `tool` becomes. `values` are the ones its schema lists as `enum`.
    static func description(of property: String, inTool tool: String, help: String, values: [String]) -> String {
        if let text = shared(property, inTool: tool) { return text }
        var text = help
        for phrase in phrases {
            text = text.replacingOccurrences(of: phrase.help, with: phrase.brief)
        }
        // The schema lists them, so the sentence doesn't have to.
        if !values.isEmpty {
            text = text.replacingOccurrences(of: " (\(values.joined(separator: ", ")))", with: "")
        }
        return namingProperties(text)
    }

    /// `--dry-run` as `dry_run`, the name a client has for it.
    static func namingProperties(_ text: String) -> String {
        text.replacing(#/--([a-z][a-z0-9]*(?:-[a-z0-9]+)*)/#) { match in
            "`\(match.1.replacingOccurrences(of: "-", with: "_"))`"
        }
    }
}
