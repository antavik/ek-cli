import Foundation

public struct SkillInstallResult: Equatable, Sendable {
    public enum Action: String, Sendable {
        case installed
        case updated
        case unchanged
        case wouldInstall = "would-install"
        case wouldUpdate = "would-update"
        case uninstalled
        case wouldUninstall = "would-uninstall"
        /// Nothing to uninstall: not a failure.
        case absent
        case failed
    }

    public let agent: SkillAgent
    public let path: String
    public let action: Action
    public let backupPath: String?
    public let error: String?
    /// What else the user should know about an uninstall. A `var`, so that only uninstall has to pass it.
    public var note: String?

    /// Row for JSON / CSV / text output. Unset keys are omitted, not null, so text shows no empty backup or error line.
    public var dictionary: [String: Any] {
        var row: [String: Any] = [
            "agent": agent.rawValue,
            "displayName": agent.displayName,
            "path": path,
            "action": action.rawValue,
        ]
        if let backupPath { row["backupPath"] = backupPath }
        if let error { row["error"] = error }
        if let note { row["note"] = note }
        return row
    }
}

/// Installs the bundled `SKILL.md` into each agent's skills directory.
///
/// Home, project directory and environment are injected, so tests run against temp directories, never the real `~`.
///
/// Directory layout, per agent (`<name>` is `ek-cli`):
///
/// | Agent           | User scope                                  | Project scope                |
/// | --------------- | ------------------------------------------- | ---------------------------- |
/// | Codex           | `~/.agents/skills/<name>/`                  | `.agents/skills/<name>/`     |
/// | Claude Code     | `$CLAUDE_CONFIG_DIR` or `~/.claude`, `/skills/<name>/` | `.claude/skills/<name>/` |
/// | Pi              | `$PI_CODING_AGENT_DIR` or `~/.pi/agent`, `/skills/<name>/` | `.pi/skills/<name>/` |
/// | Antigravity CLI | `~/.gemini/antigravity-cli/skills/<name>/`  | `.agents/skills/<name>/`     |
/// | Antigravity IDE | `~/.gemini/config/skills/<name>/`           | `.agents/skills/<name>/`     |
/// | OpenCode        | `$XDG_CONFIG_HOME` or `~/.config`, `/opencode/skills/<name>/` | `.opencode/skills/<name>/` |
///
/// Several agents share `.agents/skills` at project scope: that file is written once and each reports the same outcome.
public struct SkillInstaller {
    public static let skillName = "ek-cli"
    public static let fileName = "SKILL.md"

    public let skill: Data
    public let home: URL
    public let projectDirectory: URL
    public let environment: [String: String]
    let now: () -> Date
    let fileManager = FileManager.default

    public init(
        skill: Data = Data(BundledSkill.content.utf8),
        home: URL,
        projectDirectory: URL,
        environment: [String: String],
        now: @escaping () -> Date = Date.init
    ) {
        self.skill = skill
        self.home = home
        self.projectDirectory = projectDirectory
        self.environment = environment
        self.now = now
    }

    // MARK: - Locations

    /// The agent's own config directory, created the first time the agent runs: its existence is what "detected" means.
    public func configDirectory(for agent: SkillAgent) -> URL {
        switch agent {
        case .codex: return path(fromEnvironment: "CODEX_HOME") ?? home.appendingPathComponent(".codex")
        case .claude: return path(fromEnvironment: "CLAUDE_CONFIG_DIR") ?? home.appendingPathComponent(".claude")
        case .pi: return path(fromEnvironment: "PI_CODING_AGENT_DIR") ?? home.appendingPathComponent(".pi/agent")
        case .antigravity: return home.appendingPathComponent(".gemini/antigravity-cli")
        case .antigravityIDE: return home.appendingPathComponent(".gemini/antigravity")
        case .opencode:
            let base = path(fromEnvironment: "XDG_CONFIG_HOME") ?? home.appendingPathComponent(".config")
            return base.appendingPathComponent("opencode")
        }
    }

