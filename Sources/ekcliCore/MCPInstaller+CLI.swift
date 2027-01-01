import Foundation

/// The clients that are configured through their own program: Claude Code, Codex and OpenCode.
///
/// An install only asks these programs to show or to add ek-cli's entry. Removing or replacing one is for the user to
/// decide: a row for an entry that differs fails and gives the commands to do it by hand.
///
/// An uninstall has `claude` and `codex` remove the entry, if it is ek-cli's. OpenCode has no command for that and its
/// config can hold comments, which a rewrite would lose, so there the row says what to delete by hand.
extension MCPInstaller {
    /// An entry under ek-cli's name in a client's config.
    struct FoundEntry {
        /// The entry as read: the object in the file; for Codex the `transport` object of `mcp get --json`; `[:]` for an
        /// OpenCode value that is not an object.
        let fields: [String: Any]
        /// Where it was read from, nil when a program was asked.
        let file: URL?
        /// The keys leading to it, e.g. ["mcpServers"] or ["mcp", "servers"]. Empty when a program was asked.
        let keyPath: [String]
    }

    /// What an install has to deal with under ek-cli's name.
    private enum CurrentEntry {
        case absent
        /// Starts this ek-cli as an MCP server.
        case same
        /// Anything else, found in `file` if ek-cli read it from one.
        case different(file: URL?)
    }

    func register(with client: MCPClient, through program: ClientProgram, dryRun: Bool) throws -> Outcome {
        let add = try addArguments(for: program)
        let addCommand = Self.shellCommand(program, add)
        guard let programFile = path(of: program) else {
            throw ConfigFile.InstallError(
                message:
                    "\(client.displayName) is set up through its \(program.rawValue) program, which isn't in any "
                    + "directory on PATH. Where it is, run: `\(addCommand)`")
        }

        switch try currentEntry(of: client, program, at: programFile) {
        case .same:
            return Outcome(action: .unchanged)
        case .different(let file):
            throw ConfigFile.InstallError(
                message: differentEntryMessage(client, program, file: file, addCommand: addCommand))
        case .absent:
            break
        }
        if dryRun { return Outcome(action: .wouldInstall) }

        let result = run(programFile, add)
        // The entry decides, not the exit status: a program can succeed to no effect, or fail after writing its config.
        if case .same? = try? currentEntry(of: client, program, at: programFile) {
            return Outcome(action: .installed)
        }
        throw ConfigFile.InstallError(
            message:
                "\(client.displayName) has no working ek-cli entry after `\(addCommand)`; run it by hand to see why. "
                + Self.explain(result, of: program))
    }

    /// The program's file in the first directory on `PATH` that has it. Relative directories are passed over: they
    /// would lead to whatever happens to be in the directory ek-cli is run from.
    func path(of program: ClientProgram) -> URL? {
        (environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent(program.rawValue) }
            .first { fileManager.isExecutableFile(atPath: $0.path) && !isDirectory($0) }
    }

    // MARK: - Commands

    private func addArguments(for program: ClientProgram) throws -> [String] {
        let command = [executable] + Self.serverArguments
        switch program {
        case .claude:
            let entry: [String: Any] = ["type": "stdio", "command": executable, "args": Self.serverArguments]
            return ["mcp", "add-json", "--scope", "user", Self.serverName, try Self.json(entry)]
        case .codex:
            return ["mcp", "add", Self.serverName, "--"] + command
        case .opencode:
            return ["mcp", "add", "--global", Self.serverName, "--"] + command
        }
    }

    private func differentEntryMessage(
        _ client: MCPClient, _ program: ClientProgram, file: URL?, addCommand: String
    ) -> String {
        var commands = "`\(addCommand)`"
        if program == .claude {
            // Claude Code refuses to add a server whose name is taken.
            let remove = Self.shellCommand(program, Self.claudeRemoveArguments)
            commands = "`\(remove)` and then \(commands)"
        }
        let place = file.map { " in \($0.path)" } ?? ""
        return "\(client.displayName) already has a different \(Self.serverName) entry\(place), and ek-cli does not "
            + "replace entries in this client. To replace it by hand, run \(commands)."
    }

