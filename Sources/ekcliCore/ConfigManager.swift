import Foundation

/// A config problem ek-cli refuses to paper over, such as an unreadable config.json that a write would otherwise empty.
public struct ConfigError: LocalizedError {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Reads and writes ~/.config/ek-cli/config.json; ekctl 1.x's ~/.ekctl/config.json is read until the first write.
public struct ConfigManager {
    /// The home directory every config path is derived from. Settable only so tests can redirect storage.
    static var home: URL = FileManager.default.homeDirectoryForCurrentUser

    /// Computed so a reassigned `home` takes effect at once.
    static var configDirectory: URL {
        home.appendingPathComponent(".config/ek-cli")
    }

    /// Where ekctl 1.x kept its config. Only ever read, never written.
    static var legacyConfigDirectory: URL {
        home.appendingPathComponent(".ekctl")
    }

    /// The file every write goes to.
    private static var configFile: URL {
        configDirectory.appendingPathComponent("config.json")
    }

    /// The file aliases are read from: the 1.x config while it is the only one, so upgrading keeps existing aliases
    /// working. The first write carries them into `configFile`, which wins from then on.
    private static var aliasesFile: URL {
        let legacyFile = legacyConfigDirectory.appendingPathComponent("config.json")
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: configFile.path), fileManager.fileExists(atPath: legacyFile.path) {
            return legacyFile
        }
        return configFile
    }

    struct Config: Codable {
        var aliases: [String: String]  // alias name -> calendar/list ID
        var version: Int

        init() {
            self.aliases = [:]
            self.version = 1
        }

