import Foundation
import XCTest

@testable import ekcliCore

/// Base class for `MCPInstaller` tests: a temp home, a temp `PATH` directory
/// and `FakeCLIs`, so nothing touches the real home or runs a real client.
class MCPInstallerTestCase: XCTestCase {
    private(set) var root: URL!
    private(set) var clis: FakeCLIs!

    /// The path being registered. Nothing has to exist there.
    var executable = "/opt/homebrew/bin/ek-cli"

    var home: URL { root.appendingPathComponent("home") }
    var bin: URL { root.appendingPathComponent("bin") }

    /// What the installer sees, and the stand-ins too, as the real programs would.
    var environment: [String: String] {
        get { clis.environment }
        set { clis.environment = newValue }
    }

    override func setUpWithError() throws {
        try resetSandbox()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Starts over with an empty home, for tests that go through several cases.
    func resetSandbox() throws {
        if let root { try FileManager.default.removeItem(at: root) }
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ek-cli-mcp-tests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try makeDirectory(home)
        try makeDirectory(bin)
        clis = FakeCLIs(root: root, home: home, environment: ["PATH": bin.path])
    }

    // MARK: - Installer

    /// 2027-01-05 09:08:07 local time, which backup names show.
    static let backupStamp = "20270105-090807"

    func installer() -> MCPInstaller {
        let components = DateComponents(year: 2027, month: 1, day: 5, hour: 9, minute: 8, second: 7)
        let now = Calendar(identifier: .gregorian).date(from: components) ?? .distantPast
        let clis: FakeCLIs = self.clis
        return MCPInstaller(
            home: home, environment: environment, executable: executable,
            run: { clis.run($0, $1) }, now: { now })
    }

    /// Installs for one client, named explicitly unless `onlyDetected`.
    func install(
        _ client: MCPClient, onlyDetected: Bool = false, dryRun: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> MCPInstallResult {
        let results = installer().install(clients: [client], onlyDetected: onlyDetected, dryRun: dryRun)
        XCTAssertEqual(results.map(\.client), [client], "one row per client", file: file, line: line)
        return try XCTUnwrap(results.first, file: file, line: line)
    }

    // MARK: - Program

    /// Runs the built program. The environment is all it gets, so it sees only the temp home and an empty `PATH`.
    func runProgram(_ arguments: [String]) throws -> ProcessResult {
        try XCTUnwrap(
            ProcessRunner.run(
                builtProgram, arguments: arguments,
                environment: ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "PATH": bin.path], timeout: 30),
            "didn't start, or didn't end in time")
    }

    /// The same for a command that prints JSON, whatever its exit status.
    func runForPayload(_ arguments: [String]) throws -> (status: Int32, payload: [String: Any]) {
        let result = try runProgram(arguments)
        let printed = "stdout: \(Self.string(result.stdout))\nstderr: \(Self.string(result.stderr))"
        let payload = (try? JSONSerialization.jsonObject(with: result.stdout)) as? [String: Any]
        return (result.status, try XCTUnwrap(payload, "no JSON object on stdout for \(arguments)\n\(printed)"))
    }

    // MARK: - Files

    func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ text: String, to url: URL) throws {
        try makeDirectory(url.deletingLastPathComponent())
        try Data(text.utf8).write(to: url)
    }

