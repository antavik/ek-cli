import ArgumentParser
import Foundation
import ekcliCore

/// `ek-cli install`. It never prompts, which keeps it scriptable.
struct InstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install the ek-cli agent skill (SKILL.md) for AI coding agents.",
        discussion: """
            Each agent gets the skill only when --agent names it. Without --agent \
            nothing is installed, and the error names the agents detected on this Mac \
            (their config directory exists, e.g. ~/.claude or ~/.codex) with the \
            command to run for them, or says that none was found. An existing SKILL.md that \
            differs is backed up beside it before being replaced. Does not request \
            Calendar or Reminders access.
            """
    )

    @Option(
        name: .customLong("agent"),
        help: ArgumentHelp(
            "Agent to install for. Repeat for several, or pass 'all' for every supported agent. Nothing is installed without it.",
            valueName: "agent")
    )
    var agents: [SkillAgentSelection] = []

    @Option(
        name: .long,
        help: "user installs into the agent's own config directory; project installs relative to the current directory."
    )
    var scope: SkillScope = .user

    @Flag(name: .long, help: "Report what would change without writing anything.")
    var dryRun: Bool = false

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        // `$HOME`, as every supported agent reads it, not the account database's home: a wrapper or sandbox may set it.
        let environment = ProcessInfo.processInfo.environment
        let home =
            environment["HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let installer = SkillInstaller(
            home: home,
            projectDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            environment: environment)

        guard !agents.isEmpty else {
            throw failure(
                installer.agentRequiredMessage(scope: scope, dryRun: dryRun), format: outputFormat.format)
        }
        let selected = SkillAgentSelection.resolve(agents)

        let results = installer.install(agents: selected, scope: scope, dryRun: dryRun)
        print(SkillInstaller.output(results, scope: scope, dryRun: dryRun).format(outputFormat.format))
        if results.contains(where: { $0.action == .failed }) {
            throw ExitCode.failure
        }
    }
}
