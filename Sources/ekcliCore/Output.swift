import ArgumentParser
import Foundation

/// Consistent formatting for all CLI output: valid JSON by default, or CSV or text (see `format(_:)`).
public struct CommandOutput {
    private let data: [String: Any]

    private init(_ data: [String: Any]) {
        self.data = data
    }

    public static func success(_ data: [String: Any]) -> CommandOutput {
        var output = data
        if output["status"] == nil {
            output["status"] = "success"
        }
        return CommandOutput(output)
    }

    public static func error(_ message: String) -> CommandOutput {
        return CommandOutput([
            "status": "error",
            "error": message,
        ])
    }

    /// The CLI exits non-zero for an error response, so `ek-cli event delete … && next-step` stops after a refusal.
    public var isError: Bool { data["status"] as? String == "error" }

    /// On one line unless pretty: most output goes to a script or a model, which pays for indentation without using it.
    private func jsonData(_ format: OutputFormat) throws -> Data {
        // Detached-occurrence IDs carry `/RID=…` and URLs have slashes; `\/` is valid JSON but copies as a wrong ID.
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        if format == .prettyJSON { options.insert(.prettyPrinted) }
        let object = format == .sparseJSON ? data.mapValues(Self.withoutEmptyFields) : data
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }

    /// Drops null and empty-list fields at any depth. Called per top-level value, so an empty listing keeps its list.
    private static func withoutEmptyFields(_ value: Any) -> Any {
        if let record = value as? [String: Any] {
            return record.compactMapValues { field -> Any? in
                field is NSNull || (field as? [Any])?.isEmpty == true ? nil : withoutEmptyFields(field)
            }
        }
        if let list = value as? [Any] { return list.map(withoutEmptyFields) }
        return value
    }

    public func toJSON() -> String {
        json(.json)
    }

    private func json(_ format: OutputFormat) -> String {
        do {
            return String(data: try jsonData(format), encoding: .utf8)
                ?? "{\"error\":\"Failed to encode JSON\"}"
        } catch {
            return "{\"error\":\"JSON serialization failed: \(error.localizedDescription)\",\"status\":\"error\"}"
        }
    }

    public func toDictionary() -> [String: Any] {
        guard
            let data = toJSON().data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return dict
    }

    /// CSV and text derive their fields from the same dictionary as `toJSON()`, so fields added to `eventToDict`,
    /// `reminderToDict` and the like can't lag behind JSON.
    public func format(_ format: OutputFormat) -> String {
        switch format {
        case .json, .prettyJSON, .sparseJSON: return json(format)
        case .csv: return OutputFormatter.csv(from: data)
        case .text: return OutputFormatter.text(from: data)
        }
    }

    /// Writes the output in `format` and a newline: the bytes `print(format(_:))` would write, but JSON goes out as
    /// serialized, without the String copy of a large listing that `toJSON()` makes.
    public func write(_ format: OutputFormat, to stream: UnsafeMutablePointer<FILE> = stdout) {
        if format.isJSON, let json = try? jsonData(format) {
            json.withUnsafeBytes { _ = fwrite($0.baseAddress, 1, $0.count, stream) }
        } else {
            // CSV, text, and the error string toJSON() falls back to.
            var text = self.format(format)
            text.withUTF8 { _ = fwrite($0.baseAddress, 1, $0.count, stream) }
        }
        fputc(0x0A, stream)
    }
}

// MARK: - OutputFormat

public enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
    case json
    case prettyJSON = "json-pretty"
    /// JSON for the MCP server's model, which pays for every character: below the top level a field that is null or
    /// an empty list is left out, and the records are lighter (`EventKitManager.init`). Not in the help, since a
    /// script is better off with records of one shape.
    case sparseJSON = "json-sparse"
    case csv, text

    public static var allValueStrings: [String] { Self.allCases.filter { $0 != .sparseJSON }.map(\.rawValue) }

    var isJSON: Bool { self == .json || self == .prettyJSON || self == .sparseJSON }
}

// MARK: - TimeFormat

