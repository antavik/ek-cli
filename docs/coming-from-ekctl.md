# Coming from ekctl

ek-cli started as [ekctl](https://github.com/schappim/ekctl) 1.9 and is not a drop-in replacement for it. This page is for someone who has scripts, agent rules or habits from ekctl 1.x: what has another name, and what behaves differently.

The two are separate programs. Installing ek-cli neither removes nor changes ekctl, and both can be on the same Mac.

## The name

- The program is `ek-cli`. A script that calls `ekctl` keeps calling ekctl for as long as that is installed.
- The config is `~/.config/ek-cli/config.json`, where ekctl 1.x used `~/.ekctl/config.json`. Your aliases come along: ekctl's file is read until the first `alias set` or `alias remove` that changes an alias, which writes ek-cli's file with your aliases in it. From then on ek-cli reads only its own file. ekctl's file is left as it is and can be deleted once you no longer use ekctl. A `config.json` you symlinked into `~/.ekctl` must be linked into `~/.config/ek-cli` instead. `alias list` prints `configPath` with `~` for the home directory, so a script that opens that path must expand it.
- The agent skill is named `ek-cli`. `ek-cli install --agent <name>` installs it beside the one `ekctl init` installed and does not remove that one, which goes on teaching the agent ekctl's commands. Delete the old skill's folder, `skills/ekctl` in the agent's config directory (the table under [Agent skill](ai-agents.md#agent-skill) says where that is), also in a project it was installed into. Codex still reads the deprecated `~/.codex/skills` as well: delete an `ekctl` folder there too.
- Agent permission rules written for `ekctl` match no `ek-cli` command, so a rule that blocked a command or asked first no longer does. Write them again for ek-cli and its command paths: `ek-cli event delete *`, `ek-cli reminder delete *`, `ek-cli calendar delete *`, `ek-cli calendar list *` and so on.
- macOS keeps its Calendar and Reminders permission with the app that runs the command. In a terminal that already has access, ek-cli needs no new prompt.

## Renamed commands

Commands name the thing first, then the action. Flags, arguments and output are the same under the new names, apart from the [changed defaults](#changed-defaults) below.

| ekctl 1.x | ek-cli |
| ------ | --------- |
| `ekctl list events` (also `ekctl events`) | `ek-cli event list` |
| `ekctl show event` | `ek-cli event show` |
| `ekctl add event` | `ek-cli event add` |
| `ekctl update event` | `ek-cli event update` |
| `ekctl delete event` | `ek-cli event delete` |
| `ekctl list reminders` (also `ekctl reminders`) | `ek-cli reminder list` |
| `ekctl show reminder` | `ek-cli reminder show` |
| `ekctl add reminder` | `ek-cli reminder add` |
| `ekctl update reminder` | `ek-cli reminder update` |
| `ekctl delete reminder` | `ek-cli reminder delete` |
| `ekctl complete reminder` | `ek-cli reminder complete` |
| `ekctl list calendars` (also `ekctl calendars`) | `ek-cli calendar list` |
| `ekctl calendar create` | `ek-cli calendar add` |
| `ekctl init` | `ek-cli install` |

ek-cli does not accept the old paths. Given one, it only fails, with exit code `64` and a message on stderr that names the new path:

```text
Error: `ekctl list events` is now `ek-cli event list`. Other defaults changed in 2.0 too: see "Coming from ekctl" in the README.
```

The bare verbs (`ek-cli list`, `show`, `add`, `update`, `delete`, `complete`) exit `64` as well, without naming a replacement, where ekctl printed help and exited `0`. Bare `ek-cli` prints the top-level help; ekctl printed the help of `list`.

The 2.0 commands `init` and `mcp init` are now `ek-cli install` and `ek-cli mcp install`; given an old name, ek-cli fails with exit code `64` and a message that names the new one.

## Changed defaults

- Event and reminder records are brief. A script that reads `location`, `travelTimeMinutes`, `notes`, `url`, `attendees`, `organizer`, `hasAlarms`, `alarms` or `recurrenceRules` must name the detail with `--include`, or pass `--include all` for the record ekctl printed.
- `--search` matches the title only, unless `--include location` or `--include notes` (or `all`) adds those fields.
- `reminder list` returns open reminders only. Pass `--completed all` for the list ekctl printed, or `--completed true` for completed ones.
- `--calendar` and `--list` take a calendar's title as well. A name that is neither an ID nor an alias used to fail; now it reads or writes the calendar with that title, if exactly one has it.
- A `config.json` that can't be read stops every command that is given a name for a calendar or a list, with the reason. ekctl went on as if there were no aliases. An ID still works.
- `event update --url ""` takes the link away. It used to leave the link and report success, so a script that passes an unset variable there now clears it.
- An event that starts at the very moment a range ends is not listed, and so the all-day events of the day after `--to` never are.
- `--to` includes its day when it names one without a time: `--from 2026-03-01 --to 2026-04-01` lists April 1 as well, where ekctl stopped at the start of that day (see [Date Format](reference.md#date-format)).
- `free` searches every event calendar unless `--calendar` names some; in ekctl the flag was required.
- `free` does not treat an all-day event as busy when its calendar has no availability (`notSupported`), as subscribed holidays and the Birthdays calendar don't. In ekctl such a day had no free time. An all-day entry for leave or a trip in a subscribed feed is skipped the same way.
- A `free` slot has no `date` field. The day is the first ten characters of `startDate`, which is in local time: `jq -r '.slots[].startDate[:10]'`. `--fields date` is refused.
- `--location` does not send the address to Apple's geocoding service. Events get map coordinates only with `--geocode`; `--no-geocode` is still accepted.
- Every delete asks in the terminal first. A script must pass `--yes`: without it and without a terminal to ask in, a delete is refused with exit code `1` (see [Confirming a delete](reference.md#confirming-a-delete)). ek-cli 2.0 asked for `--yes` only on `calendar delete`.
- The `message` of a delete or of `reminder complete` does not quote the title (`Event deleted successfully`, not `Event 'Team Meeting' deleted successfully`). Read the title from the record in the same output.
- JSON output is on one line, without indentation or spaces around `:` and `,`. A JSON parser reads it as before. A script that matched lines of the indented output, such as `grep '"title" : '`, must read it with `jq` instead, or pass `--format json-pretty` for the indented output.
- `ek-cli install` needs `--agent`. Without it, it installs nothing and exits `1` with the command to run; `ekctl init` installed for every agent it detected.
- ek-cli needs macOS 15 (Sequoia) or later, where ekctl 1.x ran on macOS 13. Building it needs Xcode 26.2 or later.

Other field names and value formats are unchanged; an event record has one new field, `weekday`. So are exit codes, apart from the bare `ek-cli install` and the old command paths above.