        // Hand-written or older configs may omit either key; treat them as defaults, not as corrupt.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.aliases = try container.decodeIfPresent([String: String].self, forKey: .aliases) ?? [:]
            self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        }
    }

    /// A missing file is an empty config; one that exists but can't be read or decoded throws, because the next save
    /// would otherwise replace the user's whole alias table.
    private static func load() throws -> Config {
        let file = aliasesFile
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return Config()
        } catch {
            throw unreadableConfig(file, reason: error.localizedDescription)
        }

        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch let DecodingError.dataCorrupted(context),
            let DecodingError.keyNotFound(_, context),
            let DecodingError.typeMismatch(_, context),
            let DecodingError.valueNotFound(_, context)
        {
            // DecodingError's localizedDescription is a generic sentence; the context says what is wrong.
            var reason = context.debugDescription
            if let underlying = context.underlyingError {
                reason += " \(underlying.localizedDescription)"
            }
            throw unreadableConfig(file, reason: reason)
        } catch {
            throw unreadableConfig(file, reason: error.localizedDescription)
        }
    }

    private static func unreadableConfig(_ file: URL, reason: String) -> ConfigError {
        // Foundation reasons usually end in "."; drop it so the sentence reads once.
        let reason = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
        return ConfigError(
            "Cannot read \(file.path(abbreviatingHome: home)): \(reason). "
                + "Fix or remove the file; ek-cli won't overwrite it.")
    }

    /// Call only while holding the config lock.
    private static func save(_ config: Config) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        // Atomic (temp file + rename) so a crash can't leave a truncated config. Writing to the resolved path keeps
        // a symlinked config.json (e.g. from a dotfiles repo) a symlink: the rename replaces its target instead.
        try data.write(to: configFile.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Runs `body` while holding an exclusive flock on `config.lock`, so concurrent read-modify-writes (other threads
    /// or other ek-cli processes) can't lose each other's updates. Blocks until the lock is free.
    private static func withConfigLock<T>(_ body: () throws -> T) throws -> T {
        // Treats an existing directory as success, so a concurrent first run is fine.
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)

        let lockFile = configDirectory.appendingPathComponent("config.lock")
        // A fresh descriptor per call: a flock belongs to the open file description, so it excludes other threads too.
        var fd: Int32
        repeat {
            fd = open(lockFile.path, O_RDWR | O_CREAT | O_EXLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        } while fd < 0 && errno == EINTR
        let openError = errno
        guard fd >= 0 else {
            // Some network filesystems don't support flock: a home directory on one would otherwise make `alias set`
            // fail outright (atomic writes still apply).
            if openError == ENOTSUP || openError == EOPNOTSUPP {
                return try body()
            }
            throw ConfigError(
                "Cannot lock \(lockFile.path(abbreviatingHome: home)): \(String(cString: strerror(openError)))")
        }
        defer { close(fd) }

        return try body()
    }

    // MARK: - Alias Operations

    /// Rejects alias names that could never be addressed or would mislead: every calendar argument is looked up in
    /// the alias table and `--calendar` lists split on commas, so a UUID-shaped name would hijack that calendar's ID
    /// and a comma-containing name could never be used.
    static func validateAliasName(_ name: String) throws {
        // Escaped so the message itself can't carry the control characters it rejects.
        let escaped = OutputFormatter.escapeControls(name)
        let shown = "\"\(escaped)\""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw ConfigError("Alias name \(shown) is empty or only whitespace, so it can't be typed as an argument.")
        }
        if trimmed != name {
            throw ConfigError("Alias name \(shown) starts or ends with whitespace, which is invisible in listings.")
        }
        if name.contains(",") {
            throw ConfigError(
                "Alias name \(shown) contains a comma; commas separate calendars in --calendar, so it could never be used."
            )
        }
        if escaped != name {
            throw ConfigError(
                "Alias name \(shown) contains a control character, which would be invisible or misleading in output.")
        }
        if UUID(uuidString: name) != nil {
            throw ConfigError(
                "Alias name \(shown) looks like a calendar ID; an alias with that name would shadow the calendar.")
        }
    }

    public static func setAlias(name: String, id: String) throws {
        // Before the lock, which creates the directory and lock file: a rejected name must leave nothing on disk.
        try validateAliasName(name)
        try withConfigLock {
            var config = try load()
            config.aliases[name] = id
            try save(config)
        }
    }

    /// Doesn't validate the name, so entries that today's rules reject (older versions, hand edits) stay removable.
    public static func removeAlias(name: String) throws -> Bool {
        // Unlocked look first: removing an alias that isn't there (including from a config that doesn't exist yet)
        // must not create the directory or lock file. The write below re-reads under the lock.
        guard try load().aliases[name] != nil else {
            return false
        }
        return try withConfigLock {
            var config = try load()
            guard config.aliases.removeValue(forKey: name) != nil else {
                return false
            }
            try save(config)
            return true
        }
    }

    /// Throws if the config exists but can't be read.
    public static func aliases() throws -> [String: String] {
        try load().aliases
    }

    /// Resolves an alias to an ID, or returns the input if it's not an alias.
    ///
    /// Empty and UUID-shaped input is returned without a lookup. An ID must always mean that ID: an alias with a UUID
    /// name already in config.json (from an older version, a hand edit, or planted) must not redirect a command
    /// aimed at a real calendar. An empty argument (an unset shell variable) must never resolve to a calendar.
    ///
    /// Throws when the config exists but can't be read. Passed on unresolved, a name would be looked up as a
    /// calendar's title next, and could find another calendar than the one its alias names.
    public static func resolveAlias(_ nameOrID: String) throws -> String {
        guard !isLiteralID(nameOrID) else { return nameOrID }
        return try aliases()[nameOrID] ?? nameOrID
    }

    /// Empty and UUID-shaped input, which is never looked up in the alias table; see `resolveAlias`.
    static func isLiteralID(_ nameOrID: String) -> Bool {
        nameOrID.isEmpty || UUID(uuidString: nameOrID) != nil
    }

    /// Splits a comma-separated calendar list ("work, personal") and resolves each entry through the alias table.
    /// Backs every multi-calendar `--calendar` flag.
    ///
    /// A value with no entries yields no IDs, but an empty entry in a list ("work," or "work,$UNSET") is kept as an
    /// unfindable ID, so the command fails instead of using fewer calendars than the caller wrote.
    ///
    /// Throws as `resolveAlias` does, when an entry needs the alias table.
    public static func resolveCalendarIDs(_ list: String) throws -> [String] {
        let entries = calendarNames(in: list)
        // Nothing but separators and blanks ("", ",") names no calendars.
        guard entries.contains(where: { !$0.isEmpty }) else { return [] }
        // Read the config once for the whole list, and not at all when every entry is an ID.
        guard entries.contains(where: { !isLiteralID($0) }) else { return entries }
        let aliases = try aliases()
        return entries.map { isLiteralID($0) ? $0 : aliases[$0] ?? $0 }
    }

    /// The entries of a comma-separated calendar list as they were written, without the blanks around them.
    /// `resolveCalendarIDs` gives an ID for each, in the same order, unless the list names no calendar at all.
    public static func calendarNames(in list: String) -> [String] {
        list.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// `aliasesFile` with home shown as `~`: `alias list` prints it, and the account name is not the caller's to learn.
    public static func configPath() -> String {
        aliasesFile.path(abbreviatingHome: home)
    }
}

extension URL {
    /// The path with a leading `home` shown as `~`, for paths ek-cli prints. Paths outside `home` are returned in full.
    func path(abbreviatingHome home: URL) -> String {
        let homePath = home.path
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}
