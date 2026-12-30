import ArgumentParser
import Foundation

/// The basic fields of one kind of record. The names are the public `--fields` vocabulary.
public protocol RecordFields: Sendable {
    /// Each top-level basic field, plus `parent.key` for each key of a nested object.
    static var names: [String] { get }
    /// Details `--include` can add to this kind of record; empty when its commands have no `--include`.
    static var details: [Detail] { get }
}

public enum EventFields: RecordFields {
    public static let names = [
        "id", "title", "calendar", "calendar.id", "calendar.title", "calendar.calendarType", "calendar.source",
        "startDate", "endDate", "weekday", "allDay", "occurrenceDate", "isDetached", "hasRecurrenceRules",
        "availability", "myStatus",
    ]
    public static let details = Detail.allCases
}

public enum ReminderFields: RecordFields {
    public static let names = [
        "id", "title", "list", "list.id", "list.title", "completed", "priority", "dueDate", "completionDate",
    ]
    public static let details: [Detail] = [.notes, .url]
}

public enum CalendarFields: RecordFields {
    public static let names = [
        "id", "title", "type", "source", "calendarType", "color", "allowsModifications", "isDefault",
    ]
    public static let details: [Detail] = []
}

public enum SlotFields: RecordFields {
    public static let names = ["startDate", "endDate", "durationMinutes", "weekday"]
    public static let details: [Detail] = []
}

/// The basic fields a caller asked for with `--fields`, so a record carries nothing it has no use for.
public struct FieldSelection: Sendable {
    /// In the spelling of `RecordFields.names`, however they were typed.
    public let names: Set<String>

    /// Parses a `--fields` value: a comma-separated list of `kind`'s names, in any letter case. Empty entries are
    /// skipped, but a value with no name throws: more likely an unset shell variable than a wish for empty records.
    static func parse(_ value: String, as kind: any RecordFields.Type) throws -> FieldSelection {
        let valid = "Use any of: " + kind.names.joined(separator: ", ") + "."
        var chosen: Set<String> = []
        for token in value.split(separator: ",") {
            let typed = token.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { continue }
            let lowercased = typed.lowercased()
            if let name = kind.names.first(where: { $0.lowercased() == lowercased }) {
                chosen.insert(name)
            } else if let detail = Detail(rawValue: lowercased) ?? Detail.byOtherKey[lowercased],
                kind.details.contains(detail)
            {
                throw ValidationError(
                    "'\(typed)' is a detail, not a basic field: add it with --include \(detail.rawValue).")
            } else {
                throw ValidationError("Unknown field '\(typed)'. \(valid)")
            }
        }
        guard !chosen.isEmpty else { throw ValidationError("--fields needs at least one field. \(valid)") }
        return FieldSelection(names: chosen)
    }

    /// `record` cut down to the selected fields. Built up from the selection rather than by removing keys, so a key the
    /// vocabulary doesn't know can't get through. A selected top-level field the record lacks is null, so a caller can
    /// rely on the key; a parent wins over its own sub-keys.
    func narrow(_ record: [String: Any]) -> [String: Any] {
        var kept: [String: Any] = [:]
        for name in names where !name.contains(".") { kept[name] = record[name] ?? NSNull() }
        // Sub-keys, for a nested object that isn't selected whole.
        for case (let parent, let nested as [String: Any]) in record where kept[parent] == nil {
            let part = nested.filter { names.contains("\(parent).\($0.key)") }
            if !part.isEmpty { kept[parent] = part }
        }
        return kept
    }
}

/// `--fields`, on every command that returns records of `Kind`. Add via `@OptionGroup`.
public struct FieldOptions<Kind: RecordFields>: ParsableArguments {
    @Option(
        name: .long,
        help: ArgumentHelp(Self.helpText),
        // A closure, not `FieldSelection.parse`: a method reference isn't `@Sendable`.
        transform: { try FieldSelection.parse($0, as: Kind.self) })
    public var fields: FieldSelection?

    public init() {}

    /// Built from the names, so the help can't fall behind the vocabulary.
    private static var helpText: String {
        "Basic fields to keep in each record, a comma-separated list of: "
            + Kind.names.joined(separator: ", ") + ". All of them without it."
            + (Kind.details.isEmpty ? "" : " Details named by --include are added either way.")
    }
}
