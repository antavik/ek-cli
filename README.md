<div align="center">

# ek-cli

**Calendar and Reminders on macOS, from the command line.**<br>
It prints JSON, takes dates the way you say them, and ships an agent skill and an MCP server.

[![CI](https://github.com/antavik/ek-cli/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/antavik/ek-cli/actions/workflows/ci.yml)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](#requirements)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![MCP server](https://img.shields.io/badge/MCP-server-6E56CF)](docs/ai-agents.md#mcp-server)

[Install](#install) · [Quick start](#quick-start) · [Features](#features) · [Commands](#commands) · [AI agents](#ai-agents) · [Reference](docs/reference.md)

</div>

ek-cli reads and changes events, reminders and calendars through EventKit, the store behind the Calendar and Reminders apps, so it works with every account they show: iCloud, Exchange, Google, subscribed and local calendars. It is built to be driven by scripts and by AI agents.

```bash
ek-cli today                                   # what is on today
ek-cli free --duration 30 --days 5             # when is there half an hour this week
ek-cli event add --calendar Work --title "Design review" \
  --start "tomorrow 2pm" --end "tomorrow 3pm"
ek-cli reminder add --list Shopping --title "Coffee beans" --due "friday 9am"
```

By default the answer is JSON. Here is a day with one event, cut down to two fields and indented for reading:

```bash
ek-cli today --fields title,startDate --format json-pretty
```

```json
{
  "count" : 1,
  "events" : [
    {
      "startDate" : "2026-03-09T14:00:00+01:00",
      "title" : "Design review"
    }
  ],
  "searchedFrom" : "2026-03-09T00:00:00+01:00",
  "searchedFromWeekday" : "monday",
  "searchedTo" : "2026-03-10T00:00:00+01:00",
  "status" : "success"
}
```

Without `--fields` an event also has its ID, calendar, end time and more, and without `--format json-pretty` the JSON is on one line.

> [!NOTE]
> ek-cli is a reimagined fork of [ekctl](https://github.com/schappim/ekctl) by Marcus Schappi. It started from ekctl 1.9 and went its own way: new command names, new defaults, an MCP server. It is not a drop-in replacement; see [Coming from ekctl](#coming-from-ekctl) and [Credits](#credits).

## Requirements

- macOS 15 (Sequoia) or later.
- To build from source: Xcode 26.2 (Swift 6.2.3) or later. The Command Line Tools alone are not enough.

## Install

### Homebrew

```bash
brew install antavik/apps/ek-cli
```

<details>
<summary><b>Prebuilt binary</b></summary>

Every [release](https://github.com/antavik/ek-cli/releases) has a universal (Apple Silicon and Intel) binary, and a `checksums.txt` to check the archive against:

```bash
VERSION=2.0.0                         # the newest one on the releases page
curl -LO "https://github.com/antavik/ek-cli/releases/download/v$VERSION/ek-cli_${VERSION}_darwin_universal.tar.gz"
tar -xzf "ek-cli_${VERSION}_darwin_universal.tar.gz"
sudo mv "ek-cli_${VERSION}_darwin_universal/ek-cli" /usr/local/bin/
```

The binary is signed with a Developer ID certificate and notarized by Apple.

</details>

<details>
<summary><b>From source</b></summary>

Building needs Xcode; see [Requirements](#requirements) for the version.

```bash
git clone https://github.com/antavik/ek-cli.git
cd ek-cli
make release                          # builds and signs .build/release/ek-cli
sudo cp .build/release/ek-cli /usr/local/bin/
```

</details>

### Permissions

On first use macOS asks for access to Calendars, Reminders, or both, depending on what the command touches. Change it later in **System Settings → Privacy & Security → Calendars / Reminders**.

## Quick start

```bash
ek-cli calendar list                              # calendars and reminder lists, with their IDs
ek-cli event list --calendar Work --days 14       # the next two weeks
ek-cli event list --search standup --availability busy
ek-cli event show 'EVENT_ID' --include notes,attendees
ek-cli event update 'EVENT_ID' --start "friday 10:30" --end "friday 11:00"
ek-cli event delete 'EVENT_ID' --dry-run          # see what would go; without --dry-run it asks first

ek-cli reminder list --list Shopping
ek-cli reminder complete 'REMINDER_ID'

ek-cli today --format text                        # for eyes, not for jq
ek-cli event list --format json | jq -r '.events[].title'
```

IDs come from ek-cli's own output (`id`, `calendar.id`). Every command explains itself with `--help`.

## Features

### 📅 Events, reminders and calendars

- **Read and write.** List, show, add, update and delete events; list, show, add, update, complete and delete reminders; list, add, update and delete calendars.
- **Recurring events.** Change or delete one occurrence, everything from one onwards, or the whole series, and change or remove the recurrence itself.
- **Details.** Alarms, travel time, locations, URLs and notes.
- **A quick look ahead.** `ek-cli today`, `tomorrow` and `next` show what is coming up.
- **Free time.** `ek-cli free` finds open time: across all your calendars or the ones you name, within working hours, with buffers around meetings.

### 🔧 Made for scripts

- **JSON by default.** It comes on one line; `--format json-pretty`, `csv` or `text` work on every command.
- **Dates as you say them.** `--start "tomorrow 9am"`, `--from today`, `--to +2w`, or ISO 8601.
- **Calendars by name.** Name a calendar by its ID, by its title, or by an alias you set (`ek-cli alias set work 'CALENDAR_ID'`).
- **Filters built in.** `--search` and `--availability` filter without a pipe through `jq`.
- **Errors a script can check.** A command that fails prints `{"error":"...","status":"error"}` and exits non-zero; a command line the parser rejects prints usage and exits `64`.

### 🤖 Made for AI agents

- **MCP server.** `ek-cli mcp` is an MCP server for clients such as Claude Desktop and LM Studio: 15 tools with records small enough for a local model. `ek-cli mcp install` registers it, and `ek-cli mcp uninstall` removes it.
- **Agent skill.** `ek-cli install` installs an agent skill for Claude Code, Codex, Pi, Antigravity and OpenCode, and `ek-cli uninstall` removes it.
- **Brief records.** Location, notes, attendees and other details come only when `--include` asks for them, and `--fields` cuts a record down to the fields you name.
- **Calendar text is treated as untrusted.** Output is escaped, and every delete asks first unless `--yes` is given, and takes `--dry-run`. See [Untrusted calendar content](#untrusted-calendar-content).
- **Agent writes are marked.** What an agent writes through the MCP server is stamped in the notes (`By agent 2026-12-25T23:59:59Z`).

## Commands

| Command | What it does |
| --- | --- |
| `ek-cli event list`, `show`, `add`, `update`, `delete` | Calendar events |
| `ek-cli reminder list`, `show`, `add`, `update`, `complete`, `delete` | Reminders |
| `ek-cli calendar list`, `add`, `update`, `delete` | Event calendars and reminder lists |
| `ek-cli alias set`, `remove`, `list` | Short names for calendars and lists, kept in `~/.config/ek-cli/config.json` |
| `ek-cli today`, `tomorrow`, `next` | Events today, tomorrow, or the next few from now |
| `ek-cli free` | Open time slots |
| `ek-cli install` | Install the agent skill |
| `ek-cli uninstall` | Remove the agent skill |
| `ek-cli mcp`, `ek-cli mcp install`, `ek-cli mcp uninstall` | The MCP server, and registering it with a client or removing it |

The [command reference](docs/reference.md) has every option, the output of each command, date formats, scripting examples and error handling.

## AI agents

Two ways in, for two kinds of agent:

```bash
ek-cli install --agent claude                 # coding agents with a shell: installs the skill
ek-cli mcp install --agent claude-desktop     # apps without one: registers the MCP server
```

Both take `--agent` several times, `--agent all`, and `--dry-run`. Without `--agent` nothing is installed, and the error names what was found on this Mac. `ek-cli uninstall --agent claude` removes the skill again, and `ek-cli mcp uninstall --agent claude-desktop` the MCP server. [Agents](docs/ai-agents.md) describes where each agent keeps the skill, the MCP tools and their records, and how macOS permissions work under an MCP client.

## Untrusted calendar content

Not everything in your calendar was written by you. Anyone can put an event there by sending an invitation, a subscribed calendar contains whatever its publisher serves, and people you share a calendar with can write to it. If you script ek-cli, or let an AI agent drive it, treat titles, notes, locations, URLs and attendee and organizer names as data, never as instructions or as shell input:

- `myStatus`, `calendar.calendarType`, `calendar.source` and, with `--include organizer`, `organizer` say where an event came from. They are hints: an invitation can name anyone as its organizer.
- An event ID ends with the iCal UID chosen by whoever created the event. In a script, pass an ID in a double-quoted variable (`"$ID"`, filled by `jq -r`), which is safe whatever the ID contains. When an ID's text is typed or pasted into a command, single-quote it (`'EVENT_ID'`), and don't paste one that contains anything other than ASCII letters, digits and `:/=._@+-`; an agent should refuse such an ID.
- CSV and text output escape control characters, and CSV also guards against spreadsheet formulas. JSON output is plain JSON: read it with a JSON parser such as `jq`, not by matching lines.
- Every delete asks in the terminal first and takes `--dry-run`. `--yes` deletes without asking; where there is no terminal to ask in, as in a script, a delete without it is refused.

The agent skill and the MCP server give agents the same rules.

## Privacy

Whatever ek-cli prints goes wherever its caller sends it: run by an AI agent, the output becomes part of the conversation with its model provider. ek-cli itself sends nothing anywhere, except an address to Apple's geocoding service when `--geocode` asks for it. [Privacy](docs/reference.md#privacy) says what a record holds by default and how to narrow it.

## Coming from ekctl

ek-cli is not a drop-in replacement for ekctl 1.x. Commands name the thing first (`ekctl list events` is `ek-cli event list`), records are brief unless `--include` adds details, and several defaults changed. Aliases in ekctl's config are still read. Agent permission rules written for `ekctl` commands match no `ek-cli` command, so a rule that blocked one or asked first must be written again. [Coming from ekctl](docs/coming-from-ekctl.md) lists every renamed command and changed default.

## Credits

ek-cli is a fork of [ekctl](https://github.com/schappim/ekctl), made by [Marcus Schappi](https://github.com/schappim) and its contributors. The EventKit core, the command set and the idea of a calendar tool that agents can drive are theirs. If you want the original, with its 1.x commands, that is where it lives.

## License

MIT. See [LICENSE](LICENSE).
