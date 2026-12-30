import Foundation

/// Confirmation rule for `ek-cli calendar delete`: the command is non-interactive, so it requires an explicit
/// `--yes` instead of prompting. `--dry-run` only previews, so it needs no confirmation and wins over `--yes`.
public enum DeleteGuard {
    public static func calendarDeleteRefusal(yes: Bool, dryRun: Bool) -> String? {
        if dryRun || yes { return nil }
        return "Deleting a calendar also deletes every event or reminder in it and can't be undone. "
            + "Preview with --dry-run, then pass --yes to delete."
    }
}
