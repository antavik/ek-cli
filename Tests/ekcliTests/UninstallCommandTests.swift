import Foundation
import XCTest

@testable import ekcliCore

/// What only the program itself shows about `ek-cli uninstall`: its options, exit status and what it prints. What is
/// removed and what stays is covered by `SkillUninstallerTests`.
///
/// User scope only: with `--scope project` the program would act on the directory the tests run in.
final class UninstallCommandTests: MCPInstallerTestCase {
    private var skillsFolder: URL { home.appendingPathComponent(".claude/skills") }
    private var skillFolder: URL { skillsFolder.appendingPathComponent("ek-cli") }
    private var skillFile: URL { skillFolder.appendingPathComponent("SKILL.md") }

    // MARK: - Choosing agents

    func testNoAgentIsAnErrorThatSuggestsADryRun() throws {
        let (status, payload) = try runForPayload(["uninstall"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
        let error = try XCTUnwrap(payload["error"] as? String)
        XCTAssertTrue(error.contains("`ek-cli uninstall --agent all --dry-run`"), error)
    }

    func testAllStandsForEverySupportedAgent() throws {
        let (status, payload) = try runForPayload(["uninstall", "--agent", "all", "--dry-run"])
        XCTAssertEqual(status, 0)
        XCTAssertEqual(try actions(payload), Array(repeating: "absent", count: 6))
        XCTAssertEqual(payload["dryRun"] as? Bool, true)
        XCTAssertEqual(payload["scope"] as? String, "user")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: home.path), [], "created in the home")
    }

    func testUnknownAgentIsAUsageError() throws {
        // A program without the command refuses every command line, so one that differs only in the agent must work.
        XCTAssertEqual(try runForPayload(["uninstall", "--agent", "claude", "--dry-run"]).status, 0)

        let result = try run(["uninstall", "--agent", "nonsense", "--dry-run"])
        XCTAssertEqual(result.status, 64, "a usage error, not a crash")
        XCTAssertTrue(result.stdout.isEmpty, "nothing belongs on stdout: \(Self.string(result.stdout))")
    }

    // MARK: - Uninstalling

    func testUninstallRemovesWhatInstallWrote() throws {
        XCTAssertEqual(try runForPayload(["install", "--agent", "claude"]).status, 0)
        XCTAssertTrue(exists(skillFile), "install wrote no skill to remove")

        let preview = try runForPayload(["uninstall", "--agent", "claude", "--dry-run"])
        XCTAssertEqual(preview.status, 0)
        XCTAssertEqual(try actions(preview.payload), ["would-uninstall"])
        XCTAssertTrue(exists(skillFile), "a dry run removed the skill")

        let removal = try runForPayload(["uninstall", "--agent", "claude"])
        XCTAssertEqual(removal.status, 0)
        XCTAssertEqual(try actions(removal.payload), ["uninstalled"])
        XCTAssertEqual(removal.payload["dryRun"] as? Bool, false)
        XCTAssertFalse(exists(skillFile))
        XCTAssertFalse(exists(skillFolder))
        XCTAssertTrue(exists(skillsFolder), "the skills folder is not ek-cli's to remove")

        let again = try runForPayload(["uninstall", "--agent", "claude"])
        XCTAssertEqual(again.status, 0)
        XCTAssertEqual(try actions(again.payload), ["absent"])
    }

    func testFailedRowFailsTheCommandButNotTheOtherRows() throws {
        try write("not a folder\n", to: skillFolder)

        let (status, payload) = try runForPayload(["uninstall", "--agent", "claude", "--agent", "codex"])
        XCTAssertEqual(status, 1)
        XCTAssertEqual(payload["status"] as? String, "error")
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 2)
        // By agent: rows come in ek-cli's order of agents, not the command line's.
        let action = { (agent: String) in rows.first { $0["agent"] as? String == agent }?["action"] as? String }
        XCTAssertEqual(action("claude"), "failed")
        XCTAssertEqual(action("codex"), "absent")
    }

    // MARK: - Help

    func testHelpNamesTheOptions() throws {
        let result = try run(["uninstall", "--help"])
        XCTAssertEqual(result.status, 0, Self.string(result.stderr))
        let help = Self.string(result.stdout)
        for option in ["--agent", "--scope", "--dry-run"] {
            XCTAssertTrue(help.contains(option), "no \(option) in:\n\(help)")
        }
    }

    // MARK: - Helpers

    /// Runs the built program. The environment is all it gets, so it sees only the temp home and an empty `PATH`.
    private func run(_ arguments: [String]) throws -> ProcessResult {
        try XCTUnwrap(
            ProcessRunner.run(
                builtProgram, arguments: arguments,
                environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": bin.path], timeout: 30),
            "didn't start, or didn't end in time")
    }

    private func runForPayload(_ arguments: [String]) throws -> (status: Int32, payload: [String: Any]) {
        let result = try run(arguments)
        let printed = "stdout: \(Self.string(result.stdout))\nstderr: \(Self.string(result.stderr))"
        let payload = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any]
        return (result.status, try XCTUnwrap(payload, "no JSON object on stdout for \(arguments)\n\(printed)"))
    }

    /// The action of each row, in the order printed.
    private func actions(_ payload: [String: Any]) throws -> [String?] {
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]], "no results in \(payload)")
        return rows.map { $0["action"] as? String }
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}
