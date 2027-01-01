import ArgumentParser
import Foundation
import ekcliCore

/// The home to install into and uninstall from: `$HOME`, as every supported agent and client reads it, not the account
/// database's home. A wrapper or sandbox may set it.
func homeDirectory(in environment: [String: String]) -> URL {
    environment["HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        ?? FileManager.default.homeDirectoryForCurrentUser
}

extension SkillInstaller {
    /// For the user's home and environment, with the current directory as the project.
    fileprivate static func forThisProcess() -> SkillInstaller {
        let environment = ProcessInfo.processInfo.environment
        return SkillInstaller(
            home: homeDirectory(in: environment),
            projectDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            environment: environment)
    }
}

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
        let installer = SkillInstaller.forThisProcess()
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

/// `ek-cli uninstall`. Like `install` it never prompts; `--dry-run` is the way to look first.
struct UninstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Remove the ek-cli agent skill (SKILL.md) from AI coding agents.",
        discussion: """
            Each agent is changed only when --agent names it. Without --agent nothing is \
            removed, and the error gives the command that shows where the skill is installed. \
            It does not ask for confirmation: use --dry-run to look first. Does not request \
            Calendar or Reminders access.

            A SKILL.md that is the one this ek-cli installs is deleted. One that differs, \
            because it was edited or comes from another version, is kept beside it as a backup. \
            The folder is removed when nothing is left in it but Finder's .DS_Store, which goes \
            with it. Anything else, such as earlier backups, stays and keeps the folder. If the \
            folder is a symbolic link, only the link is removed.

            Agents that read the same folder lose the skill together. OpenCode and Pi also read \
            other agents' skill folders, so they may still see the skill after it is removed \
            from their own.
            """
    )

    @Option(
        name: .customLong("agent"),
        help: ArgumentHelp(
            "Agent to remove the skill from. Repeat for several, or pass 'all' for every supported agent. Nothing is removed without it.",
            valueName: "agent")
    )
    var agents: [SkillAgentSelection] = []

    @Option(
        name: .long,
        help: "user removes from the agent's own config directory; project removes relative to the current directory."
    )
    var scope: SkillScope = .user

    @Flag(name: .long, help: "Report what would be removed without changing anything.")
    var dryRun: Bool = false

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let installer = SkillInstaller.forThisProcess()
        guard !agents.isEmpty else {
            throw failure(installer.agentRequiredForUninstallMessage(scope: scope), format: outputFormat.format)
        }
        let selected = SkillAgentSelection.resolve(agents)

        let results = installer.uninstall(agents: selected, scope: scope, dryRun: dryRun)
        print(SkillInstaller.uninstallOutput(results, scope: scope, dryRun: dryRun).format(outputFormat.format))
        if results.contains(where: { $0.action == .failed }) {
            throw ExitCode.failure
        }
    }
}
