import Foundation

/// The clients whose config file ek-cli edits itself. The entry is at `mcpServers.ek-cli` in every one of them:
///
/// | Client              | File                                                              |
/// | ------------------- | ----------------------------------------------------------------- |
/// | Claude Desktop      | `~/Library/Application Support/Claude/claude_desktop_config.json` |
/// | LM Studio           | `mcp.json` in its home, see `lmStudioHome`                        |
/// | Pi                  | `$PI_CODING_AGENT_DIR` or `~/.pi/agent`, `/mcp.json`              |
/// | Antigravity (both)  | `~/.gemini/config/mcp_config.json`                                |
extension MCPInstaller {
    private static let serversKey = "mcpServers"

    var claudeDesktopDirectory: URL { home.appendingPathComponent("Library/Application Support/Claude") }

    /// LM Studio's own rule: the directory named in a pointer file, else the
    /// one older versions used if it is there, else `~/.lmstudio`.
    var lmStudioHome: URL {
        let pointer = home.appendingPathComponent(".lmstudio-home-pointer")
        if let named = try? String(contentsOf: pointer, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
            named.hasPrefix("/")
        {
            return URL(fileURLWithPath: named)
        }
        let cache = home.appendingPathComponent(".cache/lm-studio")
        return isDirectory(cache) ? cache : home.appendingPathComponent(".lmstudio")
    }

    private struct Config {
        let root: [String: Any]
        let servers: [String: Any]
        /// What the client has under ek-cli's name.
        let entry: [String: Any]?

        /// What to write to the file to change its servers and nothing else.
        func data(replacingServersWith servers: [String: Any]) throws -> Data {
            var data = try JSONSerialization.data(
                withJSONObject: root.merging([serversKey: servers]) { $1 },
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            return data
        }
    }

    func configFile(of client: MCPClient) throws -> URL {
        switch client {
        case .claudeDesktop:
            return claudeDesktopDirectory.appendingPathComponent("claude_desktop_config.json")
        case .lmStudio:
            return lmStudioHome.appendingPathComponent("mcp.json")
        case .agent(.pi):
            let directory =
                try location("PI_CODING_AGENT_DIR", for: client) ?? home.appendingPathComponent(".pi/agent")
            return directory.appendingPathComponent("mcp.json")
        case .agent(.antigravity), .agent(.antigravityIDE):
            return home.appendingPathComponent(".gemini/config/mcp_config.json")
        case .agent(.claude), .agent(.codex), .agent(.opencode):
            throw ConfigFile.InstallError(message: "\(client.displayName) is configured through its own program.")
        }
    }

    /// Adds the entry to `link`, or brings the one that is there up to date. `arguments` are what this client starts
    /// ek-cli with. An entry whose arguments are exactly `mcp --disclaim` keeps them.
    ///
    /// The file may be a link into a dotfiles directory. The link stays, and everything happens at its target: renaming
    /// a new file over the link would cut the config off from where the user keeps it.
    func register(in link: URL, arguments: [String], dryRun: Bool) throws -> Outcome {
        let file = try target(of: link)
        let original = try contents(of: file)
        let config: Config
        do {
            config = try parse(original ?? Data(), from: file)
        } catch {
            // ek-cli won't touch a config it can't use, so the error shows what to add by hand.
            let snippet = try Self.json([Self.serversKey: [Self.serverName: self.entry(arguments: arguments)]])
            throw ConfigFile.InstallError(
                message:
                    "\(ConfigFile.describe(error)) ek-cli left the file as it is. Fix it and run this again, or add "
                    + "the server by hand: \(snippet)")
        }
        let existing = config.entry
        // What belongs to a server at a URL, such as its headers, means nothing to one that is started as a program,
        // so nothing of it stays. Antigravity names the URL `serverUrl`.
        let kept = existing.flatMap { $0["url"] == nil && $0["serverUrl"] == nil ? $0 : nil } ?? [:]
        if startsServer(kept, arguments: arguments) {
            return Outcome(action: .unchanged, path: link.path)
        }

        let directory = file.deletingLastPathComponent()
        try ConfigFile.checkDirectoryIsCreatable(directory)
        if dryRun { return Outcome(action: existing == nil ? .wouldInstall : .wouldUpdate, path: link.path) }

        let hasFlag = kept["args"] as? [String] == Self.disclaimedArguments
        let entry = entry(arguments: hasFlag ? Self.disclaimedArguments : arguments)
        let servers = config.servers.merging([Self.serverName: kept.merging(entry) { $1 }]) { $1 }
        let updated = try config.data(replacingServersWith: servers)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = try replace(file, holding: original, with: updated)
        return Outcome(
            action: existing == nil ? .installed : .updated, path: link.path, backupPath: backup?.path)
    }

    /// Takes the entry out of `link`, if it is ek-cli's. Everything else stays, `mcpServers` too when that leaves it
    /// empty. A link is followed as in `register`.
    func unregister(_ client: MCPClient, in link: URL, dryRun: Bool) throws -> Outcome {
        let absent = Outcome(action: .absent, path: link.path)
        let file = try target(of: link)
        guard let original = try contents(of: file) else { return absent }
        let config: Config
        do {
            config = try parse(original, from: file)
        } catch {
            throw ConfigFile.InstallError(
                message:
                    "\(ConfigFile.describe(error)) ek-cli left the file as it is. Fix it, or delete "
                    + "\"\(Self.serverName)\" under \"\(Self.serversKey)\" by hand.")
        }
        guard let entry = config.entry else { return absent }
        guard isOwnEntry(entry, of: client) else {
            throw ConfigFile.InstallError(
                message:
                    "\(link.path) has an \(Self.serverName) entry that does not start ek-cli as an MCP server, so "
                    + "ek-cli left it. To remove it, delete \"\(Self.serverName)\" under \"\(Self.serversKey)\" in "
                    + "\(link.path).")
        }

        // Only now: a directory that can't be written is no problem when there is nothing to remove.
        try ConfigFile.checkDirectoryIsCreatable(file.deletingLastPathComponent())
        if dryRun { return Outcome(action: .wouldUninstall, path: link.path) }

        let servers = config.servers.filter { $0.key != Self.serverName }
        let backup = try replace(file, holding: original, with: config.data(replacingServersWith: servers))
        return Outcome(action: .uninstalled, path: link.path, backupPath: backup?.path)
    }

    private func entry(arguments: [String]) -> [String: Any] { ["command": executable, "args": arguments] }

    /// `file`, or what it leads to when it is a link.
    private func target(of file: URL) throws -> URL {
        let type = try? fileManager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        guard type == .typeSymbolicLink else { return file }
        guard let resolved = realpath(file.path, nil) else {
            throw ConfigFile.InstallError(
                message:
                    "\(file.path) is a symbolic link that can't be followed: \(String(cString: strerror(errno))).")
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    /// A blank file is an empty config. The errors only say what is wrong with the file; what to do about it depends on
    /// what the caller was going to change.
    private func parse(_ data: Data, from file: URL) throws -> Config {
        let isBlank = data.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
        let root = isBlank ? [:] : try Self.object(data, from: file)
        let servers = try Self.object(at: Self.serversKey, in: root, from: file) ?? [:]
        return Config(
            root: root, servers: servers, entry: try Self.object(at: Self.serverName, in: servers, from: file))
    }

    /// Writes `data` to `file` and returns the backup of what it held before, nil when there was no file. A new file is
    /// private: it can come to hold API keys for other servers.
    private func replace(_ file: URL, holding original: Data?, with data: Data) throws -> URL? {
        var backup: URL?
        if original != nil {
            let location = ConfigFile.backupLocation(for: file, now: now())
            // A copy rather than the bytes, to be as private as the file.
            try fileManager.copyItem(at: file, to: location)
            backup = location
        }
        do {
            try ConfigFile.atomicWrite(data, to: file, creatingWithMode: 0o600)
        } catch {
            // The original is untouched, so its backup is just clutter.
            if let backup { try? fileManager.removeItem(at: backup) }
            throw error
        }
        return backup
    }
}
