import ArgumentParser
import Foundation
import MCP
import ekcliCore

/// `ek-cli mcp`: each tool call runs ek-cli again as a child process, so it behaves like the command it stands for.
/// Stdout carries the protocol: nothing here may print to it.
struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve ek-cli's commands as tools to an MCP client.",
        // The parser would print `ek-cli mcp <subcommand>`, which hides that the command alone is the server.
        usage: """
            ek-cli mcp
            ek-cli mcp install --agent <agent> ... [--dry-run]
            ek-cli mcp uninstall --agent <agent> ... [--dry-run]
            """,
        discussion: """
            An MCP (Model Context Protocol) client is an app such as Claude Desktop or LM \
            Studio that lets an AI model use tools. The client starts this command itself and \
            talks to it over standard input and output, so there is nothing to type here. The \
            server stops when the client closes its end.

            To register ek-cli with your client, run `ek-cli mcp install`.
            """,
        subcommands: [MCPInstallCommand.self, MCPUninstallCommand.self]
    )

    @Flag(name: .long, help: .hidden)
    var disclaim = false

    /// Never returns. The server runs in a task, because `Ekcli` has to stay a synchronous command: an async root
    /// would move every other command off the main thread, whose run loop geocoding needs.
    func run() throws {
        // First: the restarted server redoes everything below, and needs all the client has already written to stdin.
        if disclaim {
            let reason = Self.restartAsOwnProgram(executable: Self.executable.path)
            Self.complain(
                "ek-cli mcp: --disclaim did not work: \(reason). Calendar and Reminders requests stay with the app that started ek-cli."
            )
        }
        // SIGPIPE needs no handling: the SDK's transport turns it off for its
        // output, and a client that has gone is an error like any other.
        if isatty(STDIN_FILENO) == 1 {
            Self.complain(
                "This is an MCP server, to be started by an MCP client. Register it with `ek-cli mcp install`.")
        }
        Task {
            do {
                try await Self.serve()
                Foundation.exit(0)
            } catch {
                Self.complain("ek-cli mcp: \(error.localizedDescription)")
                Foundation.exit(1)
            }
        }
        dispatchMain()
    }

    /// Replaces this process with `executable mcp`, started as its own program for macOS privacy. Returns only when
    /// that failed, with the reason.
    ///
    /// macOS asks for Calendar and Reminders access in the name of the app that started ek-cli, and refuses without
    /// a prompt when that app declares no Calendar usage, as LM Studio does. The private function that changes this
    /// is looked up at run time: linking it would keep every ek-cli command from starting on a macOS without it.
    static func restartAsOwnProgram(executable: String) -> String {
        // RTLD_DEFAULT, a macro that Swift doesn't import.
        let everyLibrary = UnsafeMutableRawPointer(bitPattern: -2)
        let name = "responsibility_spawnattrs_setdisclaim"
        guard let symbol = dlsym(everyLibrary, name) else { return "this macOS has no \(name)" }
        typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        let setDisclaim = unsafeBitCast(symbol, to: SetDisclaim.self)

        // These calls return their error and leave `errno` alone.
        func failure(of step: String, _ code: Int32) -> String {
            "\(step) failed: \(String(cString: strerror(code)))"
        }
        var attributes: posix_spawnattr_t?
        var code = posix_spawnattr_init(&attributes)
        guard code == 0 else { return failure(of: "posix_spawnattr_init", code) }
        defer { posix_spawnattr_destroy(&attributes) }

        // SETEXEC replaces this process instead of starting a child, so the client keeps its process and its pipes.
        code = posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC))
        guard code == 0 else { return failure(of: "posix_spawnattr_setflags", code) }
        code = setDisclaim(&attributes, 1)
        guard code == 0 else { return failure(of: name, code) }

        // Without `--disclaim`, or the new process would restart itself forever.
        let arguments = [strdup(executable), strdup("mcp"), nil]
        defer { for argument in arguments { free(argument) } }
        code = posix_spawn(nil, executable, nil, &attributes, arguments, environ)
        return failure(of: "posix_spawn of \(executable)", code)
    }

    /// Serves until the client closes stdin; throws when reading it fails. The SDK then cancels the calls it has not
    /// answered, but a child that has already started finishes on its own.
    private static func serve() async throws {
        let server = Server(
            name: "ek-cli", version: Ekcli.configuration.version, instructions: CommandTool.instructions,
            capabilities: [.tools])
        let runner = ChildRunner(executable: executable)
        // First in the list: it is what a model needs before any date.
        await server.addTool(NowTool.tool) { arguments, _ in
            .text(try NowTool.result(arguments), isError: false)
        }
        for command in try CommandTool.all(dumpHelp: Ekcli._dumpHelp()) {
            await server.addTool(command.tool) { arguments, _ in
                // The SDK reports a `ToolArgumentError` to the client as the call's result, so nothing runs for a
                // malformed call. Checked here as well, so that it isn't kept waiting for its turn.
                _ = try command.commandLine(arguments)
                let (text, isError) = try await runner.call(command, arguments)
                return .text(text, isError: isError)
            }
        }
        try await server.start(transport: StdioTransport())
        try await server.waitUntilFinished()
    }

    /// The text a client gets for a finished command; nil is one that could not be started.
    ///
    /// Commands print their result on stdout, errors included, ending in a newline meant for a terminal. Only what the
    /// parser rejects goes to stderr, followed by a usage of the command line, not of the tool, so it is left out.
    static func resultText(_ result: ProcessResult?) -> (text: String, isError: Bool) {
        guard let result else { return ("ek-cli could not be started.", true) }
        let isError = result.status != 0
        guard result.stdout.isEmpty else {
            let printed = result.stdout.last == 0x0A ? result.stdout.dropLast() : result.stdout
            return (text(printed), isError)
        }

        let complaint = text(result.stderr)
            .components(separatedBy: "\n")
            .prefix { !$0.hasPrefix("Usage:") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard complaint.isEmpty else { return (complaint, isError) }
        return ("ek-cli exited with status \(result.status) and printed nothing.", isError)
    }

    /// The running ek-cli's absolute path, symlinks kept: one like Homebrew's survives an upgrade, its target doesn't.
    static var executable: URL {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        _NSGetExecutablePath(&path, &size)
        let name = FileManager.default.string(withFileSystemRepresentation: path, length: strlen(path))
        return URL(fileURLWithPath: name).absoluteURL
    }

    private static func text(_ output: Data) -> String {
        String(bytes: output, encoding: .utf8) ?? "ek-cli printed \(output.count) bytes that are not UTF-8."
    }

    private static func complain(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }
}