    /// An empty program, by default in the directory on `PATH`.
    func addProgram(_ name: String, in directory: URL? = nil, mode: Int = 0o755) throws {
        let file = (directory ?? bin).appendingPathComponent(name)
        try write("", to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    func text(at url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    static func string(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? "\(data.count) bytes that are not UTF-8"
    }

    func mode(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    /// Everything in the sandbox, so two equal snapshots mean nothing was written.
    func snapshot() throws -> [String: String] {
        let manager = FileManager.default
        var items: [String: String] = [:]
        for name in try manager.subpathsOfDirectory(atPath: root.path) {
            let path = root.appendingPathComponent(name).path
            let attributes = try manager.attributesOfItem(atPath: path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory?:
                items[name] = "directory"
            case .typeSymbolicLink?:
                items[name] = "link to \(try manager.destinationOfSymbolicLink(atPath: path))"
            default:
                let mode = attributes[.posixPermissions] as? Int ?? 0
                let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                let contents = try text(at: URL(fileURLWithPath: path))
                items[name] = "file \(mode) \(modified) \(contents)"
            }
        }
        return items
    }

    func assertNothingWritten(
        _ label: String, file: StaticString = #filePath, line: UInt = #line, by body: () throws -> Void
    ) throws {
        let before = try snapshot()
        try body()
        XCTAssertEqual(try snapshot(), before, "\(label): files changed", file: file, line: line)
    }

    /// Checks the row's error, whose wording is open, for the parts that aren't.
    func assertError(
        of row: MCPInstallResult, contains parts: [String], _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let error = row.error ?? ""
        XCTAssertFalse(error.isEmpty, "\(label): a failed row says why", file: file, line: line)
        for part in parts {
            XCTAssertTrue(error.contains(part), "\(label): no \"\(part)\" in: \(error)", file: file, line: line)
        }
    }
}

// MARK: - Config files ek-cli writes

extension MCPInstallerTestCase {
    /// The entry to register for a client that starts ek-cli with `arguments`.
    func entry(arguments: [String]) -> [String: Any] { ["command": executable, "args": arguments] }

    /// `arguments` as they are written in a JSON config.
    static func json(_ arguments: [String]) -> String {
        "[" + arguments.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    /// Checks the file's contents and its form: sorted keys, plain slashes and a newline at the end.
    func assertConfig(
        at file: URL, is expected: [String: Any], _ label: String,
        source: StaticString = #filePath, line: UInt = #line
    ) throws {
        let written = try text(at: file)
        let parsed = try JSONSerialization.jsonObject(with: Data(written.utf8)) as? NSDictionary
        XCTAssertEqual(parsed, expected as NSDictionary, label, file: source, line: line)
        let form = try JSONSerialization.data(
            withJSONObject: expected, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        XCTAssertEqual(written, Self.string(form) + "\n", label, file: source, line: line)
    }

    /// The backup sits beside `file`, holds the original bytes and is as private (`file` keeps its permissions).
    func assertBackup(
        of file: URL, in row: MCPInstallResult, holds original: String, _ label: String,
        source: StaticString = #filePath, line: UInt = #line
    ) throws {
        let backup = URL(fileURLWithPath: try XCTUnwrap(row.backupPath, label, file: source, line: line))
        let expected = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.lastPathComponent).\(Self.backupStamp).bak")
        XCTAssertEqual(
            backup.resolvingSymlinksInPath().path, expected.resolvingSymlinksInPath().path, label,
            file: source, line: line)
        XCTAssertEqual(try text(at: backup), original, label, file: source, line: line)
        XCTAssertEqual(
            try mode(of: backup), try mode(of: file), "\(label): the backup's permissions", file: source, line: line)
        XCTAssertEqual(
            try names(in: file.deletingLastPathComponent()),
            [file.lastPathComponent, expected.lastPathComponent], "\(label): other files left",
            file: source, line: line)
    }
}

/// Stands in for `claude`, `codex` and `opencode`: records every call and has the real program's effect on the files
/// in the temp home. A call the installer isn't meant to make fails the test.
final class FakeCLIs {
    struct Call: Equatable {
        let program: String
        let arguments: [String]

        var isAdd: Bool { arguments.dropFirst().first?.hasPrefix("add") ?? false }
        var isRemove: Bool { arguments.dropFirst().first == "remove" }
    }

    enum Answer {
        case realistic
        /// This result and no effect; nil is a program that couldn't be started.
        case fixed(ProcessResult?)
        /// The real effect, but this result.
        case effective(ProcessResult?)
        /// This effect instead of the real one, with the result it returns.
        case custom(() -> ProcessResult?)
    }

    /// Nothing is written outside this directory.
    let root: URL
    let home: URL
    var environment: [String: String]

    var onAdd = Answer.realistic
    /// `codex mcp get`, the only question asked of a program.
    var onGet = Answer.realistic
    /// The same question once a remove was run, if its answer is not `onGet`.
    var onGetAfterRemove: Answer?
    /// Without it a remove is a call the installer isn't meant to make, so an install that removes an entry fails.
    var allowsRemove = false
    var onRemove = Answer.realistic
    /// Codex's registered command and arguments. Its file is never read.
    var codexEntry: [String]?
    /// The environment Codex shows for its entry; nil is shown as null.
    var codexEnv: [String: String]?
    var codexReportsAbsenceOnStdout = false

    private(set) var calls: [Call] = []
    var adds: [Call] { calls.filter(\.isAdd) }
    var removes: [Call] { calls.filter(\.isRemove) }

    init(root: URL, home: URL, environment: [String: String]) {
        self.root = root
        self.home = home
        self.environment = environment
    }

    static func result(_ status: Int32, stdout: String = "", stderr: String = "") -> ProcessResult {
        ProcessResult(status: status, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
    }

    func run(_ executable: URL, _ arguments: [String]) -> ProcessResult? {
        calls.append(Call(program: executable.path, arguments: arguments))
        switch (executable.lastPathComponent, Array(arguments.prefix(2))) {
        case ("claude", ["mcp", "add-json"]): return answer(onAdd) { try claudeAdd(arguments) }
        case ("codex", ["mcp", "add"]): return answer(onAdd) { try codexAdd(arguments) }
        case ("codex", ["mcp", "get"]):
            return answer(removes.isEmpty ? onGet : onGetAfterRemove ?? onGet) { try codexGet(arguments) }
        case ("opencode", ["mcp", "add"]): return answer(onAdd) { try opencodeAdd(arguments) }
        // Checked here, so that no answer set for a remove hides one that is refused or spelled differently.
        case ("claude", ["mcp", "remove"])
        where allowsRemove && arguments == ["mcp", "remove", "--scope", "user", "ek-cli"]:
            return answer(onRemove) { try claudeRemove() }
        case ("codex", ["mcp", "remove"]) where allowsRemove && arguments == ["mcp", "remove", "ek-cli"]:
            return answer(onRemove) { codexRemove() }
        default: return answer(.realistic) { throw UnexpectedCall() }
        }
    }

    private struct UnexpectedCall: Error {}

    private func answer(_ answer: Answer, realistic: () throws -> ProcessResult) -> ProcessResult? {
        if case .fixed(let result) = answer { return result }
        if case .custom(let effect) = answer { return effect() }
        do {
            let result = try realistic()
            if case .effective(let other) = answer { return other }
            return result
        } catch {
            XCTFail("unexpected call: \(calls.last.map { "\($0)" } ?? "")")
            return Self.result(64, stderr: "usage")
        }
    }

    /// What follows `prefix`, which the arguments have to start with.
    private func operands(_ arguments: [String], after prefix: [String]) throws -> [String] {
        guard arguments.starts(with: prefix), arguments.count > prefix.count else { throw UnexpectedCall() }
        return Array(arguments.dropFirst(prefix.count))
    }

    // MARK: - Claude Code

    var claudeConfig: URL {
        (environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home)
            .appendingPathComponent(".claude.json")
    }

    private func claudeAdd(_ arguments: [String]) throws -> ProcessResult {
        let operands = try operands(arguments, after: ["mcp", "add-json", "--scope", "user", "ek-cli"])
        guard operands.count == 1, let entry = object(Data(operands[0].utf8)) else { throw UnexpectedCall() }
        var config = FileManager.default.contents(atPath: claudeConfig.path).flatMap { object($0) } ?? [:]
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers["ek-cli"] = entry
        config["mcpServers"] = servers
        try save(config, to: claudeConfig)
        return Self.result(0, stdout: "Added stdio MCP server ek-cli to user config\n")
    }

    private func claudeRemove() throws -> ProcessResult {
        guard var config = FileManager.default.contents(atPath: claudeConfig.path).flatMap({ object($0) }),
            var servers = config["mcpServers"] as? [String: Any], servers.removeValue(forKey: "ek-cli") != nil
        else { return Self.result(1, stderr: "No user-scoped MCP server found with name: ek-cli\n") }
        config["mcpServers"] = servers
        try save(config, to: claudeConfig)
        return Self.result(0, stdout: "Removed MCP server ek-cli from user config\n")
    }

    // MARK: - Codex

    private func codexAdd(_ arguments: [String]) throws -> ProcessResult {
        codexEntry = try operands(arguments, after: ["mcp", "add", "ek-cli", "--"])
        return Self.result(0, stdout: "Added global MCP server 'ek-cli'.\n")
    }

    private func codexRemove() -> ProcessResult {
        codexEntry = nil
        return Self.result(0, stdout: "Removed global MCP server 'ek-cli'.\n")
    }

    private func codexGet(_ arguments: [String]) throws -> ProcessResult {
        guard arguments == ["mcp", "get", "ek-cli", "--json"] else { throw UnexpectedCall() }
        guard let codexEntry else {
            let message = "Error: No MCP server named 'ek-cli' found.\n"
            return codexReportsAbsenceOnStdout
                ? Self.result(1, stdout: message) : Self.result(1, stderr: message)
        }
        let transport: [String: Any] = [
            "type": "stdio", "command": codexEntry[0], "args": Array(codexEntry.dropFirst()),
            "env": codexEnv ?? NSNull(),
        ]
        let entry: [String: Any] = ["name": "ek-cli", "enabled": true, "transport": transport]
        return Self.result(
            0, stdout: MCPInstallerTestCase.string(try JSONSerialization.data(withJSONObject: entry)))
    }

    // MARK: - OpenCode

    var opencodeDirectory: URL {
        if let directory = environment["OPENCODE_CONFIG_DIR"] { return URL(fileURLWithPath: directory) }
        let base =
            environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config")
        return base.appendingPathComponent("opencode")
    }

    private func opencodeAdd(_ arguments: [String]) throws -> ProcessResult {
        let command = try operands(arguments, after: ["mcp", "add", "--global", "ek-cli", "--"])
        let entry: [String: Any] = ["type": "local", "command": command, "enabled": true]
        try save(
            ["mcp": ["servers": ["ek-cli": entry]]], to: opencodeDirectory.appendingPathComponent("opencode.json"))
        return Self.result(0)
    }

    // MARK: - JSON

    private func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A relative location would lead to the directory the tests are run in.
    private func save(_ config: [String: Any], to file: URL) throws {
        guard file.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            XCTFail("\(file.path) is outside the sandbox")
            throw UnexpectedCall()
        }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config).write(to: file)
    }
}