    /// The command as it can be pasted into a shell.
    private static func shellCommand(_ program: ClientProgram, _ arguments: [String]) -> String {
        ([program.rawValue] + arguments).map(shellQuoted).joined(separator: " ")
    }

    /// `word` in single quotes, if it has a character a shell might not take
    /// literally. Within them only an apostrophe is special: it ends them.
    private static func shellQuoted(_ word: String) -> String {
        let isPlain = word.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || "0123456789_-./:".unicodeScalars.contains(scalar))
        }
        if isPlain, !word.isEmpty { return word }
        return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Why a command may have had no effect. A complaint is cut short: some programs print their whole usage.
    private static func explain(_ result: ProcessResult?, of program: ClientProgram) -> String {
        guard let result else { return "\(program.rawValue) could not be started, or did not finish in time." }
        let complaint = text(result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        if !complaint.isEmpty { return "\(program.rawValue) said: \(complaint.prefix(500))" }
        return "\(program.rawValue) exited with status \(result.status) and no error message."
    }

    private static func text(_ output: Data) -> String {
        String(bytes: output, encoding: .utf8) ?? ""
    }

    // MARK: - Current entry

    private func currentEntry(
        of client: MCPClient, _ program: ClientProgram, at programFile: URL
    ) throws -> CurrentEntry {
        let found: [FoundEntry]
        switch program {
        case .claude: found = try claudeEntries(of: client)
        case .codex: found = try codexEntries(of: client, at: programFile)
        case .opencode: found = try opencodeEntries(of: client)
        }
        // Which of several entries the client uses isn't known here, so every one has to match.
        if let other = found.first(where: { !startsServer($0, of: program) }) { return .different(file: other.file) }
        return found.isEmpty ? .absent : .same
    }

    /// Whether the entry starts this ek-cli, in the form `program` writes it.
    private func startsServer(_ entry: FoundEntry, of program: ClientProgram) -> Bool {
        let fields = entry.fields
        switch program {
        case .claude:
            // An entry without a type is one that is started as a program.
            return (fields["type"] == nil || fields["type"] as? String == "stdio") && startsServer(fields)
        case .codex:
            return startsServer(fields)
        case .opencode:
            // `command` means nothing for a server at a URL; here it is one array of the program and its arguments.
            guard fields["url"] == nil, fields["type"] as? String != "remote",
                let command = fields["command"] as? [String], let head = command.first
            else { return false }
            return startsServer(["command": head, "args": Array(command.dropFirst())])
        }
    }

    /// Read from the file, because `claude mcp get` prints text for people.
    func claudeEntries(of client: MCPClient) throws -> [FoundEntry] {
        let file = (try location("CLAUDE_CONFIG_DIR", for: client) ?? home).appendingPathComponent(".claude.json")
        guard let data = try contents(of: file) else { return [] }
        let config = try Self.object(data, from: file)
        guard let servers = try Self.object(at: "mcpServers", in: config, from: file),
            let entry = try Self.object(at: Self.serverName, in: servers, from: file)
        else { return [] }
        return [FoundEntry(fields: entry, file: file, keyPath: ["mcpServers"])]
    }

    /// Asked of the program, because Codex's config is TOML.
    func codexEntries(of client: MCPClient, at programFile: URL) throws -> [FoundEntry] {
        // Codex reads it as well; this only makes sure that it can be used.
        _ = try location("CODEX_HOME", for: client)
        let arguments = ["mcp", "get", Self.serverName, "--json"]
        let result = run(programFile, arguments)
        if let result, result.status != 0,
            [result.stdout, result.stderr].contains(where: { Self.text($0).contains("No MCP server named") })
        {
            return []
        }
        // Any other answer may hide an entry, so nothing is added or removed after it.
        guard let result, result.status == 0,
            let answer = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any],
            let transport = answer["transport"] as? [String: Any]
        else {
            let reason =
                result?.status == 0
                ? "Its answer is not what ek-cli expects." : Self.explain(result, of: .codex)
            throw ConfigFile.InstallError(
                message:
                    "Cannot tell whether \(client.displayName) already has an \(Self.serverName) entry: "
                    + "`\(Self.shellCommand(.codex, arguments))` failed. \(reason)")
        }
        return [FoundEntry(fields: transport, file: nil, keyPath: [])]
    }

    /// OpenCode reads two files, and an entry can be in two places in each. Its own directory variable adds a directory
    /// to the usual one and does not replace it. The file in `OPENCODE_CONFIG` is read too, after the others, because
    /// OpenCode 2.x takes a config file from that variable. Which entry of several it uses, and which file its `mcp add`
    /// writes, isn't known here, so every one is returned.
    func opencodeEntries(of client: MCPClient) throws -> [FoundEntry] {
        let base = try location("XDG_CONFIG_HOME", for: client) ?? home.appendingPathComponent(".config")
        var directories = [base.appendingPathComponent("opencode")]
        if let own = try location("OPENCODE_CONFIG_DIR", for: client),
            own.standardizedFileURL.path != directories[0].standardizedFileURL.path
        {
            directories.append(own)
        }
        var files = directories.flatMap { directory in
            ["opencode.json", "opencode.jsonc"].map { directory.appendingPathComponent($0) }
        }
        // It may name one of the files above, in any spelling. Read twice, its entry would count as two.
        if let own = try location("OPENCODE_CONFIG", for: client),
            !files.contains(where: { $0.standardizedFileURL.path == own.standardizedFileURL.path })
        {
            files.append(own)
        }

        var found: [FoundEntry] = []
        for file in files {
            guard let data = try contents(of: file) else { continue }
            let config = try Self.object(data, from: file, options: .json5Allowed)
            guard let servers = try Self.object(at: "mcp", in: config, from: file) else { continue }
            let nested = try Self.object(at: "servers", in: servers, from: file) ?? [:]
            for (parent, keyPath) in [(nested, ["mcp", "servers"]), (servers, ["mcp"])] {
                guard let entry = parent[Self.serverName] else { continue }
                found.append(FoundEntry(fields: entry as? [String: Any] ?? [:], file: file, keyPath: keyPath))
            }
        }
        return found
    }
}