/// How timestamps are rendered (ekctl issue #3). RFC 3339 is the default so existing consumers are untouched; `compact`
/// is opt-in for jq, whose `strptime` parses `%z` (`+1100`) but not the colon-separated `%:z` (`+11:00`).
public enum TimeFormat: String, CaseIterable, ExpressibleByArgument {
    /// Colon-separated offset, `Z` for UTC: `2026-03-09T16:00:00+11:00`.
    case rfc3339
    /// Compact offset, never `Z`: `2026-03-09T16:00:00+1100`. UTC renders as `+0000` so `%z` parsers always get digits.
    case compact

    public static var allValueStrings: [String] { Self.allCases.map(\.rawValue) }

    /// `DateFormatter` pattern: `XXXXX` emits colon offsets and `Z`, lowercase `xxxx` compact offsets and `+0000`.
    public var dateFormatPattern: String {
        switch self {
        case .rfc3339: return "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        case .compact: return "yyyy-MM-dd'T'HH:mm:ssxxxx"
        }
    }
}

public struct OutputFormatOptions: ParsableArguments {
    @Option(
        name: .long,
        help:
            "Output format: json (default, on one line), json-pretty (indented for reading), csv, or text. CSV and text auto-discover fields from the JSON dictionary, so new fields appear without code changes."
    )
    public var format: OutputFormat = .json

    @Option(
        name: .long,
        help:
            "Timestamp rendering: rfc3339 (default, +11:00 offsets) or compact (+1100 offsets, parseable by jq strptime's %z)."
    )
    public var timeFormat: TimeFormat = .rfc3339

    public init() {}

    var isForModel: Bool { format == .sparseJSON }
}

// MARK: - Formatters (CSV / text)

enum OutputFormatter {
    /// CSV: pick the primary list/item in the dict, flatten each row (nested objects → dot notation, nested arrays →
    /// JSON-encoded cell), then emit `header\r\nrow\r\nrow…` with RFC 4180 escaping.
    static func csv(from data: [String: Any]) -> String {
        let rows = primaryRows(in: data).map { flatten($0) }
        guard !rows.isEmpty else { return "" }

        let keys = collectKeys(from: rows)
        let header = keys.map(csvEscape).joined(separator: ",")
        let body = rows.map { row -> String in
            let line = keys.map { csvCell(row[$0]) }.joined(separator: ",")
            // An empty cell in the only column (`--fields dueDate`, no due date) would be a blank line, which CSV
            // readers skip. Quoted, it stays a row.
            return line.isEmpty ? "\"\"" : line
        }
        return ([header] + body).joined(separator: "\r\n")
    }

    /// Text: the same rows as CSV, each a block of `key: value` lines, separated by a blank line. Values are fully
    /// escaped so third-party text (titles, notes) can't add lines, forge records or drive the terminal.
    static func text(from data: [String: Any]) -> String {
        let rows = primaryRows(in: data).map { flatten($0) }
        guard !rows.isEmpty else { return "" }

        let blocks = rows.map { row -> String in
            row.keys.sorted().map { key in
                "\(key): \(escapeControls(stringify(row[key])))"
            }.joined(separator: "\n")
        }
        return blocks.joined(separator: "\n\n")
    }

    // MARK: - Row detection

    static func primaryRows(in data: [String: Any]) -> [[String: Any]] {
        let listKeys = ["events", "reminders", "calendars", "aliases", "slots", "results"]
        for key in listKeys {
            if let list = data[key] as? [[String: Any]] { return list }
        }
        let itemKeys = ["event", "reminder", "calendar", "alias"]
        for key in itemKeys {
            if let item = data[key] as? [String: Any] { return [item] }
        }
        return [data]
    }

    // MARK: - Flatten

