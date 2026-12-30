import Foundation

public struct ProcessResult: Equatable, Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public init(status: Int32, stdout: Data, stderr: Data) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ProcessRunner {
    /// Runs `executable` and waits for it, blocking the calling thread.
    ///
    /// Its stdin is /dev/null: ours may carry a protocol, and a program that read from it would swallow part of that.
    /// `environment` replaces ours; nil passes ours on.
    ///
    /// Returns nil when the program can't be started, or when `timeout` seconds
    /// pass first; it is then terminated. Without a `timeout` it never is.
    public static func run(
        _ executable: URL, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval? = nil
    ) -> ProcessResult? {
        let program = Process()
        program.executableURL = executable
        program.arguments = arguments
        // Only a property never set means "inherit": setting it to nil starts the program with an empty environment.
        if let environment { program.environment = environment }
        program.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        program.standardOutput = stdout
        program.standardError = stderr

        // Rather than `waitUntilExit`, which can't be given a time limit.
        let exit = DispatchSemaphore(value: 0)
        program.terminationHandler = { _ in exit.signal() }
        do { try program.run() } catch { return nil }

        // Both at once: a pipe holds 64 KB and a full one blocks its writer, so reading in turn could wait forever.
        let output = DispatchGroup()
        let stdoutReader = PipeReader(stdout, in: output)
        let stderrReader = PipeReader(stderr, in: output)

        let deadline: DispatchTime = timeout.map { .now() + $0 } ?? .distantFuture
        guard output.wait(timeout: deadline) == .success, exit.wait(timeout: deadline) == .success else {
            // The readers are left behind: a program started by this one may hold the pipes open long after it is gone.
            terminate(program, exit: exit)
            return nil
        }
        return ProcessResult(
            status: program.terminationStatus, stdout: stdoutReader.contents, stderr: stderrReader.contents)
    }

    private static func terminate(_ program: Process, exit: DispatchSemaphore) {
        program.terminate()
        if exit.wait(timeout: .now() + 2) == .timedOut, program.isRunning {
            kill(program.processIdentifier, SIGKILL)
        }
    }
}

/// Reads one pipe to its end on a thread of its own. `contents` is written before the group is left and may be read
/// only after waiting for the group.
///
/// Not on a queue: a queue has as many threads as the Mac has cores, and so do Swift's tasks. With every one of those
/// blocked in `run`, the reading waited for a thread that never came and each run sat out its time limit.
private final class PipeReader: @unchecked Sendable {
    private(set) var contents = Data()

    init(_ pipe: Pipe, in group: DispatchGroup) {
        let handle = pipe.fileHandleForReading
        group.enter()
        Thread.detachNewThread { [self] in
            contents = (try? handle.readToEnd()) ?? Data()
            group.leave()
        }
    }
}
