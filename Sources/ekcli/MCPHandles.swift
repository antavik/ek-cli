import CryptoKit
import Foundation
import ekcliCore

/// Short names for the IDs of events and reminders, for a model.
///
/// An event's ID is some 70 characters, which a model reads and writes a token a digit: in a listing the IDs cost more
/// than all else together. So the server shows a six-letter handle instead, and puts the ID back when a call passes it.
///
/// A handle is made from the ID alone, not counted up: a running number would restart with the server, and `e2` in
/// yesterday's chat would be today's second event, a delete of the wrong one. Made from the ID, it is the same in every
/// run. From an earlier run the server knows only the handles whose records it has shown again and refuses the rest
/// until then; the odds that one of those is something else's handle here are one in 300 million per ID it knows.
///
/// The table is never cut down, since a dropped handle would fail in the middle of a chat. An entry is about 100 bytes.
///
/// Calendars keep their IDs: they are few, a user may want one for an alias, and a calendar can be named by its title.
struct IDHandles {
    enum Kind: String {
        case event, reminder
    }

    private var known: [String: (id: String, kind: Kind)] = [:]

    static let length = 6

    /// The handle of `id`, which is known from now on.
    mutating func handle(for id: String, _ kind: Kind) -> String {
        let handle = Self.letters(of: id)
        // Another ID has these letters already. This one keeps its ID, which a call takes as well.
        if let entry = known[handle], entry.id != id { return id }
        known[handle] = (id, kind)
        return handle
    }

    /// The ID a value of a call stands for. Anything not shaped like a handle is taken for an ID and passed on, so
    /// an ID from elsewhere works as before. Capitals and blanks around a handle are a slip in copying it.
    func id(for text: String, _ kind: Kind) throws -> String {
        let handle = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard Self.isHandle(handle) else { return text }
        guard let entry = known[handle] else {
            throw ToolArgumentError(
                message: "No \(kind.rawValue) is known as \(handle). Call `\(kind.rawValue)_list` and use an `id` "
                    + "from its answer.")
        }
        guard entry.kind == kind else {
            throw ToolArgumentError(
                message: "\(handle) is the `id` of \(entry.kind.article), not of \(kind.article).")
        }
        return entry.id
    }

    /// Lowercase letters alone: no ID of EventKit's is.
    static func isHandle(_ text: String) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy { (0x61...0x7A).contains($0) }
    }

    /// Letters that depend on every character of `id`, the same in every run.
    private static func letters(of id: String) -> String {
        String(SHA256.hash(data: Data(id.utf8)).prefix(length).map { Character(UnicodeScalar(0x61 + $0 % 26)) })
    }
}

extension IDHandles.Kind {
    fileprivate var article: String { self == .event ? "an event" : "a reminder" }
}

// MARK: - An answer

extension IDHandles {
    /// What a command printed, with the ID of each of its records replaced by a handle. `called` is the ID the call
    /// named and the handle it was named by, if it was.
    ///
    /// The answer is printed again as the command printed it, key for key. What isn't an answer of the command,
    /// such as a complaint of the parser's, is left as it is.
    mutating func shortening(_ text: String, _ kind: Kind, called: (id: String, handle: String)? = nil) -> String {
        guard var answer = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            return text
        }
        // A record is a value of the answer or one of a list: `event`, `events`, `wouldDelete`, `alsoAffected`. The
        // calendar a record is in is a level further down and keeps its ID.
        for (key, value) in answer {
            if let records = value as? [[String: Any]] {
                answer[key] = records.map { named($0, kind) }
            } else if let record = value as? [String: Any] {
                answer[key] = named(record, kind)
            } else if let called, let message = value as? String {
                // An `error`, or a `deletedEventID`: it should name the record as the model did.
                answer[key] = naming(called, in: message, kind)
            }
        }
        return CommandOutput.success(answer).format(.sparseJSON)
    }

    private mutating func named(_ record: [String: Any], _ kind: Kind) -> [String: Any] {
        guard let id = record["id"] as? String, !id.isEmpty else { return record }
        return record.merging(["id": handle(for: id, kind)]) { $1 }
    }

    /// `message` with the called ID replaced by its handle. An occurrence that was moved on its own has the ID of
    /// its series and `/RID=` with a number: that is another record, with a handle of its own.
    private mutating func naming(_ called: (id: String, handle: String), in message: String, _ kind: Kind) -> String {
        var named = ""
        var rest = message[...]
        while let found = rest.range(of: called.id) {
            var end = found.upperBound
            let suffix = rest[end...]
            if suffix.hasPrefix("/RID=") {
                end = suffix.dropFirst(5).prefix { ("0"..."9").contains($0) }.endIndex
            }
            let id = String(rest[found.lowerBound..<end])
            named += rest[..<found.lowerBound] + (id == called.id ? called.handle : handle(for: id, kind))
            rest = rest[end...]
        }
        return named + rest
    }
}
