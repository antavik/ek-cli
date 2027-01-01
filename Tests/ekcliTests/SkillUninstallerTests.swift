import Foundation
import XCTest

@testable import ekcliCore

final class SkillUninstallerTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var project: URL!
    private let skill = Data("---\nname: ek-cli\n---\nbundled\n".utf8)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory
            .appendingPathComponent("ek-cli-skill-uninstall-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        home = root.appendingPathComponent("home")
        project = root.appendingPathComponent("project")
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        try files.createDirectory(at: project, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? files.removeItem(at: root)
    }

    // MARK: - Removing SKILL.md

    func testIdenticalSkillIsRemovedWithItsFolder() throws {
        let file = try install(.claude)

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertEqual(result.agent, .claude)
        XCTAssertEqual(result.path, file)
        XCTAssertNil(result.backupPath)
        XCTAssertNil(result.error)
        XCTAssertNil(result.note)
        XCTAssertFalse(exists(file))
        XCTAssertFalse(exists(folder(.claude)))
        XCTAssertTrue(exists(skills(.claude)), "the skills folder is not ek-cli's to remove")
    }

    func testNothingInstalledIsAbsentForEveryAgent() throws {
        let before = try listing()
        for dryRun in [true, false] {
            let results = uninstall(SkillAgent.allCases, dryRun: dryRun)
            XCTAssertEqual(results.map(\.agent), SkillAgent.allCases)
            XCTAssertEqual(results.map(\.action), SkillAgent.allCases.map { _ in .absent })
            XCTAssertEqual(results.compactMap(\.error), [])
            XCTAssertEqual(results.compactMap(\.note), [])
        }
        XCTAssertEqual(try listing(), before)
    }

    /// Nothing is to be removed, so it doesn't matter that Codex's folder can't be written or that Pi has no folder.
    func testFolderWithoutSkillFileIsAbsentAndUntouched() throws {
        try makeDirectory(folder(.codex))
        try setMode(0o555, of: folder(.codex))
        defer { try? setMode(0o755, of: folder(.codex)) }
        try write("old", to: folder(.claude) + "/SKILL.md.20260101-000000.bak")
        try write("a file\n", to: skills(.pi))
        let before = try listing()

        for dryRun in [true, false] {
            let results = uninstall([.codex, .claude, .pi], dryRun: dryRun)
            XCTAssertEqual(results.map(\.action), [.absent, .absent, .absent], "dryRun: \(dryRun)")
            XCTAssertEqual(results.compactMap(\.error), [], "dryRun: \(dryRun)")
            XCTAssertEqual(results.compactMap(\.note), [], "dryRun: \(dryRun)")
        }
        XCTAssertEqual(try listing(), before)
    }

    func testEditedSkillIsKeptAsBackup() throws {
        let file = installer().skillFile(for: .claude, scope: .user)
        try write("edited\n", to: file.path)
        let backup = ConfigFile.backupLocation(for: file, now: now).path

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertEqual(result.backupPath, backup)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.note, keptNote(.claude, count: 1))
        XCTAssertEqual(files.contents(atPath: backup), Data("edited\n".utf8))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder(.claude)), [(backup as NSString).lastPathComponent])
    }

    func testReinstallAfterUninstall() throws {
        let file = try install(.claude)
        XCTAssertEqual(try uninstallOne(.claude).action, .uninstalled)

        XCTAssertEqual(try install(.claude), file)
        XCTAssertEqual(files.contents(atPath: file), skill)
    }

    // MARK: - Other items in the folder

    func testOlderBackupIsNeverDeleted() throws {
        let file = try install(.claude)
        let backup = folder(.claude) + "/SKILL.md.20260101-000000.bak"
        try write("older\n", to: backup)

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.backupPath)
        XCTAssertEqual(result.note, keptNote(.claude, count: 1))
        XCTAssertFalse(exists(file))
        XCTAssertEqual(files.contents(atPath: backup), Data("older\n".utf8))
    }

    func testForeignItemsAreKeptAndCounted() throws {
        let file = try install(.claude)
        try write("mine\n", to: folder(.claude) + "/notes.txt")
        try write("nested\n", to: folder(.claude) + "/references/deep.md")
        try write("finder", to: folder(.claude) + "/.DS_Store")

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertEqual(result.note, keptNote(.claude, count: 2))
        XCTAssertFalse(exists(file))
        XCTAssertEqual(files.contents(atPath: folder(.claude) + "/notes.txt"), Data("mine\n".utf8))
        XCTAssertEqual(files.contents(atPath: folder(.claude) + "/references/deep.md"), Data("nested\n".utf8))
        XCTAssertTrue(exists(folder(.claude) + "/.DS_Store"), "removed only along with the folder")
    }

    func testFinderMetadataDoesNotKeepTheFolder() throws {
        try install(.claude)
        try write("finder", to: folder(.claude) + "/.DS_Store")

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.note)
        XCTAssertFalse(exists(folder(.claude)))
    }

    /// Once SKILL.md is gone the skill is uninstalled, whatever happens to its folder.
    func testFolderThatCannotBeRemovedIsOnlyNoted() throws {
        let file = try install(.claude)
        try setMode(0o555, of: skills(.claude))
        defer { try? setMode(0o755, of: skills(.claude)) }

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.error)
        let note = try XCTUnwrap(result.note)
        XCTAssertTrue(note.hasPrefix("Could not remove \(folder(.claude)): "), note)
        XCTAssertFalse(exists(file))
        XCTAssertTrue(exists(folder(.claude)))
    }

    // MARK: - Symbolic links

    /// Also at project scope: a link in a repository may lead anywhere, and removing the link alone is safe.
    func testLinkedFolderIsOnlyUnlinked() throws {
        let target = root.appendingPathComponent("elsewhere/shared").path
        try write("shared\n", to: target + "/SKILL.md")
        for scope in SkillScope.allCases {
            let link = folder(.claude, scope)
            try makeLink(at: link, to: target)

            let result = try uninstallOne(.claude, scope: scope)
            XCTAssertEqual(result.action, .uninstalled, "\(scope)")
            XCTAssertNil(result.backupPath, "\(scope)")
            XCTAssertEqual(result.note, linkNote(.claude, scope))
            XCTAssertFalse(exists(link), "\(scope)")
            XCTAssertEqual(files.contents(atPath: target + "/SKILL.md"), Data("shared\n".utf8), "\(scope)")
        }
    }

    func testDanglingFolderLinkIsRemoved() throws {
        try makeLink(at: folder(.claude), to: root.appendingPathComponent("missing").path)

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertEqual(result.note, linkNote(.claude))
        XCTAssertFalse(exists(folder(.claude)))
    }

    func testLinkedSkillFileIsUnlinkedAndItsTargetKept() throws {
        let target = root.appendingPathComponent("elsewhere/SKILL.md").path
        try write("someone else's\n", to: target)
        try makeLink(at: folder(.claude) + "/SKILL.md", to: target)

        let result = try uninstallOne(.claude)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.backupPath)
        XCTAssertFalse(exists(folder(.claude)))
        XCTAssertEqual(files.contents(atPath: target), Data("someone else's\n".utf8))

        try makeLink(at: folder(.claude) + "/SKILL.md", to: root.appendingPathComponent("missing").path)
        let dangling = try uninstallOne(.claude)
        XCTAssertEqual(dangling.action, .uninstalled)
        XCTAssertNil(dangling.error)
        XCTAssertFalse(exists(folder(.claude)))
    }

    func testProjectUninstallRefusesSkillsFolderOutsideTheProject() throws {
        let outside = root.appendingPathComponent("outside")
        try files.createDirectory(at: outside.appendingPathComponent("ek-cli"), withIntermediateDirectories: true)
        try skill.write(to: outside.appendingPathComponent("ek-cli/SKILL.md"))
        try makeLink(at: skills(.claude, .project), to: outside.path)
        let before = try listing()

        for dryRun in [true, false] {
            let result = try uninstallOne(.claude, scope: .project, dryRun: dryRun)
            XCTAssertEqual(result.action, .failed, "dryRun: \(dryRun)")
            XCTAssertEqual(
                result.error,
                "\(skills(.claude, .project)) leads outside the project (to \(outside.path)) through a symbolic link; "
                    + "ek-cli won't uninstall a project skill there.")
        }
        XCTAssertEqual(try listing(), before)
    }

    /// Only a link that leaves the project is refused, and the project itself may be reached through one.
    func testProjectUninstallAcceptsLinksInsideTheProject() throws {
        let linkedProject = root.appendingPathComponent("linked-project")
        try makeLink(at: linkedProject.path, to: project.path)
        project = linkedProject
        let file = try install(.codex, scope: .project)
        try makeLink(at: skills(.claude, .project), to: skills(.codex, .project))

        let result = try uninstallOne(.claude, scope: .project)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.error)
        XCTAssertFalse(exists(file))
    }

    // MARK: - Failures

    func testRegularFileInPlaceOfTheFolderFails() throws {
        try write("a file\n", to: folder(.claude))
        try assertFails(.claude, error: "\(folder(.claude)) exists but is not a directory.")
    }

    func testDirectoryInPlaceOfTheSkillFileFails() throws {
        let file = folder(.claude) + "/SKILL.md"
        try makeDirectory(file)
        try assertFails(.claude, error: "\(file) exists but is not a regular file.")
    }

    func testFolderWithoutWritePermissionFails() throws {
        try install(.claude)
        try setMode(0o555, of: folder(.claude))
        defer { try? setMode(0o755, of: folder(.claude)) }
        try assertFails(.claude, error: "Cannot write to \(folder(.claude)): permission denied.")
    }

    /// Removing a link changes the folder it is in, so that is the one that must be writable.
    func testLinkInSkillsFolderWithoutWritePermissionFails() throws {
        let target = root.appendingPathComponent("elsewhere").path
        try write("shared\n", to: target + "/SKILL.md")
        try makeLink(at: folder(.claude), to: target)
        try setMode(0o555, of: skills(.claude))
        defer { try? setMode(0o755, of: skills(.claude)) }
        try assertFails(.claude, error: "Cannot write to \(skills(.claude)): permission denied.")
    }

    /// "Can't look" must not read as "nothing there".
    func testFolderThatCannotBeLookedUpFailsRatherThanAbsent() throws {
        let file = try install(.claude)
        for closed in [skills(.claude), folder(.claude)] {
            try setMode(0o000, of: closed)
            defer { try? setMode(0o755, of: closed) }

            for dryRun in [true, false] {
                let result = try uninstallOne(.claude, dryRun: dryRun)
                XCTAssertEqual(result.action, .failed, "\(closed), dryRun: \(dryRun)")
                XCTAssertNotNil(result.error, "\(closed), dryRun: \(dryRun)")
            }
        }
        XCTAssertEqual(files.contents(atPath: file), skill)
    }

    func testRelativeEnvironmentPathFailsAsInstallDoes() throws {
        let environment = ["CLAUDE_CONFIG_DIR": "relative/dir"]
        let installed = installer(environment: environment)
            .install(agents: [.claude], scope: .user, dryRun: false)
        let expected = try XCTUnwrap(installed.first?.error)

        let result = try XCTUnwrap(uninstall([.claude], environment: environment).first)
        XCTAssertEqual(result.action, .failed)
        XCTAssertEqual(result.error, expected)
    }

    // MARK: - Dry run

    func testDryRunChangesNothing() throws {
        try install(.codex)
        try write("edited\n", to: folder(.claude) + "/SKILL.md")
        let target = root.appendingPathComponent("elsewhere").path
        try write("shared\n", to: target + "/SKILL.md")
        try makeLink(at: folder(.pi), to: target)
        let before = try listing()

        let results = uninstall([.codex, .claude, .pi], dryRun: true)
        XCTAssertEqual(results.map(\.action), [.wouldUninstall, .wouldUninstall, .wouldUninstall])
        XCTAssertEqual(results.compactMap(\.backupPath), [])
        XCTAssertEqual(results.compactMap(\.error), [])
        XCTAssertEqual(
            results.map(\.note),
            [nil, nil, "\(folder(.pi)) is a symbolic link; only the link would be removed."])
        XCTAssertEqual(try listing(), before)
    }

    // MARK: - Agents sharing a folder

    func testAgentsSharingAFolderReportTheSameOutcome() throws {
        let sharers: [SkillAgent] = [.codex, .antigravity, .antigravityIDE]
        let file = try install(.codex, scope: .project)

        let results = uninstall(sharers, scope: .project)
        XCTAssertEqual(results.map(\.agent), sharers)
        XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled, .uninstalled])
        XCTAssertEqual(results.compactMap(\.note), [], "every agent that shares the folder was chosen")
        XCTAssertFalse(exists(file))
    }

    func testAgentsSharingAFolderReportTheSameBackupAndNote() throws {
        let file = installer().skillFile(for: .codex, scope: .project)
        try write("edited\n", to: file.path)
        let backup = ConfigFile.backupLocation(for: file, now: now).path

        let results = uninstall([.codex, .antigravity, .antigravityIDE], scope: .project)
        XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled, .uninstalled])
        XCTAssertEqual(results.map(\.backupPath), [backup, backup, backup])
        let note = keptNote(.codex, .project, count: 1)
        XCTAssertEqual(results.map(\.note), [note, note, note])
    }

    func testNoteNamesAgentsThatLoseTheSkillToo() throws {
        try install(.codex, scope: .project)

        let preview = try uninstallOne(.codex, scope: .project, dryRun: true)
        XCTAssertEqual(
            preview.note, "Antigravity CLI, Antigravity IDE read(s) the same folder and would lose the skill too.")
        let result = try uninstallOne(.codex, scope: .project)
        XCTAssertEqual(
            result.note, "Antigravity CLI, Antigravity IDE read(s) the same folder and lost the skill too.")
    }

    func testSharingNoteComesAfterTheOthers() throws {
        try write("edited\n", to: folder(.codex, .project) + "/SKILL.md")

        XCTAssertEqual(
            try uninstallOne(.codex, scope: .project).note,
            keptNote(.codex, .project, count: 1)
                + " Antigravity CLI, Antigravity IDE read(s) the same folder and lost the skill too.")
    }

    func testAgentsSharingASkillsFolderThroughALinkReportTheSameOutcome() throws {
        let file = try install(.codex)
        try makeLink(at: skills(.claude), to: skills(.codex))

        let preview = uninstall([.codex, .claude], dryRun: true)
        XCTAssertEqual(preview.map(\.action), [.wouldUninstall, .wouldUninstall])
        let results = uninstall([.codex, .claude])
        XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled])
        XCTAssertEqual(results.map(\.path), [file, folder(.claude) + "/SKILL.md"])
        XCTAssertEqual(results.compactMap(\.note), [])
        XCTAssertFalse(exists(file))
    }

    func testNoteNamesAnAgentSharingTheSkillsFolderThroughALink() throws {
        try install(.codex)
        try makeLink(at: skills(.claude), to: skills(.codex))

        XCTAssertEqual(
            try uninstallOne(.claude).note, "Codex read(s) the same folder and lost the skill too.")
    }

    /// With a relative `CLAUDE_CONFIG_DIR`, where Claude Code reads skills is unknown; its default folder is no answer.
    func testNoteIgnoresAnAgentWhoseFolderIsUnknown() throws {
        try install(.codex)
        try makeLink(at: skills(.claude), to: skills(.codex))

        let result = try XCTUnwrap(uninstall([.codex], environment: ["CLAUDE_CONFIG_DIR": "relative"]).first)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertNil(result.note)
    }

    /// Install supports an `ek-cli` folder that is a link to another agent's. Such an agent reads that folder too,
    /// though its skills directory is its own.
    func testNoteNamesAnAgentWhoseFolderIsALinkToTheRemovedOne() throws {
        try install(.codex)
        try makeLink(at: folder(.claude), to: folder(.codex))

        XCTAssertEqual(
            try uninstallOne(.codex, dryRun: true).note,
            "Claude Code read(s) the same folder and would lose the skill too.")
        let result = try uninstallOne(.codex)
        XCTAssertEqual(result.action, .uninstalled)
        XCTAssertEqual(result.note, "Claude Code read(s) the same folder and lost the skill too.")
        XCTAssertTrue(exists(folder(.claude)), "the other agent's link is not this run's to remove")
    }

    /// Only the link goes, so an agent with a link to the same folder still has the skill.
    func testNoteLeavesOutAnAgentWhenOnlyALinkWasRemoved() throws {
        let shared = home.appendingPathComponent("shared/ek-cli").path
        try write(String(decoding: skill, as: UTF8.self), to: shared + "/SKILL.md")
        try makeLink(at: folder(.codex), to: shared)
        try makeLink(at: folder(.claude), to: shared)

        let result = try uninstallOne(.codex)
        XCTAssertEqual(result.note, linkNote(.codex))
        XCTAssertTrue(exists(shared + "/SKILL.md"))
    }

    func testLinkToAnotherAgentsFolderIsRemovedAfterThatFolder() throws {
        try install(.codex)
        try makeLink(at: folder(.claude), to: folder(.codex))

        let results = uninstall([.codex, .claude])
        XCTAssertEqual(results.map(\.action), [.uninstalled, .uninstalled])
        XCTAssertEqual(results.compactMap(\.error), [])
        XCTAssertFalse(exists(folder(.codex)))
        XCTAssertFalse(exists(folder(.claude)))
    }

    // MARK: - Output and messages

    func testOutputReportsFailedAgents() throws {
        let environment = ["CLAUDE_CONFIG_DIR": "relative", "PI_CODING_AGENT_DIR": "relative"]
        let results = uninstall([.codex, .claude, .pi], environment: environment)

        let payload = SkillInstaller.uninstallOutput(results, scope: .user, dryRun: false).toDictionary()
        XCTAssertEqual(payload["status"] as? String, "error")
        XCTAssertEqual(payload["error"] as? String, "Failed to uninstall the skill for Claude Code, Pi")
        XCTAssertEqual(payload["count"] as? Int, 3)
        XCTAssertEqual(payload["scope"] as? String, "user")
        XCTAssertEqual(payload["dryRun"] as? Bool, false)
        let rows = try XCTUnwrap(payload["results"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["action"] as? String }, ["absent", "failed", "failed"])
    }

    func testOutputWithoutFailuresHasNoError() {
        let results = uninstall([.codex], scope: .project, dryRun: true)

        let payload = SkillInstaller.uninstallOutput(results, scope: .project, dryRun: true).toDictionary()
        XCTAssertNil(payload["error"])
        XCTAssertNotEqual(payload["status"] as? String, "error")
        XCTAssertEqual(payload["count"] as? Int, 1)
        XCTAssertEqual(payload["scope"] as? String, "project")
        XCTAssertEqual(payload["dryRun"] as? Bool, true)
    }

    func testRowHasNoteOnlyWhenSet() throws {
        try install(.codex)
        try write("edited\n", to: folder(.claude) + "/SKILL.md")

        let results = uninstall([.codex, .claude])
        XCTAssertEqual(results.count, 2)
        XCTAssertNil(results.first?.dictionary["note"])
        XCTAssertEqual(results.last?.dictionary["note"] as? String, keptNote(.claude, count: 1))
    }

    func testActionSpellings() {
        XCTAssertEqual(SkillInstallResult.Action.uninstalled.rawValue, "uninstalled")
        XCTAssertEqual(SkillInstallResult.Action.wouldUninstall.rawValue, "would-uninstall")
        XCTAssertEqual(SkillInstallResult.Action.absent.rawValue, "absent")
    }

    func testAgentRequiredMessageSuggestsADryRunInTheSameScope() {
        func message(_ command: String) -> String {
            "No agent chosen, so nothing was uninstalled. Run `\(command)` to see where the skill is installed. "
                + "Valid --agent values: all, codex, claude, pi, antigravity, antigravity-ide, opencode."
        }
        XCTAssertEqual(
            installer().agentRequiredForUninstallMessage(), message("ek-cli uninstall --agent all --dry-run"))
        XCTAssertEqual(
            installer().agentRequiredForUninstallMessage(scope: .project),
            message("ek-cli uninstall --agent all --scope project --dry-run"))
    }
}

