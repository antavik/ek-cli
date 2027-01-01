import Foundation
import Testing

/// A command line ek-cli must refuse before asking macOS for Calendar or Reminders, and a phrase of its error.
///
/// Where access is already granted, a broken check would let the command reach the store. That stays harmless: the
/// tests give a command no time to get access (see `environment`), and every line names something that isn't there,
/// so even then a command could change and show nothing.
struct Refusal: CustomTestStringConvertible, Sendable {
    let arguments: [String]
    let phrase: String

    var testDescription: String { arguments.joined(separator: " ") }

    private static let newEvent = ["event", "add", "--calendar", "no-such-calendar", "--title", "t"]

    static let all: [Refusal] = [
        // Nobody at a terminal to ask (these runs have none), and no `--yes`: no delete.
        Refusal(arguments: ["event", "delete", "no-such-event"], phrase: "pass --yes to delete"),
        Refusal(arguments: ["reminder", "delete", "no-such-reminder"], phrase: "pass --yes to delete"),
        Refusal(arguments: ["calendar", "delete", "no-such-calendar"], phrase: "pass --yes to delete"),
        Refusal(arguments: newEvent + ["--start", "garbage", "--end", "10am"], phrase: "Invalid --start date format"),
        Refusal(
            arguments: ["event", "update", "no-such-event", "--alarms", "10", "--add-alarms", "5"],
            phrase: "not both"),
        Refusal(
            arguments: newEvent + ["--start", "10am", "--end", "11am", "--recurrence-interval", "2"],
            phrase: "need --recurrence-frequency"),
        Refusal(
            arguments: newEvent + ["--start", "10am", "--end", "11am", "--travel-time", "abc"],
            phrase: "Invalid --travel-time value"),
        Refusal(
            arguments: ["calendar", "update", "no-such-calendar", "--color", "garbage"],
            phrase: "Invalid --color value"),
        // An unset shell variable must not widen to every calendar, or report a week without any calendar as free.
        Refusal(arguments: ["event", "list", "--calendar", "", "--fields", "id"], phrase: "names no calendar"),
        Refusal(arguments: ["free", "--calendar", ""], phrase: "names no calendar"),
        // `--to` includes its day, so the day before `--from` is the nearest one too early.
        Refusal(
            arguments: [
                "event", "list", "--calendar", "no-such-calendar", "--from", "2026-02-02", "--to", "2026-02-01",
            ],
            phrase: "--to is earlier than --from"),
        Refusal(
            arguments: ["reminder", "add", "--list", "no-such-list", "--title", "t", "--priority", "high"],
            phrase: "Invalid --priority value"),
        Refusal(
            arguments: ["next", "--calendar", "no-such-calendar", "--count", "0"],
            phrase: "--count must be a positive integer"),
    ]
}

/// The program as a script or an agent meets it, as far as that goes without Calendar or Reminders: what it refuses,
/// how it says so, and the aliases it keeps in its config. Every command runs with a home directory of its own.
@Suite("ek-cli as a program, without Calendar access")
final class CLIContractTests {
    private let home: URL

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    /// `CFFIXED_USER_HOME` is what moves the config: Foundation looks the home directory up without `HOME`. The time
    /// limit, a microsecond, is shorter than macOS takes to answer even where access is granted, so a command that
    /// asks for access times out, never reaches a store, and fails the test that expected another error.
    private var environment: [String: String] {
        ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "EK_CLI_ACCESS_TIMEOUT": "0.000001"]
    }

    private var configFile: URL {
        home.appendingPathComponent(".config/ek-cli/config.json")
    }

    // MARK: - Refusals

    @Test("refuses before it asks for access", arguments: Refusal.all)
    func refusesBeforeAskingForAccess(_ refusal: Refusal) throws {
        let run = try runEkcli(refusal.arguments, environment: environment)

        #expect(run.status == 1, "\(run)")
        #expect(run.stderr.isEmpty, "an error belongs on stdout, where the result is read.\n\(run)")
        #expect(run.stdout.hasSuffix("\n") && !run.stdout.dropLast().contains("\n"), "not one line.\n\(run)")
        let payload = try run.payload()
        #expect(payload["status"] as? String == "error", "\(run)")
        let message = payload["error"] as? String ?? ""
        #expect(message.contains(refusal.phrase), "not the error about \"\(refusal.phrase)\".\n\(run)")
    }

    /// A name is an alias first and a calendar's title second. With aliases that can't be read it could be either, so
    /// the command must stop and not go on to find a calendar of that title, which may be another one.
    @Test(
        "refuses a calendar name while the config can't be read",
        arguments: [
            ["event", "add", "--calendar", "no-such-calendar", "--title", "t", "--start", "10am", "--end", "11am"],
            ["event", "list", "--calendar", "no-such-calendar"],
            ["free", "--calendar", "no-such-calendar"],
            ["reminder", "add", "--list", "no-such-list", "--title", "t"],
            ["reminder", "list", "--list", "no-such-list"],
            ["calendar", "update", "no-such-calendar", "--title", "t"],
            ["calendar", "delete", "no-such-calendar", "--dry-run"],
        ])
    func refusesANameWhileTheConfigIsUnreadable(_ arguments: [String]) throws {
        try FileManager.default.createDirectory(
            at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: configFile)

        let run = try runEkcli(arguments, environment: environment)

        #expect(run.status == 1, "\(run)")
        let message = try run.payload()["error"] as? String ?? ""
        #expect(message.contains("Cannot read ~/.config/ek-cli/config.json"), "\(run)")
    }

    // MARK: - Aliases

    /// The alias written by hand first shows that this test's home config is read before `alias set` writes to any.
    @Test("keeps aliases in the config: set, list, remove")
    func keepsAliasesInTheConfig() throws {
        try FileManager.default.createDirectory(
            at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"aliases":{"probe":"PROBE-ID"}}"#.utf8).write(to: configFile)
        try #require(try aliases() == ["probe": "PROBE-ID"], "ek-cli doesn't read the config of the test's home")

        let set = try runEkcli(["alias", "set", "work", "CALENDAR-ID"], environment: environment)
        #expect(set.status == 0, "\(set)")
        #expect(try aliases() == ["probe": "PROBE-ID", "work": "CALENDAR-ID"])

        let removed = try runEkcli(["alias", "remove", "work"], environment: environment)
        #expect(removed.status == 0, "\(removed)")
        #expect(try aliases() == ["probe": "PROBE-ID"])

        let again = try runEkcli(["alias", "remove", "work"], environment: environment)
        #expect(again.status == 1, "\(again)")
        #expect(try again.payload()["error"] as? String == "Alias 'work' not found")
    }

    private func aliases() throws -> [String: String] {
        let run = try runEkcli(["alias", "list"], environment: environment)
        try #require(run.status == 0, "\(run)")
        let rows = try #require(try run.payload()["aliases"] as? [[String: String]], "\(run)")
        #expect(try run.payload()["count"] as? Int == rows.count, "\(run)")
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in row["name"].map { ($0, row["id"] ?? "") } })
    }
}