// MARK: - Uninstall

extension MCPInstaller {
    private static let claudeRemoveArguments = ["mcp", "remove", "--scope", "user", serverName]
    private static let codexRemoveArguments = ["mcp", "remove", serverName]

    /// `lenient` only matters for Codex: without its program nobody can tell whether there is an entry. The other two
    /// are looked up in files.
    func unregister(
        from client: MCPClient, through program: ClientProgram, lenient: Bool, dryRun: Bool
    ) throws -> Outcome {
        switch program {
        case .claude: return try unregisterFromClaude(client, dryRun: dryRun)
        case .codex: return try unregisterFromCodex(client, lenient: lenient, dryRun: dryRun)
        case .opencode: return try deletionByHand(from: client)
        }
    }

    /// The file is read before the program is looked for: without an entry, the program isn't needed.
    private func unregisterFromClaude(_ client: MCPClient, dryRun: Bool) throws -> Outcome {
        guard let entry = try claudeEntries(of: client).first else { return Outcome(action: .absent) }
        let remove = Self.shellCommand(.claude, Self.claudeRemoveArguments)
        guard isOwnEntry(entry.fields, of: client) else {
            throw otherServerError(client, file: entry.file, remove: remove)
        }
        guard let programFile = path(of: .claude) else {
            throw ConfigFile.InstallError(
                message:
                    "\(client.displayName) is changed through its claude program, which isn't in any directory on "
                    + "PATH. Where it is, run: `\(remove)`")
        }
        let note = Self.lossNote(Self.extraKeys(of: entry.fields))
        if dryRun { return Outcome(action: .wouldUninstall, note: note) }

        let result = run(programFile, Self.claudeRemoveArguments)
        // As for an add, the entry decides, not the exit status.
        guard try claudeEntries(of: client).isEmpty else {
            throw ConfigFile.InstallError(
                message:
                    "\(client.displayName) still has the \(Self.serverName) entry after `\(remove)`; run it by hand to "
                    + "see why. \(Self.explain(result, of: .claude))")
        }
        return Outcome(action: .uninstalled, note: note)
    }