    /// Lifts nested `[String: Any]` into dot-notated keys. Nested arrays stay as-is and are JSON-encoded into a single
    /// cell by `stringify`: that preserves the data for round-tripping in one row, and keeps the raw leaf type
    /// visible to the CSV formula guard.
    static func flatten(_ dict: [String: Any], prefix: String = "") -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in dict {
            let fullKey = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let nested = value as? [String: Any] {
                for (nk, nv) in flatten(nested, prefix: fullKey) {
                    result[nk] = nv
                }
            } else {
                result[fullKey] = value
            }
        }
        return result
    }

    static func collectKeys(from rows: [[String: Any]]) -> [String] {
        var keys: Set<String> = []
        for row in rows {
            for key in row.keys { keys.insert(key) }
        }
        return keys.sorted()
    }

    // MARK: - Stringification

    static func stringify(_ value: Any?) -> String {
        guard let value = value else { return "" }
        if value is NSNull { return "" }
        if let b = value as? Bool { return b ? "true" : "false" }
        if let s = value as? String { return s }
        if let array = value as? [Any] { return jsonEncode(array) }
        if let n = value as? NSNumber {
            // A Bool in an NSNumber is handled above; whole ints print without the `.0` that `doubleValue` would add.
            if CFNumberIsFloatType(n) {
                return "\(n.doubleValue)"
            }
            return "\(n.int64Value)"
        }
        return "\(value)"
    }

    static func jsonEncode(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
            let str = String(data: data, encoding: .utf8)
        else { return String(describing: value) }
        return str
    }

    // MARK: - Control-character escaping

    /// Rewrites C0/C1 controls, DEL, U+2028/U+2029 and the bidi embedding / override / isolate scalars as visible
    /// escapes (`\n`, `\r`, `\t`, otherwise `\uXXXX`); `keepingTabsAndLineBreaks` leaves TAB, LF and CR as they are.
    /// Event text comes from whoever sent the invitation, so it must not break lines, reorder the display or send
    /// terminal escape sequences. Existing backslashes are left alone: the output is for reading, not for
    /// unescaping. `\uXXXX` is also a valid JSON escape, so JSON-encoded array cells still parse after escaping.
    static func escapeControls(_ s: String, keepingTabsAndLineBreaks: Bool = false) -> String {
        func escapes(_ scalar: Unicode.Scalar) -> Bool {
            needsEscape(scalar)
                && !(keepingTabsAndLineBreaks && (scalar == "\n" || scalar == "\r" || scalar == "\t"))
        }
        // Almost every value has nothing to escape; hand it back without rebuilding it.
        guard s.unicodeScalars.contains(where: escapes) else { return s }
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            guard escapes(scalar) else {
                out.append(scalar)
                continue
            }
            let escaped: String
            switch scalar {
            case "\n": escaped = "\\n"
            case "\r": escaped = "\\r"
            case "\t": escaped = "\\t"
            default:
                let hex = String(scalar.value, radix: 16, uppercase: true)
                escaped = "\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
            }
            out.append(contentsOf: escaped.unicodeScalars)
        }
        return String(out)
    }

    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028...0x2029, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    // MARK: - CSV cells (formula guard + RFC 4180)

    /// One CSV data cell. Strings whose first non-whitespace scalar is `=`, `+`, `-` or `@` get a leading `'` so a
    /// spreadsheet shows them as text instead of running them as a formula (CWE-1236). The guard looks at the raw
    /// value, so numbers (`-1`) and JSON-encoded arrays are never prefixed. Tab/CR/LF stay real (inside a quoted
    /// cell); other controls are escaped.
    static func csvCell(_ value: Any?) -> String {
        var text = escapeControls(stringify(value), keepingTabsAndLineBreaks: true)
        if let raw = value as? String, startsLikeFormula(raw) {
            text = "'" + text
        }
        return csvEscape(text)
    }

    private static func startsLikeFormula(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first(where: { !$0.properties.isWhitespace }) else {
            return false
        }
        return first == "=" || first == "+" || first == "-" || first == "@"
    }

    // MARK: - CSV escaping (RFC 4180)

    /// Quotes and doubles per unicode scalar, not per `Character`: a CRLF pair or a `"` followed by a combining mark
    /// is one Character, which `String.contains` / `replacingOccurrences` would not match, but a spreadsheet still
    /// reads the bare `"`, CR or LF.
    static func csvEscape(_ s: String) -> String {
        var needsQuotes = false
        var hasQuote = false
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"":
                needsQuotes = true
                hasQuote = true
            case ",", "\n", "\r":
                needsQuotes = true
            default:
                break
            }
        }
        guard needsQuotes else { return s }
        // Only a `"` changes the body, so other cells are just wrapped.
        guard hasQuote else { return "\"" + s + "\"" }
        var body = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            if scalar == "\"" { body.append(scalar) }
            body.append(scalar)
        }
        return "\"" + String(body) + "\""
    }
}

// MARK: - ExitCode Extension

extension ExitCode {
    public static let permissionDenied = ExitCode(rawValue: 2)
}
