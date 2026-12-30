import Foundation

/// The clients that are configured through their own program: Claude Code, Codex and OpenCode.
///
/// ek-cli only asks these programs to show or to add its entry. Removing or replacing one is for the user to decide: a
/// row for an entry that differs fails and gives the commands to do it by hand.
extension MCPInstaller {
    /// What the client has under ek-cli's name.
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
            let remove = Self.shellCommand(program, ["mcp", "remove", "--scope", "user", Self.serverName])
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

    /// Why an add may have had no effect. A complaint is cut short: some programs print their whole usage.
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
        switch program {
        case .claude: return try claudeEntry(of: client)
        case .codex: return try codexEntry(of: client, at: programFile)
        case .opencode: return try opencodeEntry(of: client)
        }
    }

    /// Read from the file, because `claude mcp get` prints text for people.
    private func claudeEntry(of client: MCPClient) throws -> CurrentEntry {
        let file = (try location("CLAUDE_CONFIG_DIR", for: client) ?? home).appendingPathComponent(".claude.json")
        guard let data = try contents(of: file) else { return .absent }
        let config = try Self.object(data, from: file)
        guard let servers = try Self.object(at: "mcpServers", in: config, from: file),
            let entry = try Self.object(at: Self.serverName, in: servers, from: file)
        else { return .absent }
        // An entry without a type is one that is started as a program.
        let isProgram = entry["type"] == nil || entry["type"] as? String == "stdio"
        return isProgram && startsServer(entry) ? .same : .different(file: file)
    }

    /// Asked of the program, because Codex's config is TOML.
    private func codexEntry(of client: MCPClient, at programFile: URL) throws -> CurrentEntry {
        // Codex reads it as well; this only makes sure that it can be used.
        _ = try location("CODEX_HOME", for: client)
        let arguments = ["mcp", "get", Self.serverName, "--json"]
        let result = run(programFile, arguments)
        if let result, result.status != 0,
            [result.stdout, result.stderr].contains(where: { Self.text($0).contains("No MCP server named") })
        {
            return .absent
        }
        // Any other answer may hide an entry, so nothing is added after it.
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
        return startsServer(transport) ? .same : .different(file: nil)
    }

    /// OpenCode reads two files, and an entry can be in two places in each. Its own directory variable adds a directory
    /// to the usual one and does not replace it. Which entry of several it uses, and which file its `mcp add` writes,
    /// isn't known here, so every one has to match.
    private func opencodeEntry(of client: MCPClient) throws -> CurrentEntry {
        let base = try location("XDG_CONFIG_HOME", for: client) ?? home.appendingPathComponent(".config")
        var directories = [base.appendingPathComponent("opencode")]
        if let own = try location("OPENCODE_CONFIG_DIR", for: client), own.path != directories[0].path {
            directories.append(own)
        }
        let files = directories.flatMap { directory in
            ["opencode.json", "opencode.jsonc"].map { directory.appendingPathComponent($0) }
        }

        var current = CurrentEntry.absent
        for file in files {
            guard let data = try contents(of: file) else { continue }
            let config = try Self.object(data, from: file, options: .json5Allowed)
            guard let servers = try Self.object(at: "mcp", in: config, from: file) else { continue }
            let nested = try Self.object(at: "servers", in: servers, from: file) ?? [:]
            for entry in [nested[Self.serverName], servers[Self.serverName]].compactMap({ $0 }) {
                // `command` means nothing for a server at a URL; here it is one array of the program and its arguments.
                guard let entry = entry as? [String: Any], entry["url"] == nil, entry["type"] as? String != "remote",
                    let command = entry["command"] as? [String], let program = command.first,
                    startsServer(["command": program, "args": Array(command.dropFirst())])
                else { return .different(file: file) }
                current = .same
            }
        }
        return current
    }
}
