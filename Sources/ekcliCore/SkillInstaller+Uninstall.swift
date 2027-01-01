import Foundation

/// Removes what `install` wrote: one `SKILL.md` per agent, and its `ek-cli` folder once that is empty.
///
/// Everything goes through `unlink`, `rmdir` and a rename that never overwrites. None of them can delete a folder's
/// contents or follow a link, so the user's own files beside the skill, and whatever a link leads to, are safe.
extension SkillInstaller {
    /// What happened to one skill folder. Agents that share the folder share it.
    private struct Outcome {
        var action: SkillInstallResult.Action
        var backupPath: String?
        var error: String?
        var note: String?
    }

    public func uninstall(
        agents: [SkillAgent], scope: SkillScope, dryRun: Bool
    ) -> [SkillInstallResult] {
        // Worked out before anything is removed: afterwards a link to a removed folder leads nowhere.
        let sharers = agents.map { self.sharers(ofFolderFor: $0, besides: agents, scope: scope) }
        var outcomes: [String: Outcome] = [:]
        return zip(agents, sharers).map { agent, sharers in
            let file = skillFile(for: agent, scope: scope)
            var outcome: Outcome
            do {
                let folder = try sharedFolder(for: agent, scope: scope)
                outcome = outcomes[folder] ?? removeSkill(at: file, dryRun: dryRun)
                outcomes[folder] = outcome
                outcome.note = fullNote(for: outcome, lostBy: sharers)
            } catch {
                outcome = Outcome(action: .failed, error: ConfigFile.describe(error))
            }
            return SkillInstallResult(
                agent: agent, path: file.path, action: outcome.action,
                backupPath: outcome.backupPath, error: outcome.error, note: outcome.note)
        }
    }

    /// The error for `ek-cli uninstall` without `--agent`. It suggests a look first, since uninstall doesn't ask.
    public func agentRequiredForUninstallMessage(scope: SkillScope = .user) -> String {
        var command = "ek-cli uninstall --agent all"
        if scope == .project { command += " --scope project" }
        command += " --dry-run"
        return "No agent chosen, so nothing was uninstalled. Run `\(command)` to see where the skill is installed. "
            + "Valid --agent values: "
            + SkillAgentSelection.allValueStrings.joined(separator: ", ") + "."
    }

    /// The command's whole JSON payload, in the shape of install's `output`.
    public static func uninstallOutput(
        _ results: [SkillInstallResult], scope: SkillScope, dryRun: Bool
    ) -> CommandOutput {
        output(results, scope: scope, dryRun: dryRun, failure: "Failed to uninstall the skill for")
    }

    // MARK: - Shared folders

    /// The agent's `ek-cli` folder with links above it resolved: the same for agents that read the same folder.
    ///
    /// At project scope the skills directory must be inside the project, as for install: a repository can ship
    /// `.claude/skills` as a link to the user's own skills.
    private func sharedFolder(for agent: SkillAgent, scope: SkillScope) throws -> String {
        try checkEnvironment(for: agent, scope: scope)
        let directory = skillsDirectory(for: agent, scope: scope)
        let resolved = resolvedExistingPrefix(of: directory)
        if scope == .project {
            let root = projectDirectory.resolvingSymlinksInPath().path
            guard resolved == root || resolved.hasPrefix(root + "/") else {
                throw ConfigFile.InstallError(
                    message:
                        "\(directory.path) leads outside the project (to \(resolved)) through a symbolic link; "
                        + "ek-cli won't uninstall a project skill there.")
            }
        }
        return resolved + "/" + Self.skillName
    }

    /// The agents that aren't `chosen` but lose the skill when it is removed from `agent`'s `ek-cli` folder: their own
    /// one is the same folder, or a link to it.
    private func sharers(
        ofFolderFor agent: SkillAgent, besides chosen: [SkillAgent], scope: SkillScope
    ) -> [SkillAgent] {
        guard let folder = try? sharedFolder(for: agent, scope: scope) else { return [] }
        let folderURL = URL(fileURLWithPath: folder)
        // When `agent` only has a link, only that is removed, and another agent's link still leads to the skill.
        let isRealFolder = (try? itemType(at: folderURL)) == S_IFDIR
        return SkillAgent.allCases.filter { other in
            // An agent whose folder can't be told is left out: its default folder may not be the one it reads.
            guard !chosen.contains(other), (try? checkEnvironment(for: other, scope: scope)) != nil
            else { return false }
            let directory = skillsDirectory(for: other, scope: scope)
            if resolvedExistingPrefix(of: directory) + "/" + Self.skillName == folder { return true }
            let own = directory.appendingPathComponent(Self.skillName)
            return isRealFolder && (try? itemType(at: own)) == S_IFLNK && isSameItem(own, folderURL)
        }
    }

    /// The outcome's note, plus the `sharers` if the skill is, or would be, gone for them too.
    private func fullNote(for outcome: Outcome, lostBy sharers: [SkillAgent]) -> String? {
        let loss: String
        switch outcome.action {
        case .uninstalled: loss = "lost the skill too."
        case .wouldUninstall: loss = "would lose the skill too."
        default: return outcome.note
        }
        guard !sharers.isEmpty else { return outcome.note }
        let names = sharers.map(\.displayName).joined(separator: ", ")
        return [outcome.note, "\(names) read(s) the same folder and \(loss)"]
            .compactMap { $0 }.joined(separator: " ")
    }

