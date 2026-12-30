import ArgumentParser
import Foundation

/// A part of an event or reminder record that is left out unless `--include` names it, so a caller sees only the
/// personal details it asked for. The raw values are the public `--include` vocabulary.
public enum Detail: String, CaseIterable, Sendable {
    case location, notes, url, attendees, organizer, alarms, recurrence

    /// The details a reminder has. The others are an event's: named for a reminder they add nothing to its record.
    public static let ofReminders: [Detail] = [.notes, .url]

    /// The detail behind each record key that isn't named after its detail,
    /// by lowercased key: `--fields` uses it to say which `--include` adds one.
    static let byOtherKey: [String: Detail] = [
        "traveltimeminutes": .location, "hasalarms": .alarms, "recurrencerules": .recurrence,
    ]

    /// Parses an `--include` value: `all`, or a comma-separated list of details. Empty entries are skipped; an unknown
    /// name throws, even next to `all`, so a typo can't drop a detail.
    static func parseList(_ value: String) throws -> Set<Detail> {
        var chosen: Set<Detail> = []
        for token in value.split(separator: ",") {
            let typed = token.trimmingCharacters(in: .whitespaces)
            let name = typed.lowercased()
            if name.isEmpty { continue }
            if name == "all" {
                chosen.formUnion(allCases)
            } else if let detail = Detail(rawValue: name) {
                chosen.insert(detail)
            } else {
                throw ValidationError(
                    "Unknown detail '\(typed)'. Use all, or any of: "
                        + allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
        }
        return chosen
    }
}

/// `--include`, on every command that returns an event or reminder. Add via `@OptionGroup`.
public struct DetailOptions: ParsableArguments {
    @Option(
        name: .long,
        help:
            "Details to add to each record: all, or a comma-separated list of location, notes, url, attendees, organizer, alarms, recurrence. Records are brief without it.",
        // A closure, not `Detail.parseList`: a method reference isn't `@Sendable`.
        transform: { try Detail.parseList($0) })
    public var include: Set<Detail> = []

    public init() {}
}
