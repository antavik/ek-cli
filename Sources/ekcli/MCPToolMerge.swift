import Foundation
import MCP

/// Several commands behind one tool: fewer tools are less for a model to read and to choose from.
///
/// A call runs one of the commands, and is checked as that command's own tool would check it: a property the
/// command doesn't take is refused, not dropped. The schema can't require what only one of the commands needs; the
/// description says it in words, and the command refuses a call that leaves it out.
struct ToolMerge {
    let name: String
    let description: String
    /// Where commands describe a property differently, the tool has the first taker's text unless `wording` has one.
    let members: [Member]
    let choice: Choice
    /// Descriptions written for the tool, by property.
    var wording: [String: String] = [:]

    struct Member {
        let path: [String]
        /// The calls that reach it, in words that finish "Only …" in a
        /// description and "delete …" in a refusal: "for a reminder".
        let when: String
        /// A property of the command that the tool has under another name.
        var renaming: [String: String] = [:]
    }

    enum Choice {
        /// The property's value is the first word of the command, e.g. `reminder` for `reminder delete`.
        case value(of: String)
        /// The first command when the property is given, the second when it is left out.
        case presence(of: String)
    }
}

extension CommandTool {
    /// The tools that save put the update first: its words ("New title.") suit a new one too, but not the reverse.
    static let merges: [ToolMerge] = [
        ToolMerge(
            name: "delete",
            description: """
                Delete an event, a reminder, or a calendar with everything in it.

                Call it with `dry_run` first to see what would be deleted. A delete is refused unless `yes` is given. \
                Deleting a calendar also deletes every event or reminder in it and can't be undone.
                """,
            members: [
                .init(path: ["event", "delete"], when: "for an event", renaming: ["event_id": "id"]),
                .init(path: ["reminder", "delete"], when: "for a reminder", renaming: ["reminder_id": "id"]),
                .init(path: ["calendar", "delete"], when: "for a calendar", renaming: ["calendar_id": "id"]),
            ],
            choice: .value(of: "kind"),
            wording: [
                "kind": "What `id` names. A reminder list counts as a calendar.",
                "id": "The ID of what to delete.",
                // The help goes on about `--fields`, which the tool doesn't offer.
                "dry_run": "Show what would be deleted without deleting anything.",
                // The help speaks of a terminal, which a call never has.
                "yes": "True only after the user confirmed this delete.",
            ]),
        ToolMerge(
            name: "event_save",
            description: """
                Create a calendar event, or update the one `event_id` names.

                A new event needs `title`, `start` and `end`. An update changes only what you pass.
                """,
            members: [
                .init(path: ["event", "update"], when: "with `event_id`"),
                .init(path: ["event", "add"], when: "for a new event"),
            ],
            choice: .presence(of: "event_id"),
            wording: [
                "event_id": "The ID of the event to update. Leave it out to create a new event.",
                "calendar": "Calendar ID, alias or title. A new event goes to the calendar Calendar.app uses for new "
                    + "events when none is named. An existing event is moved to it; a recurring series can only move "
                    + "as a whole: pass `span` all.",
            ]),
        ToolMerge(
            name: "reminder_save",
            description: """
                Create a reminder, or update the one `reminder_id` names.

                A new reminder needs `list` and `title`. An update changes only what you pass.
                """,
            members: [
                .init(path: ["reminder", "update"], when: "with `reminder_id`"),
                .init(path: ["reminder", "add"], when: "for a new reminder"),
            ],
            choice: .presence(of: "reminder_id"),
            wording: ["reminder_id": "The ID of the reminder to update. Leave it out to create a new reminder."]),
        ToolMerge(
            name: "calendar_save",
            description: """
                Create an event calendar, or update the calendar or reminder list `calendar_id` names.

                A new calendar needs `title`. An update changes only what you pass.
                """,
            members: [
                .init(path: ["calendar", "update"], when: "with `calendar_id`"),
                .init(path: ["calendar", "add"], when: "for a new calendar"),
            ],
            choice: .presence(of: "calendar_id"),
            wording: [
                "calendar_id": "The ID of the calendar or reminder list to update. Leave it out to create a new "
                    + "event calendar.",
                "color": "Color hex code (e.g. #FF0000).",
            ]),
    ]
}

