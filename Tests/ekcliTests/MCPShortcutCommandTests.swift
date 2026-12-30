import ArgumentParser
import MCP
import XCTest
import ekcliCore

@testable import ekcli

/// The commands that are not tools because another tool does the same, and that it does: a client must lose nothing.
final class MCPShortcutCommandTests: MCPToolTestCase {
    /// `MCPToolsTests.testEveryCommandExceptSetupServerAndShortcutsHasATool` pins the list and that none is a tool.
    func testEveryShortcutIsACommand() {
        let commands = Set(leafCommands(under: Ekcli.self).map(\.path))
        for shortcut in CommandTool.shortcuts {
            // A name no command has any more would hide nothing, without a word.
            XCTAssertTrue(commands.contains(shortcut.joined(separator: " ")), "no command \(shortcut)")
        }
    }

    func testEventListSaysHowToAskForOneDay() throws {
        XCTAssertEqual(
            try tool("event_list").tool.description,
            """
            List events that overlap a date range (default: today and the 6 days after it).

            For today alone pass `days` 1; for tomorrow also pass `from` tomorrow. An event that began earlier \
            and runs into the range is listed too: it counts for those days.

            Pass `include` only for what the user asks about: a detail without a value is left out, and \
            attendees are long. `event_show` with `include` has their addresses.
            """)
    }

    // MARK: - The calls that stand for them

    func testCallForTomorrowIsEventListWithOneDayFromTomorrow() throws {
        let command = try parsed(ListEvents.self, "event_list", ["from": "tomorrow", "days": "1"])
        XCTAssertEqual(command.days, 1)
        XCTAssertEqual(command.from, "tomorrow")
        XCTAssertNil(command.to)
    }

    func testEventListHasEveryPropertyTheShortcutsHave() throws {
        let list = Set(try tool("event_list").properties().keys)
        XCTAssertTrue(list.isSuperset(of: ["calendar", "search", "availability", "include", "fields"]))
        for command: ParsableCommand.Type in [Today.self, Tomorrow.self] {
            let options = properties(of: command)
            XCTAssertTrue(list.isSuperset(of: options), "\(command): \(options.subtracting(list))")
        }
        let update = Set(try tool("reminder_save").properties().keys)
        // But for the options that shape the answer, which no tool that changes something offers.
        let complete = properties(of: CompleteReminder.self).subtracting(CommandTool.recordOptions)
        XCTAssertTrue(update.isSuperset(of: complete), "\(complete.subtracting(update))")
    }

    // MARK: - The ranges

    /// Moments on ordinary days, on both days of a clock change and next to them, in zones on both sides of UTC.
    private static let moments: [(zone: String, time: String)] = [
        ("America/New_York", "2026-02-10T00:00:00"), ("America/New_York", "2026-02-10T23:59:59"),
        ("America/New_York", "2026-03-07T12:00:00"), ("America/New_York", "2026-03-08T01:30:00"),
        ("America/New_York", "2026-03-08T12:00:00"), ("America/New_York", "2026-10-31T12:00:00"),
        ("America/New_York", "2026-11-01T12:00:00"), ("Europe/Berlin", "2026-03-28T23:30:00"),
        ("Europe/Berlin", "2026-03-29T04:00:00"), ("Asia/Kolkata", "2026-12-31T18:00:00"),
        ("Pacific/Auckland", "2026-04-04T12:00:00"), ("UTC", "2026-06-15T12:00:00"),
        // No midnight on 2026-09-06 here: the clock goes from 00:00 to 01:00.
        ("America/Santiago", "2026-09-04T12:00:00"), ("America/Santiago", "2026-09-05T12:00:00"),
        ("America/Santiago", "2026-09-06T12:00:00"),
    ]

    func testOneDayFromTomorrowIsTheRangeOfTomorrow() throws {
        for (zone, time) in Self.moments {
            let (calendar, now) = try moment(zone, time)
            let tomorrow = DateRanges.tomorrow(now: now, calendar: calendar)
            let start = try XCTUnwrap(DateParsing.parse("tomorrow", now: now, calendar: calendar))
            let end = DateRanges.nextWindow(now: start, days: 1, calendar: calendar).end
            XCTAssertEqual(start, tomorrow.start, "start, \(zone) \(time)")
            XCTAssertEqual(end, tomorrow.end, "end, \(zone) \(time)")
        }
    }

    // MARK: - Helpers

    private func parsed<Command: ParsableCommand>(
        _: Command.Type, _ name: String, _ arguments: [String: Value]
    ) throws -> Command {
        let argv = try tool(name).commandLine(arguments)
        return try XCTUnwrap(try Ekcli.parseAsRoot(argv) as? Command, "\(argv)")
    }

    /// Every option the help of a command names, as a property, without the ones no tool has.
    private func properties(of command: ParsableCommand.Type) -> Set<String> {
        let names = command.helpMessage(columns: 300).matches(of: #/--([a-z][a-z0-9-]*)/#)
        return Set(names.map { $0.1.replacingOccurrences(of: "-", with: "_") })
            .subtracting(["format", "time_format", "help", "version"])
    }

    private func moment(_ zone: String, _ time: String) throws -> (Calendar, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        let now = try XCTUnwrap(DateParsing.parse(time, now: Date(), calendar: calendar), "\(zone) \(time)")
        return (calendar, now)
    }
}