    public func skillsDirectory(for agent: SkillAgent, scope: SkillScope) -> URL {
        switch scope {
        case .project:
            let relative: String
            switch agent {
            case .codex, .antigravity, .antigravityIDE: relative = ".agents/skills"
            case .claude: relative = ".claude/skills"
            case .pi: relative = ".pi/skills"
            case .opencode: relative = ".opencode/skills"
            }
            return projectDirectory.appendingPathComponent(relative)
        case .user:
            switch agent {
            // Codex reads user skills from ~/.agents/skills, not $CODEX_HOME.
            case .codex: return home.appendingPathComponent(".agents/skills")
            case .antigravityIDE: return home.appendingPathComponent(".gemini/config/skills")
            case .claude, .pi, .antigravity, .opencode:
                return configDirectory(for: agent).appendingPathComponent("skills")
            }
        }
    }

    public func skillFile(for agent: SkillAgent, scope: SkillScope) -> URL {
        skillsDirectory(for: agent, scope: scope)
            .appendingPathComponent(Self.skillName)
            .appendingPathComponent(Self.fileName)
    }

    public func isDetected(_ agent: SkillAgent) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: configDirectory(for: agent).path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    public func detectedAgents() -> [SkillAgent] {
        SkillAgent.allCases.filter(isDetected)
    }

    /// The error for `ek-cli install` without `--agent`. It says what to run, keeping the user's `scope` and `dryRun`.
    public func agentRequiredMessage(scope: SkillScope = .user, dryRun: Bool = false) -> String {
        let detected = detectedAgents().map(\.rawValue)
        let found: String
        if detected.isEmpty {
            let looked = SkillAgent.allCases.map { configDirectory(for: $0).path(abbreviatingHome: home) }
            found = "No supported coding agents detected (looked for \(looked.joined(separator: ", ")))."
        } else {
            // Only the detected agents: `--agent all` would also create skill folders for agents the user doesn't use.
            var command = (["ek-cli install"] + detected.map { "--agent \($0)" }).joined(separator: " ")
            if scope == .project { command += " --scope project" }
            if dryRun { command += " --dry-run" }
            found = "Detected on this Mac: \(detected.joined(separator: ", ")). Run `\(command)` to install for them."
        }
        return "No agent chosen, so nothing was installed. \(found) Valid --agent values: "
            + SkillAgentSelection.allValueStrings.joined(separator: ", ") + "."
    }

    // MARK: - Install

    public func install(
        agents: [SkillAgent], scope: SkillScope, dryRun: Bool
    ) -> [SkillInstallResult] {
        var outcomes: [String: (SkillInstallResult.Action, String?, String?)] = [:]
        return agents.map { agent in
            let file = skillFile(for: agent, scope: scope)
            let outcome: (SkillInstallResult.Action, String?, String?)
            if let shared = outcomes[file.path] {
                outcome = shared
            } else {
                do {
                    try checkEnvironment(for: agent, scope: scope)
                    let (action, backup) = try installFile(
                        at: file, dryRun: dryRun, within: scope == .project ? projectDirectory : nil)
                    outcome = (action, backup, nil)
                } catch {
                    outcome = (.failed, nil, ConfigFile.describe(error))
                }
                outcomes[file.path] = outcome
            }
            return SkillInstallResult(
                agent: agent, path: file.path,
                action: outcome.0, backupPath: outcome.1, error: outcome.2)
        }
    }

    /// The command's whole JSON payload. `status` is `error` if any agent failed, but every row is still reported.
    public static func output(
        _ results: [SkillInstallResult], scope: SkillScope, dryRun: Bool
    ) -> CommandOutput {
        output(results, scope: scope, dryRun: dryRun, failure: "Failed to install the skill for")
    }

    /// `failure` is the error when an agent failed, up to the names of those that did.
    static func output(
        _ results: [SkillInstallResult], scope: SkillScope, dryRun: Bool, failure: String
    ) -> CommandOutput {
        var payload: [String: Any] = [
            "results": results.map(\.dictionary),
            "count": results.count,
            "scope": scope.rawValue,
            "dryRun": dryRun,
        ]
        let failed = results.filter { $0.action == .failed }
        if !failed.isEmpty {
            payload["status"] = "error"
            payload["error"] = "\(failure) " + failed.map(\.agent.displayName).joined(separator: ", ")
        }
        return CommandOutput.success(payload)
    }

    // MARK: - Filesystem

