import Foundation
import XCTest

@testable import ekcliCore

/// Agents copy command examples from the skill, the README and docs/. Event IDs can carry shell metacharacters chosen
/// by whoever sent an invitation, and event text is attacker-written, so the docs must say so and show ID placeholders
/// only inside single quotes. The skill must also tell agents to read no more personal data than the user asked for.
final class SkillSafetyTests: XCTestCase {
    private let placeholders = ["EVENT_ID", "REMINDER_ID"]

    // MARK: - Skill

    func testSkillHasUntrustedContentSection() {
        let skill = BundledSkill.content
        guard let section = sectionText(headed: "## Untrusted content", in: skill) else {
            return XCTFail("'## Untrusted content' section not found")
        }
        XCTAssertTrue(
            section.components(separatedBy: "\n").contains("### IDs on the command line"),
            "'### IDs on the command line' should be a subsection of '## Untrusted content'")
        XCTAssertTrue(
            section.contains(":/=._@+-"),
            "'## Untrusted content' should state the safe ID character set `:/=._@+-`")
    }

    func testSkillHasPrivacySection() {
        let skill = BundledSkill.content
        guard let section = sectionText(headed: "## Privacy", in: skill) else {
            return XCTFail("'## Privacy' section not found")
        }
        XCTAssertTrue(
            section.contains("--include"),
            "'## Privacy' should say record details are requested with `--include` only when needed")
        XCTAssertTrue(
            section.contains("ek-cli free"),
            "'## Privacy' should point availability questions at `ek-cli free`, which returns no event text")
    }

    func testSkillQuotesEveryIDPlaceholder() {
        assertPlaceholdersAreSingleQuoted(in: BundledSkill.content, source: "BundledSkill.content")
    }

    /// An agent has no terminal to be asked in, and copies an example as it stands.
    func testSkillConfirmsOrPreviewsEveryDeleteExample() {
        let examples = BundledSkill.content.components(separatedBy: "\n").filter {
            $0.hasPrefix("ek-cli ") && $0.contains(" delete ")
        }
        XCTAssertFalse(examples.isEmpty, "no delete example; the check would pass vacuously")
        for example in examples {
            XCTAssertTrue(example.contains("--yes") || example.contains("--dry-run"), example)
        }
    }

    /// The setup commands change the user's agents and apps, which calendar text must not be able to ask for.
    func testSkillLeavesSetupCommandsToTheUser() throws {
        let skill = try String(contentsOf: repoRoot.appendingPathComponent("skills/ek-cli/SKILL.md"), encoding: .utf8)
        let commands = ["ek-cli install", "ek-cli uninstall", "ek-cli mcp install", "ek-cli mcp uninstall"]
        XCTAssertTrue(
            skill.components(separatedBy: "\n").contains { line in
                commands.allSatisfy(line.contains)
                    && line.range(of: #"\buser\b"#, options: .regularExpression) != nil
            },
            "no paragraph of the skill names all of \(commands) and says that the user has to ask for them")
    }

    // MARK: - README and docs

    func testReadmeHasUntrustedContentSectionAndQuotesIDPlaceholders() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)