// MARK: - The command of a call

extension ToolMerge {
    /// The values of the property naming the command: each one's first word, so no value can come to stand for another.
    private var kinds: [String] { members.map { $0.path[0] } }

    /// The command a call is for, as an index into `members`, and what it gets. `arguments` come without the null ones.
    /// A call that doesn't say which command is refused, since the wrong one would delete or create something.
    func pick(_ arguments: [String: Value]) throws -> (member: Int, arguments: [String: Value]) {
        switch choice {
        case .value(let property):
            guard case .string(let value)? = arguments[property], let member = kinds.firstIndex(of: value) else {
                throw ToolArgumentError(
                    message: "\(name) needs the property \(property): \(kinds.joined(separator: ", ")).")
            }
            return (member, arguments.filter { $0.key != property })
        case .presence(let property):
            guard let value = arguments[property] else { return (1, arguments) }
            // More likely a slip than a wish for a new one, and a new one can't be taken back by calling again.
            if case .string(let text) = value, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ToolArgumentError(
                    message: "\(name): \(property) is empty. Pass the ID of what to update, or leave \(property) "
                        + "out to create a new one.")
            }
            return (0, arguments)
        }
    }

    /// What a refusal calls a call that reached the command at `path`.
    func label(ofCommand path: [String]) -> String? {
        guard let member = members.first(where: { $0.path == path }) else { return nil }
        // A call that meant an update gets to the command for a new one by misnaming the ID. Told only what a new
        // one takes, a model would drop the rest and create a second one.
        if case .presence(let property) = choice, path != members.first?.path {
            return "\(name) without `\(property)` (so \(member.when))"
        }
        return "\(name) \(member.when)"
    }
}

// MARK: - The tool

extension ToolMerge {
    /// One tool with every property of the commands' tools, which are in the order of `members`.
    func tool(merging tools: [Tool]) throws -> Tool {
        let schemas = tools.map { $0.inputSchema.objectValue ?? [:] }
        let properties = schemas.map { $0["properties"]?.objectValue ?? [:] }
        var merged: [String: Value] = [:]
        for property in Set(properties.flatMap(\.keys)) {
            let takers = properties.indices.filter { properties[$0][property] != nil }
            merged[property] = try schema(
                of: property, in: takers.compactMap { properties[$0][property]?.objectValue },
                only: takers.count < members.count ? takers.map { members[$0].when } : [])
        }
        // What every command requires. The rest is for the description to say.
        var required = schemas.map { Set($0["required"]?.arrayValue?.compactMap(\.stringValue) ?? []) }
            .reduce(Set(merged.keys)) { $0.intersection($1) }.sorted()

        switch choice {
        case .value(let property):
            guard merged[property] == nil else {
                throw ToolDefinitionError(message: "\(name): a command already has a property \(property).")
            }
            merged[property] = [
                "type": "string", "enum": .array(kinds.map { .string($0) }),
                "description": .string(wording[property] ?? ""),
            ]
            required.insert(property, at: 0)
        case .presence(let property):
            guard properties.first?[property] != nil, properties.dropFirst().allSatisfy({ $0[property] == nil }) else {
                throw ToolDefinitionError(message: "\(name): \(property) must be a property of the first command only.")
            }
        }

        var schema: [String: Value] = ["type": "object", "properties": .object(merged)]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return Tool(name: name, description: description, inputSchema: .object(schema))
    }

    /// The property as the tool has it: as the first of `takers` has it, the commands that take it. `only` says
    /// when those are reached if they aren't all of the commands.
    private func schema(of property: String, in takers: [[String: Value]], only: [String]) throws -> Value {
        var schema = takers.first ?? [:]
        // One command's type or list would keep the others' values out.
        guard takers.allSatisfy({ $0["enum"] == schema["enum"] && $0["type"] == schema["type"] }) else {
            throw ToolDefinitionError(message: "\(name): the commands take different values for \(property).")
        }
        if let text = wording[property] {
            schema["description"] = .string(text)
        } else if !only.isEmpty {
            let text = schema["description"]?.stringValue ?? ""
            schema["description"] = .string("\(text) Only \(only.joined(separator: " or ")).")
        }
        return .object(schema)
    }
}