    /// Writes one SKILL.md, returning the action taken and any backup path.
    ///
    /// Directory symlinks on the path (a dotfiles-managed `~/.claude`, or a `skills/ek-cli` linked to a shared copy)
    /// are followed, so the file lands where the agent reads from. A symlinked SKILL.md itself is left alone: renaming
    /// over it would replace the link with a plain file, and writing through it would edit a file outside the skills
    /// directory. It is reported `unchanged` when its target matches, and `failed` otherwise.
    ///
    /// At project scope (`within`), the skill must also land inside the project once links are resolved: a repository
    /// can ship `.claude/skills/ek-cli` as a link to anywhere, and following it would let a cloned project make
    /// `ek-cli install` overwrite another skill in the user's own `~/.claude/skills`.
    private func installFile(
        at file: URL, dryRun: Bool, within root: URL?
    ) throws -> (SkillInstallResult.Action, String?) {
        let directory = file.deletingLastPathComponent()
        try ConfigFile.checkDirectoryIsCreatable(directory)
        if let root = root {
            let resolvedRoot = root.resolvingSymlinksInPath().path
            let resolved = resolvedExistingPrefix(of: directory)
            guard resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/") else {
                throw ConfigFile.InstallError(
                    message:
                        "\(directory.path) leads outside the project (to \(resolved)) through a symbolic link; "
                        + "ek-cli won't install a project skill there.")
            }
        }

        let existing = try? fileManager.attributesOfItem(atPath: file.path)  // does not follow links
        let isUpdate: Bool
        switch existing?[.type] as? FileAttributeType {
        case nil:
            isUpdate = false
        case .typeSymbolicLink?:
            if let current = try? Data(contentsOf: file), current == skill {
                return (.unchanged, nil)
            }
            throw ConfigFile.InstallError(
                message:
                    "\(file.path) is a symbolic link; ek-cli won't replace a linked skill. "
                    + "Update the file it points to, or remove the link and run install again.")
        case .typeRegular?:
            if try Data(contentsOf: file) == skill { return (.unchanged, nil) }
            isUpdate = true
        default:
            throw ConfigFile.InstallError(message: "\(file.path) exists but is not a regular file.")
        }

        if dryRun { return (isUpdate ? .wouldUpdate : .wouldInstall, nil) }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var backup: URL?
        if isUpdate {
            let backupURL = ConfigFile.backupLocation(for: file, now: now())
            try fileManager.copyItem(at: file, to: backupURL)
            backup = backupURL
        }
        do {
            try ConfigFile.atomicWrite(skill, to: file, creatingWithMode: nil)
        } catch {
            // The original is untouched, so its backup is just clutter.
            if let backup = backup { try? fileManager.removeItem(at: backup) }
            throw error
        }
        return (isUpdate ? .updated : .installed, backup?.path)
    }

    /// `url` with links resolved as far as the path exists, and the rest appended unchanged.
    func resolvedExistingPrefix(of url: URL) -> String {
        var existing = url
        var rest: [String] = []
        while (try? fileManager.attributesOfItem(atPath: existing.path)) == nil {
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            rest.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        return rest.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }

    // MARK: - Helpers

    /// An agent whose location comes from an environment variable set to a relative path can't be installed for:
    /// installing at the default location instead would report success for a skill the agent never reads.
    func checkEnvironment(for agent: SkillAgent, scope: SkillScope) throws {
        guard scope == .user else { return }
        let key: String?
        switch agent {
        case .claude: key = "CLAUDE_CONFIG_DIR"
        case .pi: key = "PI_CODING_AGENT_DIR"
        case .opencode: key = "XDG_CONFIG_HOME"
        case .codex, .antigravity, .antigravityIDE: key = nil
        }
        guard let key = key, let value = environment[key], !value.isEmpty,
            path(fromEnvironment: key) == nil
        else { return }
        throw ConfigFile.InstallError(
            message:
                "\(key) is set to \"\(value)\", which isn't an absolute path, so ek-cli can't tell where "
                + "\(agent.displayName) reads skills from. Set it to an absolute path, or use --scope project.")
    }

    private func path(fromEnvironment key: String) -> URL? {
        ConfigFile.path(fromEnvironment: key, home: home, environment: environment)
    }
}