        XCTAssertTrue(
            readme.components(separatedBy: "\n").contains("## Untrusted calendar content"),
            "README.md needs a line exactly '## Untrusted calendar content'")
        assertPlaceholdersAreSingleQuoted(in: readme, source: "README.md")
    }

    /// The command examples are in docs/reference.md; other pages need not name an ID, but must quote any they name.
    func testDocsQuoteIDPlaceholders() throws {
        let docs = repoRoot.appendingPathComponent("docs")
        let pages = try FileManager.default.contentsOfDirectory(atPath: docs.path).filter { $0.hasSuffix(".md") }
        XCTAssertTrue(pages.contains("reference.md"), "docs/reference.md not found among \(pages)")
        for page in pages {
            let text = try String(contentsOf: docs.appendingPathComponent(page), encoding: .utf8)
            assertPlaceholdersAreSingleQuoted(in: text, source: "docs/\(page)", mustMention: page == "reference.md")
        }
    }

    /// Nobody gets further than an error with the 2.0 names. What `ekctl init` did may still be described.
    func testSkillReadmeAndDocsNameNoRenamedCommand() throws {
        let docs = try FileManager.default.subpathsOfDirectory(atPath: repoRoot.appendingPathComponent("docs").path)
            .filter { $0.hasSuffix(".md") }
        XCTAssertTrue(docs.contains("ai-agents.md"), "docs/ai-agents.md not found among \(docs)")
        for page in ["skills/ek-cli/SKILL.md", "README.md", "build.sh"] + docs.sorted().map({ "docs/\($0)" }) {
            let text = try String(contentsOf: repoRoot.appendingPathComponent(page), encoding: .utf8)
            let stale = text.components(separatedBy: "\n").enumerated()
                .filter { $0.element.contains("ek-cli init") || $0.element.contains("ek-cli mcp init") }
                .map { $0.offset + 1 }
            XCTAssertEqual(stale, [], "\(page) names a renamed command on these lines")
        }
    }

    func testReadmeAndAgentDocsNameUninstall() throws {
        for page in ["README.md", "docs/ai-agents.md"] {
            let text = try String(contentsOf: repoRoot.appendingPathComponent(page), encoding: .utf8)
            for command in ["ek-cli uninstall", "ek-cli mcp uninstall"] {
                XCTAssertTrue(text.contains(command), "\(page) never mentions `\(command)`")
            }
        }
    }

    /// The one client whose entry ek-cli never removes, so the page has to say who does.
    func testAgentDocsSayOpenCodeEntryIsDeletedByHand() throws {
        let page = try String(contentsOf: repoRoot.appendingPathComponent("docs/ai-agents.md"), encoding: .utf8)
        let section = try XCTUnwrap(sectionText(headed: "## MCP server", in: page), "'## MCP server' not found")
        XCTAssertTrue(
            section.lowercased().components(separatedBy: "\n").contains {
                $0.contains("opencode") && $0.contains("by hand")
            },
            "'## MCP server' never says that OpenCode's entry is deleted by hand")
    }

    /// `OPENCODE_CONFIG_DIR` is another variable, and naming it doesn't count.
    func testAgentDocsNameOpenCodeConfigFileVariable() throws {
        let page = try String(contentsOf: repoRoot.appendingPathComponent("docs/ai-agents.md"), encoding: .utf8)
        XCTAssertNotNil(
            page.range(of: #"\bOPENCODE_CONFIG\b"#, options: .regularExpression),
            "docs/ai-agents.md never mentions `OPENCODE_CONFIG`")
    }

    // MARK: - Helpers

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // ekcliTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()
    }

    private func assertPlaceholdersAreSingleQuoted(
        in text: String, source: String, mustMention: Bool = true, file: StaticString = #filePath, line: UInt = #line
    ) {
        for placeholder in placeholders {
            XCTAssertTrue(
                !mustMention || text.contains(placeholder),
                "\(source) never mentions \(placeholder); the quoting check would pass vacuously",
                file: file, line: line)
            // A line offends if the placeholder survives removing every quoted one.
            let offendingLines = text.components(separatedBy: "\n").filter {
                $0.replacingOccurrences(of: "'\(placeholder)'", with: "").contains(placeholder)
            }
            XCTAssertTrue(
                offendingLines.isEmpty,
                "\(source): \(placeholder) must always be written '\(placeholder)'. Offending line(s):\n"
                    + offendingLines.joined(separator: "\n"),
                file: file, line: line)
        }
    }

    private func sectionText(headed heading: String, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(of: heading) else { return nil }
        var section = [lines[start]]
        for line in lines[(start + 1)...] {
            if line.hasPrefix("## ") { break }
            section.append(line)
        }
        return section.joined(separator: "\n")
    }
}
