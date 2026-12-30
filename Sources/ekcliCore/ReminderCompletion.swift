import ArgumentParser

/// Which reminders `reminder list` returns. The raw values are the words `--completed` has always taken, plus `all`.
public enum ReminderCompletion: String, CaseIterable, ExpressibleByArgument {
    case open = "false"
    case completed = "true"
    case all
}

/// `--completed`, on `reminder list`. Add via `@OptionGroup`. Kept out of the command so a test can pin the default.
public struct ReminderCompletionOptions: ParsableArguments {
    @Option(
        name: .long,
        help: "Which reminders to list: open ones (false), completed ones (true) or both (all).")
    public var completed: ReminderCompletion = .open

    public init() {}
}
