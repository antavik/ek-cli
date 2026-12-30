import ArgumentParser
import Foundation

/// The line ending the notes of an event or reminder an agent created or changed, so its owner can see that, and when.
///
/// It is a trace for the owner, not proof: anyone who can write the notes can write such a line too.
public struct AgentStamp {
    /// `By agent 2026-12-25T23:59:59Z`: ISO 8601, in UTC, to the second.
    public let line: String

    public init(at date: Date = Date()) {
        line = "By agent \(date.formatted(.iso8601))"
    }

    /// The notes to write, or nil to leave them as they are: `new`, and with a stamp its line after `new`, or else
    /// after `current`. Lines of earlier changes stay in the current notes, so they add up to a history.
    public static func notes(new: String?, current: String?, stamp: AgentStamp?) -> String? {
        guard let stamp else { return new }
        guard let notes = new ?? current, !notes.isEmpty else { return stamp.line }
        return "\(notes)\n\(stamp.line)"
    }
}

/// `--agent-stamp`, on every command that can write notes. Add via `@OptionGroup`.
///
/// Hidden, as nobody types it: the `ek-cli mcp` server adds it to every such call, and no tool has a property for it.
public struct AgentStampOptions: ParsableArguments {
    @Flag(name: .long, help: .hidden)
    public var agentStamp = false

    public init() {}

    public var stamp: AgentStamp? { agentStamp ? AgentStamp() : nil }
}
