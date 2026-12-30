import Foundation

/// A client's side of one `ek-cli mcp` process. Every wait has a limit: a missing reply ends the process and throws.
///
/// Each pipe has a reader thread from the start, as a full pipe would stop the server. `state` guards all they write.
final class MCPSession: @unchecked Sendable {
    private let program = Process()
    private let input = Pipe()
    private let deadline = Date().addingTimeInterval(30)

    private let state = NSCondition()
    private var replies: [Int: [String: Any]] = [:]
    private var otherLines: [String] = []
    /// What stdout has printed since its last newline.
    private var unfinishedLine = Data()
    private var complaint = Data()
    private var openPipes = 2
    private var hasExited = false

    /// With no `home` the server has the real one and the real Calendar: only for a test that brings its own calendar.
    init(home: URL?, arguments: [String] = ["mcp"]) throws {
        program.executableURL = builtProgram
        program.arguments = arguments
        if let home {
            // Foundation looks the home directory up without HOME, so it needs its own variable.
            program.environment = ProcessInfo.processInfo.environment
                .merging(["HOME": home.path, "CFFIXED_USER_HOME": home.path]) { $1 }
        }
        let output = Pipe()
        let errors = Pipe()
        program.standardInput = input
        program.standardOutput = output
        program.standardError = errors
        program.terminationHandler = { [self] _ in update { hasExited = true } }
        // Writing to a server that has gone must throw, not kill the tests.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try program.run()

        drain(output) { [self] data in
            unfinishedLine += data
            while let end = unfinishedLine.firstIndex(of: UInt8(ascii: "\n")) {
                receive(Data(unfinishedLine[..<end]))
                unfinishedLine = Data(unfinishedLine[(end + 1)...])
            }
        }
        drain(errors) { [self] in complaint += $0 }
    }

    var processIdentifier: pid_t { program.processIdentifier }

    /// Everything on stdout that is not a JSON-RPC message on a line of its own.
    var strayOutput: [String] {
        state.lock()
        defer { state.unlock() }
        return strayOutputLocked
    }

    private var strayOutputLocked: [String] {
        otherLines + (unfinishedLine.isEmpty ? [] : [describe(unfinishedLine)])
    }

    /// A message without an `id` is a notification.
    func send(_ method: String, id: Int? = nil, params: [String: Any]? = nil) throws {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        message["id"] = id
        message["params"] = params
        let line = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        do {
            try input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))
        } catch {
            throw failure("could not send \(method): \(error.localizedDescription)")
        }
    }

    /// Replies may come in any order.
    func result(of id: Int, _ request: String) throws -> [String: Any] {
        // Once the pipes are closed no reply can come, so don't wait for it.
        _ = wait(until: deadline) { replies[id] != nil || openPipes == 0 }
        state.lock()
        let reply = replies[id]
        state.unlock()
        guard let reply else { throw failure("no reply to \(request) (id \(id))") }
        guard let result = reply["result"] as? [String: Any] else {
            throw failure("\(request) (id \(id)) was answered without a result: \(reply)")
        }
        return result
    }

    func finish() throws -> Int32 {
        try input.fileHandleForWriting.close()
        guard wait(until: Date().addingTimeInterval(10), for: { hasExited && openPipes == 0 }) else {
            throw failure("still running 10 seconds after stdin was closed")
        }
        guard program.terminationReason == .exit else {
            throw failure("killed by signal \(program.terminationStatus)")
        }
        return program.terminationStatus
    }

    func stop() {
        if program.isRunning { kill(program.processIdentifier, SIGKILL) }
    }

    // MARK: Reading

    private func drain(_ pipe: Pipe, _ handle: @escaping (Data) -> Void) {
        Thread.detachNewThread { [self] in
            while true {
                let data = pipe.fileHandleForReading.availableData
                guard !data.isEmpty else { break }
                update { handle(data) }
            }
            update { openPipes -= 1 }
        }
    }

    /// Called with `state` locked. Leaves out a message that is nobody's reply: the server may send notifications.
    private func receive(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            message["jsonrpc"] as? String == "2.0"
        else {
            otherLines.append(describe(line))
            return
        }
        guard message["method"] == nil, let id = message["id"] as? Int else { return }
        replies[id] = message
    }

    private func describe(_ output: Data) -> String {
        String(bytes: output, encoding: .utf8) ?? "\(output.count) bytes that are not UTF-8"
    }

    // MARK: Waiting

    private func update(_ change: () -> Void) {
        state.lock()
        change()
        state.broadcast()
        state.unlock()
    }

    /// False when `limit` passed first.
    private func wait(until limit: Date, for condition: () -> Bool) -> Bool {
        state.lock()
        defer { state.unlock() }
        while !condition() {
            guard state.wait(until: limit) else { return condition() }
        }
        return true
    }

    /// Ends the server, so that all it wrote to stderr can be read, and describes what went wrong.
    private func failure(_ problem: String) -> SessionFailure {
        stop()
        _ = wait(until: Date().addingTimeInterval(5)) { openPipes == 0 }
        state.lock()
        defer { state.unlock() }
        let stderr = describe(complaint)
        let stray = strayOutputLocked
        return SessionFailure(
            description: """
                ek-cli mcp: \(problem)
                stderr: \(stderr.isEmpty ? "(empty)" : stderr)
                stdout that is not JSON-RPC: \(stray.isEmpty ? "(none)" : stray.joined(separator: "\n"))
                """)
    }
}

/// XCTest prints the `description` of an error a test throws.
struct SessionFailure: Error, CustomStringConvertible {
    let description: String
}
