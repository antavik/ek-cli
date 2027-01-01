import Foundation
import Testing

/// Runs `executable`, the `ek-cli` built with the tests, the way a person does, with stdin and stderr on a terminal, and types
/// `answer` once "[y/N]" is on it. Not before: ek-cli throws away what was typed ahead of its question.
///
/// Stdout is a pipe, as in `ek-cli event delete … | jq`. The `stderr` of the result is all the terminal showed, with
/// the answer echoed; no "[y/N]" in it means that nothing was asked and nothing typed.
func runEkcliAtATerminal(
    _ arguments: [String], answer: String, environment: [String: String], executable: URL = builtProgram,
    sourceLocation: SourceLocation = #_sourceLocation
) throws -> CommandRun {
    var (terminal, programSide): (Int32, Int32) = (-1, -1)
    try #require(
        openpty(&terminal, &programSide, nil, nil, nil) == 0, "no pseudo-terminal to be had, errno \(errno)",
        sourceLocation: sourceLocation)
    defer { close(terminal) }

    let program = Process()
    program.executableURL = executable
    program.arguments = arguments
    program.environment = environment
    let programTerminal = FileHandle(fileDescriptor: programSide, closeOnDealloc: false)
    program.standardInput = programTerminal
    program.standardError = programTerminal
    let stdout = Pipe()
    program.standardOutput = stdout
    let exit = DispatchSemaphore(value: 0)
    program.terminationHandler = { _ in exit.signal() }
    do {
        // Ours has to go, or the terminal would never come to its end.
        defer { close(programSide) }
        try program.run()
    }

    let deadline = Date().addingTimeInterval(60)
    var (shown, printed) = (Data(), Data())
    var isAnswered = false
    var sources = [terminal, stdout.fileHandleForReading.fileDescriptor].map {
        pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
    }
    // A source at its end gets a descriptor of -1, which `poll` passes over.
    while sources.contains(where: { $0.fd >= 0 }), Date() < deadline {
        guard poll(&sources, nfds_t(sources.count), 100) > 0 else { continue }
        for index in sources.indices where sources[index].revents != 0 {
            let chunk = readChunk(of: sources[index].fd)
            if chunk.isEmpty { sources[index].fd = -1 }
            if index == 0 { shown.append(chunk) } else { printed.append(chunk) }
        }
        if !isAnswered, shown.range(of: Data("[y/N]".utf8)) != nil {
            isAnswered = true
            let line = Array("\(answer)\n".utf8)
            try #require(write(terminal, line, line.count) == line.count, sourceLocation: sourceLocation)
        }
    }

    let hasEnded = exit.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success
    if !hasEnded { kill(program.processIdentifier, SIGKILL) }
    let run = CommandRun(
        arguments: arguments, status: hasEnded ? program.terminationStatus : -1,
        stdout: String(bytes: printed, encoding: .utf8) ?? "\(printed.count) bytes that are not UTF-8",
        stderr: String(bytes: shown, encoding: .utf8) ?? "\(shown.count) bytes that are not UTF-8")
    try #require(hasEnded, "didn't end within 60 seconds.\n\(run)", sourceLocation: sourceLocation)
    return run
}

/// What there is to read now; nothing at the end, which a terminal reports as an error.
private func readChunk(of descriptor: Int32) -> Data {
    var chunk = [UInt8](repeating: 0, count: 4096)
    let count = read(descriptor, &chunk, chunk.count)
    return Data(chunk.prefix(max(0, count)))
}

/// The launcher's own test, with a shell in place of ek-cli: what asks for real needs the store, and runs only live.
@Suite("the terminal that ek-cli is tested at")
struct PseudoTerminalTests {
    private func run(_ script: String) throws -> CommandRun {
        try runEkcliAtATerminal(
            ["-c", script], answer: "n", environment: [:], executable: URL(fileURLWithPath: "/bin/sh"))
    }

    @Test("has stdin and stderr on it, and answers the question")
    func answersTheQuestion() throws {
        let run = try run(
            """
            [ -t 0 ] && [ -t 2 ] && [ ! -t 1 ] || exit 9
            printf '[y/N] ' >&2; read -r answer; echo "got $answer"; exit 3
            """)
        #expect(run.status == 3, "\(run)")
        #expect(run.stdout == "got n\n", "\(run)")
        #expect(run.stderr.contains("[y/N]"), "\(run)")
    }

    @Test("types nothing when nothing is asked")
    func typesNothingUnasked() throws {
        let run = try run("echo done")
        #expect(run.status == 0 && run.stdout == "done\n" && run.stderr.isEmpty, "\(run)")
    }
}
