import ArgumentParser
import Foundation

/// Filters events by their EKEventAvailability value. Raw values match the strings emitted by `eventToDict`'s
/// availability field, so filter input and JSON output use the same vocabulary.
public enum AvailabilityFilter: String, CaseIterable, ExpressibleByArgument {
    case busy, free, tentative, unavailable, notSupported

    public static var allValueStrings: [String] {
        Self.allCases.map(\.rawValue)
    }
}

/// The value for *setting* an event's availability on add/update. Unlike `AvailabilityFilter` it has no `notSupported`
/// case: EventKit reports that for calendars without availability support, but it can't be assigned to an event.
public enum AvailabilitySetting: String, CaseIterable, ExpressibleByArgument {
    case busy, free, tentative, unavailable

    public static var allValueStrings: [String] { Self.allCases.map(\.rawValue) }

    public init?(argument: String) {
        self.init(rawValue: argument.lowercased())
    }
}

/// Pure filter predicates, static so unit tests can exercise them without an `EKEventStore`.
public enum EventFilter {
    public static func matchesSearch(_ needle: String?, in fields: [String?]) -> Bool {
        guard let needle = needle?.lowercased(), !needle.isEmpty else { return true }
        return fields.contains { ($0 ?? "").lowercased().contains(needle) }
    }

    public static func matchesAvailability(
        _ filter: AvailabilityFilter?,
        eventAvailability: String
    ) -> Bool {
        guard let filter = filter else { return true }
        return eventAvailability.lowercased() == filter.rawValue.lowercased()
    }
}
