import Foundation

public struct MCPInstallResult: Equatable, Sendable {
    public enum Action: String, Sendable {
        case installed
        case updated
        case unchanged
        case wouldInstall = "would-install"
        case wouldUpdate = "would-update"
        case uninstalled
        case wouldUninstall = "would-uninstall"
        /// Nothing of ek-cli's was there to uninstall, which is no failure.
        case absent
        case skipped
        case failed
    }

    public let client: MCPClient
    /// The config file, for a client whose file ek-cli edits itself and for an OpenCode uninstall that failed because
    /// the entry has to be deleted by hand. Claude Code and Codex have none: their programs make the change.
    public let path: String?
    public let action: Action
    public let backupPath: String?
    public let error: String?
    public let note: String?

    /// Row for JSON / CSV / text output. Unset keys are omitted, not null.
    public var dictionary: [String: Any] {
        var row: [String: Any] = [
            "agent": client.name,
            "displayName": client.displayName,
            "action": action.rawValue,
        ]
        if let path { row["path"] = path }
        if let backupPath { row["backupPath"] = backupPath }
        if let error { row["error"] = error }
        if let note { row["note"] = note }
        return row
    }
}

/// Registers `ek-cli mcp` as an MCP server with other apps, and removes it again.
///
/// For most clients, ek-cli edits the JSON config file (MCPInstaller+Files.swift). Claude Code, Codex and OpenCode have
/// a program that adds the entry, which knows their config better than ek-cli (MCPInstaller+CLI.swift). Those of Claude
/// Code and Codex remove it too; OpenCode's can't, so there an uninstall only says what to delete by hand.
///
/// Home, environment and the way to run a program are injected, so tests never touch the real `~` or run a real client.
public struct MCPInstaller {
    static let serverName = "ek-cli"
    static let serverArguments = ["mcp"]
    /// With the flag, the server restarts itself as its own program for macOS privacy. LM Studio needs that: it starts
    /// servers as plain children and declares no use of Calendar, so macOS would refuse access without asking. With
    /// other clients a user may have added the flag by hand.
    static let disclaimedArguments = serverArguments + ["--disclaim"]

    let home: URL
    let environment: [String: String]
    /// The absolute path of ek-cli, which the clients will start.
    let executable: String
    let run: (_ executable: URL, _ arguments: [String]) -> ProcessResult?
    let now: () -> Date
    let fileManager = FileManager.default
    /// Knows where the coding agents keep their config.
    private let agents: SkillInstaller

    public init(
        home: URL, environment: [String: String], executable: String,
        run: @escaping (_ executable: URL, _ arguments: [String]) -> ProcessResult?,
        now: @escaping () -> Date = Date.init
    ) {
        self.home = home
        self.environment = environment
        self.executable = executable
        self.run = run
        self.now = now
        // Only asked about the user's own config, never about a project's.
        agents = SkillInstaller(home: home, projectDirectory: home, environment: environment)
    }

    /// The path to register for the running ek-cli: absolute, because a client starts it from any directory. Links are
    /// kept, since Homebrew's survives an upgrade and the versioned directory it leads to doesn't.
    public static func registeredPath(executablePath: String, workingDirectory: String) -> String {
        let path = executablePath.hasPrefix("/") ? executablePath : "\(workingDirectory)/\(executablePath)"
        var components: [Substring] = []
        for component in path.split(separator: "/") where component != "." {
            if component == ".." { _ = components.popLast() } else { components.append(component) }
        }
        return "/" + components.joined(separator: "/")
    }

    // MARK: - Detection

    /// The clients this Mac has. One that is configured through its program needs that too.
    public func detectedClients() -> [MCPClient] {
        MCPClient.allCases.filter(isDetected)
    }

    private func isDetected(_ client: MCPClient) -> Bool {
        if let program = client.program, path(of: program) == nil { return false }
        return isDirectory(directory(of: client))
    }

    /// The directory whose existence means the client is there.
    func directory(of client: MCPClient) -> URL {
        switch client {
        case .claudeDesktop: return claudeDesktopDirectory
        case .lmStudio: return lmStudioHome
        case .agent(let agent): return agents.configDirectory(for: agent)
        }
    }

    func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The error for `ek-cli mcp install` without `--agent`. It says what to run, keeping the user's `dryRun`.
    public func clientRequiredMessage(dryRun: Bool) -> String {
        let detected = detectedClients().map(\.name)
        let found: String
        if detected.isEmpty {
            let looked = MCPClient.allCases.map { directory(of: $0).path(abbreviatingHome: home) }
            let programs = MCPClient.allCases.compactMap(\.program?.rawValue)
            found =
                "No supported clients detected (looked for \(looked.joined(separator: ", ")), and on PATH for "
                + "\(programs.joined(separator: ", ")))."
        } else {
            var command = (["ek-cli mcp install"] + detected.map { "--agent \($0)" }).joined(separator: " ")
            if dryRun { command += " --dry-run" }
            found =
                "Detected on this Mac: \(detected.joined(separator: ", ")). Run `\(command)` to register ek-cli "
                + "with them."
        }
        return "No client chosen, so nothing was changed. \(found) Valid --agent values: "
            + MCPClientSelection.allValueStrings.joined(separator: ", ") + "."
    }