/// `ek-cli mcp install`. It never prompts, which keeps it scriptable.
struct MCPInstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Register ek-cli as an MCP server with AI apps and coding agents.",
        discussion: """
            Registers the path of this ek-cli, with the argument mcp, for your user account. \
            LM Studio also gets --disclaim, which makes ek-cli answer to macOS for Calendar and \
            Reminders access itself. Each client is changed only when --agent names it. \
            Without --agent nothing is written, and the error names the clients detected on \
            this Mac with the command to run for them, or says that none was found. --agent all \
            stands for the detected clients only; the others are reported as skipped.

            Claude Desktop, LM Studio, Pi and Antigravity have a JSON config file, which is \
            backed up beside itself before it is changed. Claude Code, Codex and OpenCode are \
            set up through their own command-line programs. If one of these three already has a \
            different ek-cli entry, it is never replaced: the error gives the commands to do that \
            by hand. Does not request Calendar or Reminders access.
            """
    )

    @Option(
        name: .customLong("agent"),
        help: ArgumentHelp(
            "Client to register with. Repeat for several, or pass 'all' for every client detected on this Mac. Nothing is written without it.",
            valueName: "agent")
    )
    var clients: [MCPClientSelection] = []

    @Flag(name: .long, help: "Report what would change without writing anything.")
    var dryRun: Bool = false

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let environment = ProcessInfo.processInfo.environment
        let installer = MCPInstaller(
            home: homeDirectory(in: environment), environment: environment,
            executable: MCPInstaller.registeredPath(
                executablePath: MCPCommand.executable.path,
                workingDirectory: FileManager.default.currentDirectoryPath),
            run: { ProcessRunner.run($0, arguments: $1, timeout: 30) })

        guard !clients.isEmpty else {
            throw failure(installer.clientRequiredMessage(dryRun: dryRun), format: outputFormat.format)
        }
        let results = installer.install(
            clients: MCPClientSelection.resolve(clients), onlyDetected: clients.contains(.all), dryRun: dryRun)
        print(MCPInstaller.output(results, dryRun: dryRun).format(outputFormat.format))
        if results.contains(where: { $0.action == .failed }) {
            throw ExitCode.failure
        }
    }
}

