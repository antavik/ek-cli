import Foundation
import Testing

@testable import ekcliCore

/// What one run of the built `ek-cli` left behind.
struct CommandRun: CustomStringConvertible {
    let arguments: [String]
    let status: Int32
    let stdout: String
    let stderr: String

    var description: String {
        "ek-cli \(arguments.joined(separator: " ")) -> status \(status)\nstdout: \(stdout)\nstderr: \(stderr)"
    }

    /// Stdout as the one JSON object a command prints.
    func payload(sourceLocation: SourceLocation = #_sourceLocation) throws -> [String: Any] {
        let object = try? JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        return try #require(object, "stdout is not a JSON object.\n\(self)", sourceLocation: sourceLocation)
    }
}

/// Runs the `ek-cli` built with the tests. `environment` is all it gets: nothing of ours is passed on.
func runEkcli(
    _ arguments: [String], environment: [String: String], sourceLocation: SourceLocation = #_sourceLocation
) throws -> CommandRun {
    let result = try #require(
        ProcessRunner.run(builtProgram, arguments: arguments, environment: environment, timeout: 60),
        "ek-cli \(arguments) didn't start, or didn't end within 60 seconds", sourceLocation: sourceLocation)
    func text(_ output: Data) -> String {
        String(bytes: output, encoding: .utf8) ?? "\(output.count) bytes that are not UTF-8"
    }
    return CommandRun(
        arguments: arguments, status: result.status, stdout: text(result.stdout), stderr: text(result.stderr))
}