    // MARK: - Install

    /// What happened to one client's config, before it becomes a row.
    struct Outcome {
        let action: MCPInstallResult.Action
        var path: String?
        var backupPath: String?
        var error: String?
        /// What else the user should know. `result(for:_:)` adds it to the row's note, after the restart sentence that it
        /// writes itself.
        var note: String?
    }

    /// One row per client. With `onlyDetected`, a client this Mac doesn't have is skipped, which is no failure.
    public func install(clients: [MCPClient], onlyDetected: Bool, dryRun: Bool) -> [MCPInstallResult] {
        // Both Antigravity variants read one file. It is written once, and each of them reports how that went. The
        // two get the same arguments, so the path is enough of a key. Should Pi be pointed at LM Studio's file, LM
        // Studio comes first and its flag suits Pi as well.
        var outcomes: [String: Outcome] = [:]
        return clients.map { client in
            guard !onlyDetected || isDetected(client) else {
                return result(for: client, Outcome(action: .skipped))
            }
            if let program = client.program {
                return result(
                    for: client, attempt { try register(with: client, through: program, dryRun: dryRun) })
            }
            let arguments = client == .lmStudio ? Self.disclaimedArguments : Self.serverArguments
            return fileResult(for: client, sharing: &outcomes) { file in
                try register(in: file, arguments: arguments, dryRun: dryRun)
            }
        }
    }

    /// The row of a client whose file ek-cli edits. `outcomes` has what was done so far, by the file's path: a file
    /// that is in it is not changed again.
    private func fileResult(
        for client: MCPClient, sharing outcomes: inout [String: Outcome], _ change: (URL) throws -> Outcome
    ) -> MCPInstallResult {
        do {
            let file = try configFile(of: client)
            let outcome = outcomes[file.path] ?? attempt(path: file.path) { try change(file) }
            outcomes[file.path] = outcome
            return result(for: client, outcome)
        } catch {
            return result(for: client, Outcome(action: .failed, error: ConfigFile.describe(error)))
        }
    }

    private func attempt(path: String? = nil, _ change: () throws -> Outcome) -> Outcome {
        do {
            return try change()
        } catch {
            return Outcome(action: .failed, path: path, error: ConfigFile.describe(error))
        }
    }

    private func result(for client: MCPClient, _ outcome: Outcome) -> MCPInstallResult {
        var notes: [String] = []
        switch outcome.action {
        case .installed, .updated:
            notes.append("Restart \(client.displayName) to load the server.")
            if executable.contains("/.build/") {
                notes.append("ek-cli is in a build folder; the entry breaks when it is cleaned.")
            }
        case .uninstalled:
            notes.append("Restart \(client.displayName) to unload the server.")
        default:
            break
        }
        if let note = outcome.note { notes.append(note) }
        return MCPInstallResult(
            client: client, path: outcome.path, action: outcome.action, backupPath: outcome.backupPath,
            error: outcome.error, note: notes.isEmpty ? nil : notes.joined(separator: " "))
    }

    /// The command's whole JSON payload. `status` is `error` if any client failed, but every row is still reported.
    public static func output(_ results: [MCPInstallResult], dryRun: Bool) -> CommandOutput {
        output(results, dryRun: dryRun, failure: "Failed to register ek-cli with")
    }

    /// `failure` is the error when a client failed, up to the names of those that did.
    private static func output(_ results: [MCPInstallResult], dryRun: Bool, failure: String) -> CommandOutput {
        var payload: [String: Any] = [
            "results": results.map(\.dictionary),
            "count": results.count,
            "dryRun": dryRun,
        ]
        let failed = results.filter { $0.action == .failed }
        if !failed.isEmpty {
            payload["status"] = "error"
            payload["error"] = "\(failure) " + failed.map(\.client.displayName).joined(separator: ", ")
        }
        return CommandOutput.success(payload)
    }

    // MARK: - Reading configs

    /// The location `key` names, nil when it isn't set. A relative one is an error: using the default instead would
    /// report success for a file the client never reads.
    func location(_ key: String, for client: MCPClient) throws -> URL? {
        guard let value = environment[key], !value.isEmpty else { return nil }
        if let location = ConfigFile.path(fromEnvironment: key, home: home, environment: environment) {
            return location
        }
        throw ConfigFile.InstallError(
            message:
                "\(key) is set to \"\(value)\", which isn't an absolute path, so ek-cli can't tell where "
                + "\(client.displayName) keeps its settings. Set it to an absolute path.")
    }