/// `ek-cli mcp uninstall`. Like `mcp install` it never prompts; `--dry-run` is the way to look first.
struct MCPUninstallCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "uninstall",
        abstract: "Remove ek-cli's MCP server entry from AI apps and coding agents.",
        discussion: """
            Each client is changed only when --agent names it. Without --agent nothing is \
            changed, and the error gives the command that shows where ek-cli is registered. \
            --agent all looks at every supported client, installed or not. It does not ask for \
            confirmation: use --dry-run to look first. Does not request Calendar or Reminders \
            access. Restart the app afterwards to unload the server.

            Only an entry named ek-cli that starts an ek-cli as an MCP server is removed. \
            Anything else under that name is left as it is, and its row fails and says how to \
            remove it by hand.

            Claude Desktop, LM Studio, Pi and Antigravity have a JSON config file, which is \
            backed up beside itself before it is changed (backupPath in the row). Claude Code \
            and Codex are changed through their own programs, claude and codex. OpenCode has no \
            command to remove a server, and ek-cli does not rewrite its config: if it has an \
            entry, the row fails and names what to delete by hand, and in which file.
            """
    )

    @Option(
        name: .customLong("agent"),
        help: ArgumentHelp(
            "Client to remove ek-cli from. Repeat for several, or pass 'all' for every supported client. Nothing is removed without it.",
            valueName: "agent")
    )
    var clients: [MCPClientSelection] = []

    @Flag(name: .long, help: "Report what would be removed without changing anything.")
    var dryRun: Bool = false

    @OptionGroup var outputFormat: OutputFormatOptions

    func run() throws {
        let environment = ProcessInfo.processInfo.environment
        let installer = MCPInstaller(
            home: homeDirectory(in: environment), environment: environment,
            executable: MCPInstaller.registeredPath(
                executablePath: MCPCommand.executable.path,
                workingDirectory: FileManager.default.currentDirectoryPath),
            run: { ProcessRunner.run($0, arguments: $1, timeout: 30) })

        guard !clients.isEmpty else {
            throw failure(installer.clientRequiredForUninstallMessage(), format: outputFormat.format)
        }
        let results = installer.uninstall(
            clients: MCPClientSelection.resolve(clients), lenient: clients.contains(.all), dryRun: dryRun)
        print(MCPInstaller.uninstallOutput(results, dryRun: dryRun).format(outputFormat.format))
        if results.contains(where: { $0.action == .failed }) {
            throw ExitCode.failure
        }
    }
}

/// Runs the commands behind the tool calls, one at a time.
///
/// The SDK handles calls concurrently. An actor whose method never awaits takes them one by one, on its own dispatch
/// queue because waiting for a child blocks the thread, which Swift's shared threads must not do.
///
/// A started child is never stopped, even when its call is cancelled: ending an `event update` half-way can leave a
/// recurring series broken. A child that hangs therefore holds up every later call; the likely cause, waiting for
/// Calendar access, is bounded by `EK_CLI_ACCESS_TIMEOUT`.
actor ChildRunner {
    private let queue = DispatchSerialQueue(label: "ek-cli.mcp.child")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let executable: URL
    private let environment = ProcessInfo.processInfo.environment
        .merging(["EK_CLI_ACCESS_TIMEOUT": "30"]) { $1 }

    /// Kept here because the calls come one at a time here.
    private var handles = IDHandles()

    init(executable: URL) {
        self.executable = executable
    }

    /// The text of a call's result. The model names events and reminders by handle and the command by ID (see
    /// `IDHandles`), so the call is put into IDs and its answer back into handles.
    ///
    /// Throws `CancellationError`, which the SDK leaves unanswered, for a call cancelled while it waited for its turn.
    func call(_ tool: CommandTool, _ arguments: [String: Value]) throws -> (text: String, isError: Bool) {
        try Task.checkCancellation()
        let (command, given) = try tool.target(of: arguments)
        guard let kind = command.recordKind else { return try run(command, given) }
        var passed = given
        var called: (id: String, handle: String)?
        if let property = command.recordIDProperty, case .string(let text)? = given[property] {
            let id = try handles.id(for: text, kind)
            passed[property] = .string(id)
            if id != text { called = (id, text.trimmingCharacters(in: .whitespaces).lowercased()) }
        }
        let (text, isError) = try run(command, passed)
        return (handles.shortening(text, kind, called: called), isError)
    }

    private func run(_ command: CommandTool, _ arguments: [String: Value]) throws -> (text: String, isError: Bool) {
        let commandLine = try command.commandLine(arguments)
        return MCPCommand.resultText(ProcessRunner.run(executable, arguments: commandLine, environment: environment))
    }
}