    private func unregisterFromCodex(_ client: MCPClient, lenient: Bool, dryRun: Bool) throws -> Outcome {
        let remove = Self.shellCommand(.codex, Self.codexRemoveArguments)
        guard let programFile = path(of: .codex) else {
            let advice =
                "\(client.displayName)'s codex program isn't in any directory on PATH, so ek-cli can't tell whether "
                + "\(client.displayName) has an entry. Where it is, run: `\(remove)`"
            guard lenient else { throw ConfigFile.InstallError(message: advice) }
            // Of no interest to someone who never had Codex.
            return Outcome(action: .skipped, note: isDirectory(directory(of: client)) ? advice : nil)
        }

        guard let entry = try codexEntries(of: client, at: programFile).first else { return Outcome(action: .absent) }
        guard isOwnEntry(entry.fields, of: client) else { throw otherServerError(client, file: nil, remove: remove) }
        // Not every key, as for Claude Code: Codex also prints those that the user never set.
        let hasEnvironment = (entry.fields["env"] as? [String: Any])?.isEmpty == false
        let note = Self.lossNote(hasEnvironment ? ["env"] : [])
        if dryRun { return Outcome(action: .wouldUninstall, note: note) }

        let result = run(programFile, Self.codexRemoveArguments)
        guard try codexEntries(of: client, at: programFile).isEmpty else {
            throw ConfigFile.InstallError(
                message:
                    "\(client.displayName) still has an \(Self.serverName) entry after `\(remove)`. It may come from a "
                    + "project or profile config, which that command does not change. "
                    + Self.explain(result, of: .codex))
        }
        return Outcome(action: .uninstalled, note: note)
    }

    /// Names every place at once: an entry that is left in one of them can still be the one OpenCode uses.
    private func deletionByHand(from client: MCPClient) throws -> Outcome {
        let found = try opencodeEntries(of: client)
        guard !found.isEmpty else { return Outcome(action: .absent) }
        func place(_ entry: FoundEntry) -> String {
            "under \"\(entry.keyPath.joined(separator: "."))\" in \(entry.file?.path ?? "its config")"
        }
        let warnings = found.filter { !isOwnEntry($0.fields, of: client) }.map {
            " The entry \(place($0)) is not one that starts ek-cli; delete it only if you mean to."
        }
        return Outcome(
            action: .failed, path: found[0].file?.path,
            error: "\(client.displayName) has no command to remove an MCP server, and ek-cli does not rewrite its "
                + "config. To remove the server, delete \"\(Self.serverName)\" "
                + found.map(place).joined(separator: ", and ")
                + ", then restart \(client.displayName). Run this command again to check: it should report \"absent\"."
                + warnings.joined())
    }

    private func otherServerError(_ client: MCPClient, file: URL?, remove: String) -> ConfigFile.InstallError {
        let place = file.map { " in \($0.path)" } ?? ""
        return ConfigFile.InstallError(
            message:
                "\(client.displayName) has an \(Self.serverName) entry\(place) that does not start ek-cli as an MCP "
                + "server, so ek-cli left it. To remove it, run `\(remove)`.")
    }

    /// What a Claude Code entry has beyond what an install writes, leaving out what is empty.
    private static func extraKeys(of entry: [String: Any]) -> [String] {
        entry.filter { key, value in
            !["type", "command", "args"].contains(key) && !isEmpty(value)
        }.keys.sorted()
    }

    private static func isEmpty(_ value: Any) -> Bool {
        switch value {
        case is NSNull: return true
        case let text as String: return text.isEmpty
        case let list as [Any]: return list.isEmpty
        case let object as [String: Any]: return object.isEmpty
        default: return false
        }
    }

    /// These clients make no backup, so the row says what goes with the entry. Only the keys: a value can be a secret.
    private static func lossNote(_ keys: [String]) -> String? {
        keys.isEmpty ? nil : "The entry also had: \(keys.joined(separator: ", "))."
    }
}