// MARK: - Helpers

extension SkillUninstallerTests {
    private func installer(environment: [String: String] = [:]) -> SkillInstaller {
        SkillInstaller(
            skill: skill, home: home, projectDirectory: project,
            environment: environment, now: { self.now })
    }

    /// Installs for one agent and returns the path of its SKILL.md.
    @discardableResult
    private func install(_ agent: SkillAgent, scope: SkillScope = .user) throws -> String {
        let results = installer().install(agents: [agent], scope: scope, dryRun: false)
        let result = try XCTUnwrap(results.first)
        XCTAssertEqual(result.action, .installed, result.error ?? "")
        return result.path
    }

    private func uninstall(
        _ agents: [SkillAgent], scope: SkillScope = .user, dryRun: Bool = false, environment: [String: String] = [:]
    ) -> [SkillInstallResult] {
        installer(environment: environment).uninstall(agents: agents, scope: scope, dryRun: dryRun)
    }

    private func uninstallOne(
        _ agent: SkillAgent, scope: SkillScope = .user, dryRun: Bool = false
    ) throws -> SkillInstallResult {
        let results = uninstall([agent], scope: scope, dryRun: dryRun)
        XCTAssertEqual(results.count, 1)
        return try XCTUnwrap(results.first)
    }

    /// The same failure in a dry run and a real one, with nothing changed on disk.
    private func assertFails(_ agent: SkillAgent, error: String, line: UInt = #line) throws {
        let before = try listing()
        for dryRun in [true, false] {
            let result = try uninstallOne(agent, dryRun: dryRun)
            XCTAssertEqual(result.action, .failed, "dryRun: \(dryRun)", line: line)
            XCTAssertEqual(result.error, error, "dryRun: \(dryRun)", line: line)
            XCTAssertNil(result.backupPath, "dryRun: \(dryRun)", line: line)
        }
        XCTAssertEqual(try listing(), before, line: line)
    }

