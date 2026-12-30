import Foundation
import XCTest

@testable import ekcliCore

/// Every program run here is a `/bin/sh` script, never ek-cli.
final class ProcessRunnerTests: XCTestCase {
    private let shell = URL(fileURLWithPath: "/bin/sh")

    /// A pipe holds 64 KB, so reading one to its end before the other would wait forever.
    func testReadsBothPipesWholeWhenEachIsLargerThanAPipeHolds() throws {
        let size = 200_000
        let script = """
            head -c \(size) /dev/zero | tr '\\0' 'o'
            head -c \(size) /dev/zero | tr '\\0' 'e' >&2
            """
        let result = try XCTUnwrap(runScript(script))

        // Compared outside XCTAssertEqual, which would print all of it.
        XCTAssertTrue(
            result.stdout == Data(repeating: UInt8(ascii: "o"), count: size), "stdout: \(result.stdout.count) bytes")
        XCTAssertTrue(
            result.stderr == Data(repeating: UInt8(ascii: "e"), count: size), "stderr: \(result.stderr.count) bytes")
        XCTAssertEqual(result.status, 0)
    }

    func testKeepsTheExitStatusAndTheOutputOfAProgramThatFails() throws {
        let result = try runScript("echo out; echo err >&2; exit 7")
        XCTAssertEqual(result, ProcessResult(status: 7, stdout: Data("out\n".utf8), stderr: Data("err\n".utf8)))
    }

    /// A child that read the server's stdin would swallow requests. The test's stdin is made readable first: when it
    /// is at its end anyway, a child that inherits it looks right too.
    func testStandardInputIsAtItsEnd() throws {
        let inherited = Pipe()
        try inherited.fileHandleForWriting.write(contentsOf: Data("a request\n".utf8))
        try inherited.fileHandleForWriting.close()
        let original = dup(STDIN_FILENO)
        dup2(inherited.fileHandleForReading.fileDescriptor, STDIN_FILENO)
        defer {
            if original >= 0 {
                dup2(original, STDIN_FILENO)
                close(original)
            } else {
                close(STDIN_FILENO)
            }
        }

        let result = try runScript("cat")
        XCTAssertEqual(result, ProcessResult(status: 0, stdout: Data(), stderr: Data()))
    }

    func testAnExecutableThatDoesNotExistGivesNil() throws {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/program")
        XCTAssertNil(try finished { ProcessRunner.run(missing, arguments: []) })
    }

    /// Giving up on the program is not enough: it must be gone too, or every timeout would leave one running.
    func testAProgramThatOutlivesTheTimeoutGivesNilAndIsEnded() throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: pidFile) }

        let start = Date()
        // `exec` keeps the shell's pid for `sleep`, so the pid is the program's own.
        XCTAssertNil(try runScript("echo $$ > '\(pidFile.path)'; exec sleep 30", timeout: 2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)

        let written = try String(contentsOf: pidFile, encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(written.trimmingCharacters(in: .whitespacesAndNewlines)), "pid: \(written)")
        XCTAssertTrue(isGone(pid, within: 5), "process \(pid) is still running")
    }

    func testAProgramThatEndsWithinTheTimeoutIsNotAffectedByIt() throws {
        XCTAssertEqual(
            try runScript("echo done", timeout: 15),
            ProcessResult(status: 0, stdout: Data("done\n".utf8), stderr: Data()))
    }

    // MARK: - Many at once

    /// A run blocks its thread until the program ends. Swift's tasks share as many threads as the Mac has cores; with
    /// all of them in a run the output used to wait for a thread of the same kind: every run sat out its time limit.
    func testAsManyRunsAsTasksCanRunAtOnceAllEnd() async throws {
        let shell = shell
        let runs = ProcessInfo.processInfo.activeProcessorCount + 2
        let ended = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<runs {
                group.addTask {
                    ProcessRunner.run(shell, arguments: ["-c", "echo out; echo err >&2"], timeout: 15)?.status == 0
                }
            }
            return await group.reduce(into: 0) { count, ended in count += ended ? 1 : 0 }
        }
        XCTAssertEqual(ended, runs, "the others sat out their time limit")
    }

    // MARK: - Environment

    func testAGivenEnvironmentReplacesTheInheritedOne() throws {
        setenv(marker, "inherited", 1)
        defer { unsetenv(marker) }
        let result = try XCTUnwrap(runScript("echo \"$A|$\(marker)\"", environment: ["A": "b"]))
        XCTAssertEqual(String(bytes: result.stdout, encoding: .utf8), "b|\n")
    }

    /// The marker is what shows it: a shell without a PATH makes one up.
    func testWithoutAnEnvironmentTheProgramInheritsOurs() throws {
        setenv(marker, "inherited", 1)
        defer { unsetenv(marker) }
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["PATH"])
        let result = try XCTUnwrap(runScript("echo \"$PATH|$\(marker)\""))
        XCTAssertEqual(String(bytes: result.stdout, encoding: .utf8), "\(path)|inherited\n")
    }

    // MARK: - Helpers

    private let marker = "EK_CLI_TESTS_MARKER"

    private func runScript(
        _ script: String, environment: [String: String]? = nil, timeout: TimeInterval? = nil
    ) throws -> ProcessResult? {
        let shell = shell
        return try finished {
            ProcessRunner.run(shell, arguments: ["-c", script], environment: environment, timeout: timeout)
        }
    }

    private func isGone(_ pid: pid_t, within limit: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        repeat {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            usleep(50_000)
        } while Date() < deadline
        return false
    }

    /// Runs `call` on another thread, so a call that never returns fails its test instead of hanging all of them.
    private func finished(_ call: @escaping @Sendable () -> ProcessResult?) throws -> ProcessResult? {
        let box = ResultBox()
        let returned = XCTestExpectation(description: "ProcessRunner.run returned")
        DispatchQueue.global().async {
            box.result = call()
            returned.fulfill()
        }
        guard XCTWaiter().wait(for: [returned], timeout: 20) == .completed else {
            throw NeverReturned()
        }
        return box.result
    }
}

/// Written before the expectation is fulfilled and read after, never both.
private final class ResultBox: @unchecked Sendable {
    var result: ProcessResult?
}

private struct NeverReturned: Error, CustomStringConvertible {
    var description: String { "ProcessRunner.run did not return within 20 seconds" }
}
