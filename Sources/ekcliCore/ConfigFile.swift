import Foundation

/// Safe changes to files of other programs: an agent's skill or its settings. Shared by everything `ek-cli` installs.
enum ConfigFile {
    struct InstallError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let fileManager = FileManager.default

    /// Fails early, and identically in dry runs, when the directory can't be created or written: something that isn't a
    /// directory (or a link to nowhere) sits on the path, or the nearest existing directory isn't writable. A dry run's
    /// `would-install` should mean the real run installs.
    static func checkDirectoryIsCreatable(_ directory: URL) throws {
        var candidate = directory
        while true {
            // `attributesOfItem` doesn't follow links, so a dangling one counts as existing.
            if (try? fileManager.attributesOfItem(atPath: candidate.path)) != nil {
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) else {
                    throw InstallError(
                        message:
                            "Cannot create \(directory.path): \(candidate.path) is a symbolic link to something "
                            + "that doesn't exist.")
                }
                guard isDirectory.boolValue else {
                    throw InstallError(
                        message:
                            "Cannot create \(directory.path): \(candidate.path) exists and is not a directory.")
                }
                guard fileManager.isWritableFile(atPath: candidate.path) else {
                    throw InstallError(
                        message:
                            "Cannot write to \(candidate.path): permission denied.")
                }
                return
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return }
            candidate = parent
        }
    }

    /// `<file name>.<timestamp>.bak` beside the original, never overwriting an earlier backup.
    static func backupLocation(for file: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let directory = file.deletingLastPathComponent()
        let name = file.lastPathComponent
        var candidate = directory.appendingPathComponent("\(name).\(stamp).bak")
        var counter = 2
        while (try? fileManager.attributesOfItem(atPath: candidate.path)) != nil {
            candidate = directory.appendingPathComponent("\(name).\(stamp)-\(counter).bak")
            counter += 1
        }
        return candidate
    }

    /// Writes a temp file beside the destination, then renames it into place, so no agent reads a half-written file.
    ///
    /// A replaced file keeps its permissions: a file someone made private (600) shouldn't come back world-readable.
    /// `mode` is for a file that isn't there yet; nil gives it the default permissions.
    static func atomicWrite(_ data: Data, to file: URL, creatingWithMode mode: mode_t?) throws {
        let temp = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            if let mode {
                try create(temp, containing: data, mode: mode)
            } else {
                try data.write(to: temp, options: .withoutOverwriting)
            }
            if let replaced = (try? fileManager.attributesOfItem(atPath: file.path))?[.posixPermissions] {
                try fileManager.setAttributes([.posixPermissions: replaced], ofItemAtPath: temp.path)
            }
        } catch {
            try? fileManager.removeItem(at: temp)
            throw InstallError(message: "Cannot write \(file.path): \(describe(error))")
        }
        guard rename(temp.path, file.path) == 0 else {
            let code = errno
            try? fileManager.removeItem(at: temp)
            throw InstallError(
                message:
                    "Cannot write \(file.path): \(String(cString: strerror(code)))")
        }
    }

    /// With `mode` from the start: narrowing the permissions later would leave a moment in which others can open it.
    private static func create(_ file: URL, containing data: Data, mode: mode_t) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard descriptor >= 0 else { throw InstallError(message: String(cString: strerror(errno))) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // The umask can only have taken permissions away; put them back.
        guard fchmod(descriptor, mode) == 0 else {
            throw InstallError(message: String(cString: strerror(errno)))
        }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    /// An absolute or `~`-prefixed path from the environment. Relative values
    /// are ignored, not resolved against the directory ek-cli is run from.
    static func path(fromEnvironment key: String, home: URL, environment: [String: String]) -> URL? {
        guard let value = environment[key], !value.isEmpty else { return nil }
        if value == "~" { return home }
        if value.hasPrefix("~/") { return home.appendingPathComponent(String(value.dropFirst(2))) }
        guard value.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: value)
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