    // MARK: - Filesystem

    private func removeSkill(at file: URL, dryRun: Bool) -> Outcome {
        let folder = file.deletingLastPathComponent()
        do {
            switch try itemType(at: folder) {
            case nil: return Outcome(action: .absent)
            case S_IFLNK?: return try removeLinkedFolder(folder, dryRun: dryRun)
            case S_IFDIR?: return try removeSkillFile(file, in: folder, dryRun: dryRun)
            default: throw ConfigFile.InstallError(message: "\(folder.path) exists but is not a directory.")
            }
        } catch {
            return Outcome(action: .failed, error: ConfigFile.describe(error))
        }
    }

    /// Removes the link only. What it leads to may be a shared copy that others use.
    private func removeLinkedFolder(_ link: URL, dryRun: Bool) throws -> Outcome {
        try checkIsWritable(link.deletingLastPathComponent())
        if dryRun {
            return Outcome(
                action: .wouldUninstall,
                note: "\(link.path) is a symbolic link; only the link would be removed.")
        }
        try remove(link)
        return Outcome(
            action: .uninstalled,
            note: "\(link.path) was a symbolic link; only the link was removed.")
    }

    /// Deletes the bundled skill or a link; a SKILL.md with any other text is the user's work, so it becomes a backup.
    private func removeSkillFile(_ file: URL, in folder: URL, dryRun: Bool) throws -> Outcome {
        guard let type = try itemType(at: file) else { return Outcome(action: .absent) }
        guard type == S_IFREG || type == S_IFLNK else {
            throw ConfigFile.InstallError(message: "\(file.path) exists but is not a regular file.")
        }
        try checkIsWritable(folder)
        // Read in a dry run too: a file that can't be read fails the real run.
        let isEdited = try type == S_IFREG && Data(contentsOf: file) != skill
        if dryRun { return Outcome(action: .wouldUninstall) }

        var outcome = Outcome(action: .uninstalled)
        if isEdited {
            let backup = ConfigFile.backupLocation(for: file, now: now())
            // Fails if something took the name after it was chosen; `rename` would overwrite that. Not every volume
            // can do it, and there the plain rename is better than keeping a skill the user asked to remove.
            var isRenamed = renamex_np(file.path, backup.path, UInt32(RENAME_EXCL)) == 0
            if !isRenamed, errno == ENOTSUP { isRenamed = rename(file.path, backup.path) == 0 }
            guard isRenamed else {
                let code = errno
                throw systemError("Cannot rename \(file.path)", code: code)
            }
            outcome.backupPath = backup.path
        } else {
            try remove(file)
        }
        outcome.note = removeFolderIfEmpty(folder)
        return outcome
    }

    /// Returns a note when the folder stays. That is never an error: without SKILL.md the skill is already gone.
    private func removeFolderIfEmpty(_ folder: URL) -> String? {
        let finderMetadata = ".DS_Store"
        // A folder that can't be listed goes on to `rmdir`, which refuses unless it is empty.
        let items = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        let kept = items.filter { $0 != finderMetadata }
        guard kept.isEmpty else {
            return "Kept \(folder.path): it still holds \(kept.count) other item(s), such as backups."
        }
        if !items.isEmpty { unlink(folder.appendingPathComponent(finderMetadata).path) }
        guard rmdir(folder.path) == 0 else {
            let code = errno
            return "Could not remove \(folder.path): \(String(cString: strerror(code)))."
        }
        return nil
    }

    /// The `S_IFMT` type of an item, not following links; nil when nothing is there. Any other failure to look is
    /// thrown: a folder ek-cli may not read must not be reported as `absent`.
    private func itemType(at url: URL) throws -> mode_t? {
        var status = stat()
        guard lstat(url.path, &status) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return nil }
            throw systemError("Cannot look up \(url.path)", code: code)
        }
        return status.st_mode & S_IFMT
    }

    /// Whether both lead to the same item once every link is followed. False when either leads nowhere.
    private func isSameItem(_ first: URL, _ second: URL) -> Bool {
        var one = stat()
        var other = stat()
        guard stat(first.path, &one) == 0, stat(second.path, &other) == 0 else { return false }
        return one.st_dev == other.st_dev && one.st_ino == other.st_ino
    }

    private func checkIsWritable(_ directory: URL) throws {
        guard fileManager.isWritableFile(atPath: directory.path) else {
            throw ConfigFile.InstallError(message: "Cannot write to \(directory.path): permission denied.")
        }
    }

    private func remove(_ file: URL) throws {
        guard unlink(file.path) == 0 else {
            let code = errno
            throw systemError("Cannot remove \(file.path)", code: code)
        }
    }

    private func systemError(_ problem: String, code: Int32) -> ConfigFile.InstallError {
        ConfigFile.InstallError(message: "\(problem): \(String(cString: strerror(code)))")
    }
}