    private func skills(_ agent: SkillAgent, _ scope: SkillScope = .user) -> String {
        installer().skillsDirectory(for: agent, scope: scope).path
    }

    private func folder(_ agent: SkillAgent, _ scope: SkillScope = .user) -> String {
        skills(agent, scope) + "/ek-cli"
    }

    private func keptNote(_ agent: SkillAgent, _ scope: SkillScope = .user, count: Int) -> String {
        "Kept \(folder(agent, scope)): it still holds \(count) other item(s), such as backups."
    }

    private func linkNote(_ agent: SkillAgent, _ scope: SkillScope = .user) -> String {
        "\(folder(agent, scope)) was a symbolic link; only the link was removed."
    }

    /// Does not follow links, so a dangling one exists.
    private func exists(_ path: String) -> Bool {
        (try? files.attributesOfItem(atPath: path)) != nil
    }

    private func makeDirectory(_ path: String) throws {
        try files.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    private func makeLink(at path: String, to target: String) throws {
        try makeDirectory((path as NSString).deletingLastPathComponent)
        try files.createSymbolicLink(atPath: path, withDestinationPath: target)
    }

    private func write(_ text: String, to path: String) throws {
        try makeDirectory((path as NSString).deletingLastPathComponent)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func setMode(_ mode: Int, of path: String) throws {
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    /// Everything under the test's root (home, project, link targets): each path with its type and what it holds.
    private func listing() throws -> [String: String] {
        var items: [String: String] = [:]
        for item in try files.subpathsOfDirectory(atPath: root.path) {
            let path = root.appendingPathComponent(item).path
            switch try files.attributesOfItem(atPath: path)[.type] as? FileAttributeType {
            case .typeSymbolicLink?: items[item] = "link to " + (try files.destinationOfSymbolicLink(atPath: path))
            case .typeDirectory?: items[item] = "directory"
            default: items[item] = "file: " + (try Data(contentsOf: URL(fileURLWithPath: path)).base64EncodedString())
            }
        }
        return items
    }
}