    /// The file's contents, nil when there is no file. Any other failure to read it is an error: it may hide an entry.
    func contents(of file: URL) throws -> Data? {
        var info = stat()
        if lstat(file.path, &info) != 0, errno == ENOENT || errno == ENOTDIR { return nil }
        guard stat(file.path, &info) == 0 else {
            throw ConfigFile.InstallError(message: "Cannot read \(file.path): \(String(cString: strerror(errno))).")
        }
        // Reading a pipe would wait for a writer.
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw ConfigFile.InstallError(message: "\(file.path) is not a regular file.")
        }
        do {
            return try Data(contentsOf: file)
        } catch {
            throw ConfigFile.InstallError(message: "Cannot read \(file.path): \(ConfigFile.describe(error))")
        }
    }

    static func object(
        _ data: Data, from file: URL, options: JSONSerialization.ReadingOptions = []
    ) throws -> [String: Any] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: options) else {
            throw ConfigFile.InstallError(message: "\(file.path) is not valid JSON.")
        }
        guard let object = root as? [String: Any] else {
            throw ConfigFile.InstallError(message: "\(file.path) does not hold a JSON object.")
        }
        return object
    }

    static func object(at key: String, in parent: [String: Any], from file: URL) throws -> [String: Any]? {
        guard let value = parent[key] else { return nil }
        guard let object = value as? [String: Any] else {
            throw ConfigFile.InstallError(message: "\"\(key)\" in \(file.path) is not an object.")
        }
        return object
    }

    /// `object` as compact JSON, in a form that is the same every time.
    static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    /// Whether `entry` starts this ek-cli as an MCP server, with `arguments` or with the flag, which is never wrong to
    /// have. Its other keys, such as `env`, are the user's and make no difference.
    func startsServer(_ entry: [String: Any], arguments: [String] = Self.serverArguments) -> Bool {
        guard entry["command"] as? String == executable, let current = entry["args"] as? [String] else { return false }
        return current == arguments || current == Self.disclaimedArguments
    }
}

// MARK: - Uninstall

extension MCPInstaller {
    /// One row per client. Whether this Mac has the client makes no difference: an entry can outlive the app, and then
    /// it is still there to remove.
    ///
    /// `lenient`: the user passed `--agent all`. Only changes what an unreachable Codex reports (skipped, not failed).
    public func uninstall(clients: [MCPClient], lenient: Bool, dryRun: Bool) -> [MCPInstallResult] {
        // As for install: clients that read one file share its one change. A second look would find nothing.
        var outcomes: [String: Outcome] = [:]
        return clients.map { client in
            if let program = client.program {
                return result(
                    for: client,
                    attempt { try unregister(from: client, through: program, lenient: lenient, dryRun: dryRun) })
            }
            return fileResult(for: client, sharing: &outcomes) { file in
                try unregister(client, in: file, dryRun: dryRun)
            }
        }
    }

    /// Whether an entry under ek-cli's name is one that starts an ek-cli, and so may be removed. Broader than
    /// `startsServer`: an ek-cli at another path, such as one from before a move to Homebrew, counts too, and so do
    /// arguments after `mcp`. A server at a URL never does, whatever its other keys say.
    func isOwnEntry(_ fields: [String: Any], of client: MCPClient) -> Bool {
        let isOpenCode = client == .agent(.opencode)
        guard fields["url"] == nil, fields["serverUrl"] == nil else { return false }
        if let type = fields["type"], type as? String != (isOpenCode ? "local" : "stdio") { return false }

        // OpenCode has the command and its arguments in one array.
        let words = fields["command"] as? [Any] ?? []
        let command = (isOpenCode ? words.first : fields["command"]) as? String
        let arguments = isOpenCode ? Array(words.dropFirst()) : fields["args"] as? [Any] ?? []
        guard let command, arguments.first as? String == Self.serverArguments[0] else { return false }
        return command == executable || command.split(separator: "/").last == "ek-cli"
    }

    /// The error for `ek-cli mcp uninstall` without `--agent`. It doesn't say what was detected: a client that isn't
    /// can still have the entry.
    public func clientRequiredForUninstallMessage() -> String {
        "No client chosen, so nothing was changed. Run `ek-cli mcp uninstall --agent all --dry-run` to see where "
            + "ek-cli is registered. Valid --agent values: "
            + MCPClientSelection.allValueStrings.joined(separator: ", ") + "."
    }

    /// The command's whole JSON payload, as `output` is for an install.
    public static func uninstallOutput(_ results: [MCPInstallResult], dryRun: Bool) -> CommandOutput {
        output(results, dryRun: dryRun, failure: "Failed to unregister ek-cli from")
    }
}
