# ek-cli command reference

Every command, its options and its output. For what ek-cli is and how to install it, see the [README](../README.md); for the agent skill and the MCP server, see [ek-cli and AI agents](ai-agents.md).

JSON is printed on one line, with sorted keys. The examples on this page are indented, and some reorder the keys, to be easier to read; pass `--format json-pretty` to any command to get its JSON indented.

## Calendars

### List Calendars

**Command:**

```bash
ek-cli calendar list
ek-cli calendar list --type event       # event calendars only
ek-cli calendar list --type reminder    # reminder lists only
```

With `--type event` or `--type reminder`, only that kind is returned and only that permission is requested. Without it, or with `--type all`, you get both, and the command asks for access to both.

**Output:**

```json
{
  "calendars": [
    {
      "id": "CA513B39-1659-4359-8FE9-0C2A3DCEF153",
      "title": "Work",
      "type": "event",
      "source": "iCloud",
      "calendarType": "calDAV",
      "color": "#0088FF",
      "allowsModifications": true,
      "isDefault": true
    }
  ],
  "status": "success"
}
```

`calendarType` is the kind of account behind the calendar: `local` (On My Mac), `calDAV` (iCloud, Google, Fastmail…), `exchange`, `subscription` (a read-only feed such as public holidays) or `birthday` (generated from Contacts). `isDefault` marks the calendar that `event add` uses when you don't pass `--calendar` (and, among reminder lists, the default list in Reminders; `reminder add` still needs `--list`).

### Create Calendar

**Command:**

```bash
ek-cli calendar add --title "Project X" --color "#FF5500"
```

### Update Calendar

**Command:**

```bash
ek-cli calendar update CALENDAR_ID --title "New Name" --color "#00FF00"
```

### Delete Calendar

**Command:**

```bash
ek-cli calendar delete CALENDAR_ID --dry-run
ek-cli calendar delete CALENDAR_ID --yes
```

Deleting a calendar also deletes every event or reminder in it and can't be undone. `--dry-run` deletes nothing and reports the calendar in `wouldDelete`; a real delete reports it in `deletedCalendar`.

#### Confirming a delete

`calendar delete`, `event delete` and `reminder delete` show what they are about to delete and ask:

```text
Event "Team sync"
  When      Tue, 5 Jan 2027, 10:00 – 10:30
  Calendar  Work (iCloud)
  Scope     this occurrence and every later one
EventKit can also remove a series split off from this one earlier; the result of the delete then lists it in alsoAffected.
Delete? [y/N]
```

- Only `y` or `yes` deletes. Anything else, or Ctrl-D, ends in the error `Cancelled: nothing was deleted.` and exit code `1`.
- `--yes` deletes without asking. `--dry-run` only previews, also together with `--yes`.
- The question is on stderr and the answer is read from stdin, so stdout has only the result and can be redirected. When stdin or stderr is not a terminal, as in a script, a pipe or a scheduled job, the command can't ask: without `--yes` it deletes nothing and exits `1`.
- After a yes the item is looked up again. If what the question showed has changed meanwhile, for example because another device moved the event, nothing is deleted.
- Long titles are cut off in the question, and control characters are escaped.

### Aliases

Use friendly names instead of UUIDs. Aliases work anywhere a calendar ID is accepted.

`--calendar` and `--list` also take a calendar's title, in any case, when it is not an ID or an alias: `--calendar Work`, `--list "Shopping list"`. A title that several calendars have is refused with the ID of each; an alias settles which you mean. An empty value is never a title. A title with a comma in it can't be passed where several calendars can (`work,personal`). `calendar update` and `calendar delete` take an ID or an alias only. A title is text that someone else may have chosen, in a shared or subscribed calendar: in a script, quote it as you would an event's title.

**Set alias:**

```bash
ek-cli alias set work "CA513B39-1659-4359-8FE9-0C2A3DCEF153"
ek-cli alias set personal "4E367C6F-354B-4811-935E-7F25A1BB7D39"
```

Alias names can't be empty, start or end with whitespace, contain commas or control characters, or look like a calendar ID (a UUID). An argument that is itself a UUID is always treated as an ID, never as an alias.

**List aliases:**

```bash
ek-cli alias list
```

**Output:**

```json
{
  "aliases": [
    { "name": "groceries", "id": "E30AE972-8F29-40AF-BFB9-E984B98B08AB" },
    { "name": "personal", "id": "4E367C6F-354B-4811-935E-7F25A1BB7D39" },
    { "name": "work", "id": "CA513B39-1659-4359-8FE9-0C2A3DCEF153" }
  ],
  "count": 3,
  "configPath": "~/.config/ek-cli/config.json",
  "status": "success"
}
```

**Remove alias:**

```bash
ek-cli alias remove work
```

**Usage:**

```bash
# These are equivalent:
ek-cli event list --calendar "CA513B39-1659-4359-8FE9-0C2A3DCEF153" --from "2026-01-01T00:00:00Z" --to "2026-01-31T23:59:59Z"
ek-cli event list --calendar work --from "2026-01-01T00:00:00Z" --to "2026-01-31T23:59:59Z"
```

Aliases are stored in `~/.config/ek-cli/config.json`. The empty `config.lock` next to it is a lock file ek-cli holds while it updates aliases.

## Events

### List Events

**Command:**

```bash
ek-cli event list --calendar work --from "2026-01-01T00:00:00Z" --to "2026-01-31T23:59:59Z"
```

Every flag is optional. Leave out `--calendar` to list every calendar, `--from` to start at the beginning of today, and `--to` to stop `--days` days (default 7) after the start (`--days` and `--to` can't be combined). The range starts at `--from` and ends before `--to`: an event that starts at that very moment is not listed. A day without a time (`--to today`, `--to 2026-03-31`) includes that whole day, so `--from today --to today` is today. Ranges longer than four years work too, up to 36500 days (about a century; `next` and `free` share that limit). EventKit caps a single query at four years, so ek-cli fetches them in pieces:

```bash
ek-cli event list                           # every calendar, today and the next 6 days
ek-cli event list --calendar work --days 14
ek-cli event list --from 2026-03-01 --to 2026-03-31   # all of March
```

A `--calendar` that was passed but names nothing (`--calendar "$UNSET"`) is an error, not a silent widening to every calendar.

To fetch events from multiple calendars in a single call, pass a comma-separated list of IDs, aliases or titles. Each event's source calendar is reported in its `calendar` field, so the merged stream is still distinguishable:

```bash
ek-cli event list --calendar work,personal --from "2026-01-01T00:00:00Z" --to "2026-01-31T23:59:59Z"
```

**Filtering:**

Narrow the result set further with `--search` (a case-insensitive substring match on the title) and `--availability` (one of `busy`, `free`, `tentative`, `unavailable`, `notSupported`). Both filters compose with each other and with the calendar/date selection.

`--search` looks only at fields the command returns, so that it can't be used to probe text the output leaves out. To search location or notes as well, include them: `--search "Room 301" --include location`. For the same reason, `--search` together with `--fields` needs `title` among the fields.

```bash
# Just the standup-related events
ek-cli event list --calendar work --from "$NOWISH" --to "$TOMORROW" --search standup

# Only "busy" events — useful for finding actual blocked-out time
ek-cli event list --calendar work --from "$NOWISH" --to "$TOMORROW" --availability busy

# Combine — standups marked busy
ek-cli event list --calendar work --from "$NOWISH" --to "$TOMORROW" --search standup --availability busy
```

**Output:**

```json
{
  "count": 2,
  "events": [
    {
      "id": "ABC123:DEF456",
      "title": "Team Meeting",
      "calendar": {
        "id": "CA513B39-1659-4359-8FE9-0C2A3DCEF153",
        "title": "Work",
        "calendarType": "calDAV",
        "source": "iCloud"
      },
      "startDate": "2026-01-15T09:00:00+11:00",
      "endDate": "2026-01-15T10:00:00+11:00",
      "weekday": "thursday",
      "allDay": false,
      "hasRecurrenceRules": false,
      "occurrenceDate": "2026-01-15T09:00:00+11:00",
      "isDetached": false,
      "availability": "busy",
      "myStatus": null
    }
  ],
  "searchedFrom": "2026-01-01T11:00:00+11:00",
  "searchedFromWeekday": "thursday",
  "searchedTo": "2026-02-01T10:59:59+11:00",
  "status": "success"
}
```

`searchedFrom` and `searchedTo` are the range as ek-cli understood it, in local time, so the moments that `today`, `--days 7` or a bare date stood for can be read from the output, and `searchedFromWeekday` names the day the range starts on. `today` and `tomorrow` report them too; `next` does not, since it stops at `--count` events.

#### Record details: `--include`

Records are brief by default: they leave out location, notes, people, alarms and other personal details nobody asked for. Name the details you want with `--include`:

| `--include` | Adds |
| ------ | --------- |
| `location` | `location` and `travelTimeMinutes`, both `null` when empty |
| `notes` | `notes`, `null` when empty |
| `url` | `url`, only when the event has one |
| `attendees` | `attendees` |
| `organizer` | `organizer`, `null` when there is none |
| `alarms` | `hasAlarms` and `alarms` |
| `recurrence` | `recurrenceRules` |

```bash
ek-cli event show 'EVENT_ID' --include location,notes
ek-cli event list --calendar work --include attendees,organizer
ek-cli today --include all
```

- Names are comma-separated, and `all` adds every detail. An unknown name is rejected with exit code `64` and a message naming it, so a typo can't silently drop a detail. An empty value adds nothing.
- Every command that returns an event or reminder takes it: every `event` and `reminder` command, and `today`, `tomorrow` and `next`. `calendar`, `alias`, `free`, `install` and `uninstall` don't.
- The results of `add`, `update` and `delete`, and `--dry-run` previews, are brief too unless `--include` is given.

Some fields say where an event came from, so you can tell your own entries from invitations and subscribed feeds. `calendar.calendarType` and `calendar.source`, which match `calendar list`, and `myStatus` are there unless `--fields` leaves them out. `myStatus` is your own reply as an attendee (`pending` for an unanswered invitation), or `null` when you aren't one. With `--include organizer`, `organizer` is `{"name", "email", "isCurrentUser"}` (`email` only when known), or `null` when there is none. With `--include attendees`, each attendee also has `isCurrentUser`. Treat these as hints, since the person sending an invitation chooses the organizer's name just as they choose its title.

`hasRecurrenceRules` says whether an event repeats. With `--include recurrence`, `recurrenceRules` describes the rule in the same terms the `--recurrence-*` flags use, so it can be read off one event and handed to another:

```json
"recurrenceRules": [
  {
    "frequency": "weekly",
    "interval": 1,
    "daysOfTheWeek": ["mon", "wed", "fri"],
    "daysOfTheMonth": null,
    "monthsOfTheYear": null,
    "weeksOfTheYear": null,
    "daysOfTheYear": null,
    "setPositions": null,
    "endCount": 20,
    "endDate": null
  }
]
```

`weekday` is the day the event starts, in your time zone (`monday` to `sunday`); an event of several days is in the list of every day it covers, each time with the dates of the whole event.

Every occurrence of a series is listed separately and they share one `id`, except occurrences edited on their own, whose `id` adds a `/RID=…` suffix. `occurrenceDate` says which occurrence each one is (see [Recurring events](#recurring-events)), and `isDetached` is `true` for an occurrence that was edited on its own.

#### Fewer fields: `--fields`

A brief record still carries the title, the times and the calendar. When a request needs less, name the basic fields to keep:

```bash
ek-cli event list --calendar work --fields startDate,endDate    # when, without what
ek-cli today --fields title,startDate
ek-cli event list --fields id,startDate,calendar.id             # one key of a nested object
ek-cli reminder list --list personal --fields title,dueDate
ek-cli calendar list --fields id,title                          # no account names
ek-cli free --calendar work --fields startDate,endDate
```

| Records | Commands | Fields |
| ------ | --------- | --------- |
| Events | every `event` command, `today`, `tomorrow`, `next` | `id`, `title`, `calendar` (or `calendar.id`, `calendar.title`, `calendar.calendarType`, `calendar.source`), `startDate`, `endDate`, `weekday`, `allDay`, `occurrenceDate`, `isDetached`, `hasRecurrenceRules`, `availability`, `myStatus` |
| Reminders | every `reminder` command | `id`, `title`, `list` (or `list.id`, `list.title`), `completed`, `priority`, `dueDate`, `completionDate` |
| Calendars | `calendar list`, `calendar delete` | `id`, `title`, `type`, `source`, `calendarType`, `color`, `allowsModifications`, `isDefault` |
| Free slots | `free` | `startDate`, `endDate`, `durationMinutes`, `weekday` |

- `--fields` chooses among the basic fields; `--include` adds details, and the two combine: `--fields startDate --include location` returns the start and the location. A detail such as `notes` is rejected in `--fields`; the error names the `--include` to use.
- Names are comma-separated and case-insensitive. An unknown name, or a value with no name in it (`--fields "$UNSET"`, say), is rejected with exit code `64` and the list of valid names, before anything is read or changed. Given twice, the last `--fields` counts.
- A field you name is always in the record: `completionDate` is `null` for an open reminder, where the full record leaves the key out.
- Keep `id`, and `occurrenceDate` for events, to pass a record on to `show`, `update` or `delete`. After `add` and `event update --span future`, the record is the only place the new ID appears.
- `--dry-run` can't be combined with `--fields`: a delete preview is what you confirm, so it shows the whole record.
- CSV and text output lose the same columns.

`--fields` shapes records, not everything a command prints. An error can still name the item it is about, and `warnings` and `alsoAffected` name other series that a series-wide `event update` or `event delete` changed. It is not a barrier: the caller chooses whether to pass it.

### Quick date ranges: `today` / `tomorrow` / `next`

Three top-level shortcuts wrap the most common `event list` queries with a pre-computed local date range. No more `date -u -v+1d` shell prelude (which is BSD-only and breaks on Linux):

```bash
# Events occurring today (local time), across every calendar
ek-cli today

# Just one calendar
ek-cli today --calendar work

# Events occurring tomorrow
ek-cli tomorrow --calendar work

# The single next upcoming event (looks 90 days ahead by default)
ek-cli next --calendar work

# The next N events
ek-cli next --calendar work --count 5

# Look further out
ek-cli next --calendar work --count 5 --days 365
```

All three accept the same filter / format flags as `event list` (`--search`, `--availability`, `--format`, `--include`, `--fields`, and comma-separated `--calendar`, which can be left out for every calendar), so they compose:

```bash
ek-cli today --calendar work,personal --availability busy --format csv
ek-cli next --calendar work --search standup --count 3 --format text
```

`next` returns events sorted by start time ascending and includes events that are currently in progress (their `endDate` is still in the future).

### Show Event

**Command:**

```bash
ek-cli event show 'EVENT_ID'

# One occurrence of a recurring event
ek-cli event show 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00"

# With its location, notes and attendees
ek-cli event show 'EVENT_ID' --include location,notes,attendees
```

### Add Event

Basic event:

```bash
ek-cli event add --calendar work --title "Lunch" --start "2026-02-10T12:30:00Z" --end "2026-02-10T13:30:00Z"
```

Without `--calendar`, the event goes in your default calendar for new events (the one `calendar list` marks `isDefault`, set in Calendar → Settings → General):

```bash
ek-cli event add --title "Dentist" --start "fri 3pm" --end "fri 4pm"
```

With location, notes, and alarms:

```bash
ek-cli event add \
  --calendar work \
  --title "Project Review" \
  --start "2026-02-15T14:00:00Z" \
  --end "2026-02-15T15:30:00Z" \
  --location "Building 2, Room 301" \
  --notes "Bring Q1 reports" \
  --alarms "10m,1h"
```

The `--location` text is stored as given. Add `--geocode` to look it up with Apple's geocoding service (CLGeocoder) so Calendar can attach coordinates to the event. `--geocode` needs `--location` in the same command. `event update --location` takes the same flag; without it, the new text replaces the old location, so an event that had coordinates loses them. Either way the event, location included, syncs with its calendar's account.

Recurring event (weekly):

```bash
ek-cli event add \
  --calendar personal \
  --title "Gym" \
  --start "2026-02-12T18:00:00Z" \
  --end "2026-02-12T19:00:00Z" \
  --recurrence-frequency weekly \
  --recurrence-days "mon,wed,fri" \
  --recurrence-end-count 20
```

The recurrence flags:

| Flag | Meaning |
| ---- | ------- |
| `--recurrence-frequency` | `daily`, `weekly`, `monthly` or `yearly` (and `none` on `event update`) |
| `--recurrence-interval` | Every N periods — `2` with `weekly` is fortnightly |
| `--recurrence-end-count` | Stop after N occurrences |
| `--recurrence-end-date` | Stop on this date, including it: a plain date such as `2026-12-01` keeps that day's occurrence (`none` on `event update` makes the series open-ended) |
| `--recurrence-days` | Days of the week: `mon,wed`; `1mon` is the first Monday, `-1fri` the last Friday (monthly and yearly rules) |
| `--recurrence-days-of-month` | `1,15`, or `-1` for the last day (monthly rules) |
| `--recurrence-months` | `1-12` or names: `jan,jul` (yearly rules) |
| `--recurrence-weeks-of-year` | `1-53`, or negative from the end (yearly rules) |
| `--recurrence-days-of-year` | `1-366`, or negative from the end (yearly rules) |
| `--recurrence-set-positions` | Picks among the days the other flags select: with `--recurrence-frequency monthly`, `--recurrence-days mon,tue,wed,thu,fri --recurrence-set-positions -1` is the last weekday of the month |

Values are checked before anything is saved: a typo, a zero, an out-of-range number, or a flag that doesn't apply to the frequency (say `--recurrence-months` on a weekly rule, which EventKit would silently ignore) is an error that names the problem. Negative values work with or without `=` (`--recurrence-days -1fri`).

With travel time:

```bash
ek-cli event add \
  --calendar work \
  --title "Client Site Visit" \
  --start "2026-02-20T14:00:00Z" \
  --end "2026-02-20T16:00:00Z" \
  --location "1 Infinite Loop, Cupertino, CA" \
  --travel-time 30
```

**Output:**

```json
{
  "status": "success",
  "message": "Event created successfully",
  "event": {
    "id": "NEW123:EVENT456",
    "title": "Lunch",
    "calendar": {
      "id": "CA513B39-1659-4359-8FE9-0C2A3DCEF153",
      "title": "Work",
      "calendarType": "calDAV",
      "source": "iCloud"
    },
    "startDate": "2026-02-10T12:30:00+11:00",
    "endDate": "2026-02-10T13:30:00+11:00",
    "weekday": "tuesday",
    "allDay": false,
    "hasRecurrenceRules": false,
    "occurrenceDate": "2026-02-10T12:30:00+11:00",
    "isDetached": false,
    "availability": "busy",
    "myStatus": null
  }
}
```

The new event comes back brief. To check the details you set, add `--include` with their names (`--include location,notes,alarms` for the Project Review example above).

### Update Event

All flags are optional — only the fields you pass will be changed:

```bash
ek-cli event update 'EVENT_ID' --title "New title"
```

With multiple fields:

```bash
ek-cli event update 'EVENT_ID' \
  --title "Updated title" \
  --start "2026-02-15T14:00:00Z" \
  --end "2026-02-15T15:30:00Z" \
  --location "Building 2, Room 301" \
  --notes "Updated notes" \
  --alarms "10,30" \
  --travel-time 20 \
  --availability busy \
  --url "https://example.com/meeting" \
  --include location,notes,alarms
```

An empty `--url ""` takes the link away.

Move an event to another calendar with `--calendar` (an ID, alias or title):

```bash
ek-cli event update 'EVENT_ID' --calendar personal
```

Updating a recurring event takes `--occurrence` and `--span`, and can change the recurrence itself; see [Recurring events](#recurring-events).

**Output:**

```json
{
  "status": "success",
  "message": "Event updated successfully",
  "event": {
    "id": "ABC123:DEF456",
    "title": "Updated title",
    "calendar": {
      "id": "CA513B39-1659-4359-8FE9-0C2A3DCEF153",
      "title": "Work",
      "calendarType": "calDAV",
      "source": "iCloud"
    },
    "startDate": "2026-02-15T14:00:00+08:00",
    "endDate": "2026-02-15T15:30:00+08:00",
    "weekday": "sunday",
    "location": "Building 2, Room 301",
    "notes": "Updated notes",
    "allDay": false,
    "hasAlarms": true,
    "alarms": [
      { "type": "relative", "minutesBeforeStart": 10 },
      { "type": "relative", "minutesBeforeStart": 30 }
    ],
    "travelTimeMinutes": 20,
    "hasRecurrenceRules": false,
    "occurrenceDate": "2026-02-15T14:00:00+08:00",
    "isDetached": false,
    "availability": "busy",
    "myStatus": null
  },
  "span": "this"
}
```

### Recurring events

Every occurrence of a recurring series shares one event ID; `event list` shows each occurrence with that same `id` and its own `startDate`. So for a recurring event, an ID alone doesn't say *which* meeting you mean. Two flags on `event update` and `event delete` do:

- `--occurrence DATE` picks the occurrence: pass its `startDate` from `event list` (or its `occurrenceDate`, the slot it was originally scheduled in, if it has since been moved). Any [date format](#date-format) works.
- `--span this|future|all` says how far the change reaches: just that occurrence (the default), that occurrence and every later one, or the whole series.

```bash
# Rename just the 16 March standup
ek-cli event update 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00" --title "Standup (demo day)"

# Move every standup from 16 March onwards to 10:30
ek-cli event update 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00" --span future \
  --start "2026-03-16T10:30:00+11:00" --end "2026-03-16T10:45:00+11:00"

# Rename the whole series
ek-cli event update 'EVENT_ID' --span all --title "Daily sync"

# Cancel one occurrence, or the series from a date onwards, or all of it
ek-cli event delete 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00"
ek-cli event delete 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00" --span future
ek-cli event delete 'EVENT_ID' --span all
```

A recurring event's ID without `--occurrence` is refused unless the span is `all`. So is an `--occurrence` that matches two occurrences (one moved onto another's slot); the error lists both IDs to choose from. EventKit resolves a bare series ID to the series' *first* occurrence, so without this check, `event delete` on a listed weekly meeting would silently delete the first meeting of the series instead of the one you were looking at.

How the spans behave:

- **`this`** edits only the chosen occurrence. It becomes *detached*: it keeps its own changes, reports `isDetached: true`, and gets an ID of its own (the series ID plus `/RID=…`), which also works directly.
- **`future`** splits the series at the chosen occurrence. Earlier occurrences keep the old ID; the chosen occurrence and those after it become a new series with a new ID, reported in the output.
- **`all`** applies to the whole series. With `--occurrence`, new `--start` / `--end` times are measured against that occurrence and the same shift is applied to the whole series. So moving the 16 March meeting to 11:00 moves every occurrence to 11:00; it doesn't make the series start on 16 March. The shift is in clock time in the event's own time zone, so it lands at the same time of day either side of a daylight-saving change. Occurrences edited on their own keep their own times, except the one you addressed, which goes where you said.

Moving a series' times, or re-saving its rule with a new end, makes EventKit forget which occurrences had been deleted, so they reappear; ek-cli notices and deletes them again, reporting `recancelledOccurrences`. A move onto a different weekday is refused for a rule pinned to particular days (`--recurrence-days mon`), since EventKit would keep repeating on the old days; pass the new `--recurrence-days` with it. The same goes for a different day of the month with `--recurrence-days-of-month`, and so on. Moving a Monday series a week later is fine.

Changing the recurrence itself uses the same `--recurrence-*` flags as `event add`, and needs `--span future` or `--span all` on an event that already repeats (with `this`, EventKit would just detach the occurrence). A `--recurrence-frequency` starts a fresh rule, keeping only the old end unless you give a new one. Without one, each flag replaces just that part of the existing rule, and a series ending after N occurrences still ends after N in total when split with `--span future`. Changing the rule discards occurrences that were edited or deleted individually, as Calendar does:

```bash
# End the series after 10 occurrences, keeping everything else
ek-cli event update 'EVENT_ID' --span all --recurrence-end-count 10

# From the 16 March occurrence on, switch to fortnightly
ek-cli event update 'EVENT_ID' --occurrence "2026-03-16T10:00:00+11:00" --span future \
  --recurrence-frequency weekly --recurrence-interval 2

# Stop repeating: keep only the first occurrence
ek-cli event update 'EVENT_ID' --span all --recurrence-frequency none

# Make a one-off event repeat
ek-cli event update 'EVENT_ID' --recurrence-frequency monthly --recurrence-days=-1fri
```

Add `--include recurrence` to see the resulting rule in `recurrenceRules`.

Moving a recurring event to another calendar needs `--span all`, because EventKit can only move a series as a whole. Saving a single occurrence into another calendar moves every occurrence anyway.

One EventKit quirk to know about: a series split with `--span future` stays linked to the series it came from, and some later `--span all` changes to the original reach into it. Deleting the original with `--span all` deletes the split-off series too, and moving the original's times can move it and drop some of its occurrences. EventKit offers no way to prevent this, so ek-cli compares the calendar before and after every series-wide change and reports any other series that changed in `alsoAffected`, with a note in `warnings`:

```json
"alsoAffected": [
  { "id": "ABC123:SPLIT789", "title": "Standup", "change": "deleted", "occurrencesBefore": 6, "occurrencesAfter": 0 }
],
"warnings": ["EventKit also changed another series in this calendar: 'Standup', ..."]
```

### Alarms and travel time

`--alarms` takes comma-separated offsets from the start and **replaces** every
existing alarm on the event (it does not append). Each offset is a number with an
optional unit: `m` (minutes, the default), `h`, `d` or `w`, case-insensitive. The
longer spellings date offsets accept (`min`, `hr`, `day`, `week` and plurals) work
too. A bare or negative offset is *before* the start; a leading `+` means *after*:

```bash
ek-cli event update 'EVENT_ID' --alarms "10,60"        # 10 min and 1 hour before
ek-cli event update 'EVENT_ID' --alarms "15m,1h,1d"    # 15 min, 1 hour and 1 day before
ek-cli event update 'EVENT_ID' --alarms "+15m"         # 15 min after the start
ek-cli event update 'EVENT_ID' --alarms "1.5h"         # 90 min before
ek-cli event update 'EVENT_ID' --alarms "0"            # at the start
ek-cli event update 'EVENT_ID' --alarms none           # remove every alarm
```

A bare number is minutes. `none` or an empty string (`--alarms ""`) means no alarms. On `event
update` that clears them; on `event add` it just asks for none, and the calendar's
own default alarm may still apply (see below). An offset that starts with `-` works
with or without `=` (`--alarms -15` or `--alarms=-15`), though since `-15` and `15`
mean the same thing, it's simpler to leave the sign off.

To keep an event's alarms and add more, use `--add-alarms` on `event update`. It takes
the same format, and skips an alarm the event already has:

```bash
ek-cli event update 'EVENT_ID' --add-alarms 1d         # keep the existing alarms, add a day-before one
```

`--alarms` and `--add-alarms` can't be combined in one command.

Every entry has to be valid, or the command fails *before* touching the event and
names the entry it rejected (`Invalid --alarms value. "1hour30" is not an alarm
offset...`). Nothing is silently skipped. In particular:

- **Whole minutes only.** `1.5h` and `0.25h` are fine, but `1.5m` and `30s` are
  rejected: event output reports alarms in whole minutes, so a finer alarm wouldn't
  read back as what you set.
- **At most a year either side** (365 days, so `52w` and `365d` are fine). EventKit
  would accept more, but an offset that large is almost always the wrong unit, such
  as `10080h` typed where `10080m` (a week) was meant.
- Units can't be combined (`1h30m`); write `90m` or `1.5h`. Months and years are
  not units, for the same reason as in [date offsets](#shorthand).

With `--include alarms,location`, both are in the event JSON (travel time comes
with `location`), in the same units the flags accept, so output reads back as input
(mind the sign for alarms after the start, below):

```json
"alarms": [
  { "type": "relative", "minutesBeforeStart": 10 },
  { "type": "relative", "minutesBeforeStart": -15 },
  { "type": "absolute", "date": "2026-02-15T08:00:00+11:00" }
],
"travelTimeMinutes": 20
```

`minutesBeforeStart` is negative for an alarm that fires *after* the start, and goes
back in with a `+`: a rendered `-15` is `--alarms "+15"`. Passing `-15` back as-is
means 15 minutes *before*, because a leading `-` has always meant before on this
flag. Alarms set outside ek-cli may be absolute rather than relative, in
which case they carry a `date` instead. EventKit does not preserve the order alarms
were supplied in, so read them as a set.

Two things worth knowing:

- `hasAlarms` is **not** evidence that your `--alarms` took effect. Calendars apply a
  default alarm to new events, so a freshly created event usually reports
  `hasAlarms: true` with an alarm you never asked for. Check `alarms` instead.
- `travelTimeMinutes` is `null` when unset, and missing without `--include location`.
  EventKit exposes no public API for travel time, so ek-cli reads and writes it
  through KVC on an undocumented property; if a future macOS drops it,
  `--travel-time` returns a clear error rather than crashing.

### Delete Event

**Command:**

```bash
ek-cli event delete 'EVENT_ID'         # asks first
ek-cli event delete 'EVENT_ID' --yes   # doesn't ask
```

See [Confirming a delete](#confirming-a-delete). For a recurring event, add `--occurrence` and/or `--span` (see [Recurring events](#recurring-events)).

To check what would be deleted first, add `--dry-run`: nothing is deleted and the event is reported in `wouldDelete`.

```bash
ek-cli event delete 'EVENT_ID' --dry-run
```

**Output:**

```json
{
  "status": "success",
  "message": "Event deleted successfully",
  "deletedEventID": "ABC123:DEF456",
  "span": "this",
  "deletedEvent": {
    "id": "ABC123:DEF456",
    "title": "Team Meeting",
    "startDate": "2026-01-15T09:00:00+11:00"
  }
}
```

`deletedEvent` (abridged above) is the deleted event as it was just before deletion, with the same fields as `event show`. It is brief, as is `wouldDelete` with `--dry-run`; pass `--include all` to keep a full copy of what was removed.

## Finding Free Time

`ek-cli free` answers the question `event list` can't: not what's booked, but what isn't. It merges the busy intervals from all your event calendars, or from the ones you name, clips them to your working hours day by day, and reports the gaps big enough to be useful.

```bash
ek-cli free --calendar work --duration 30
```

**Output:**

```json
{
  "count": 2,
  "minimumDurationMinutes": 30,
  "slots": [
    {
      "startDate": "2026-09-07T09:00:00+10:00",
      "endDate": "2026-09-07T10:00:00+10:00",
      "durationMinutes": 60,
      "weekday": "monday"
    },
    {
      "startDate": "2026-09-07T11:00:00+10:00",
      "endDate": "2026-09-07T13:00:00+10:00",
      "durationMinutes": 120,
      "weekday": "monday"
    }
  ],
  "searchedFrom": "2026-09-07T08:15:00+10:00",
  "searchedTo": "2026-09-14T08:15:00+10:00",
  "workingHours": "09:00-17:00",
  "weekdays": "monday,tuesday,wednesday,thursday,friday",
  "busyEventCount": 11,
  "status": "success"
}
```

Each slot is a *maximal* gap, so its `durationMinutes` tells you how much room you actually have — `--duration` is the minimum a gap must reach to be reported, not the size of the slot returned, and it's echoed back at the top level as `minimumDurationMinutes`. Slots come back in chronological order, and use the same `startDate` / `endDate` field names as events.

### Options

| Flag | Default | Description |
| ------ | --------- | ------------- |
| `--calendar` | every event calendar | Calendar ID, alias or title. Comma-separated for several (`work,personal`) — their events are merged into one busy view. |
| `--duration` | `30` | Minimum usable slot length, in minutes. |
| `--from` | now | Search start — ISO 8601 or shorthand (see [Date Format](#date-format)). |
| `--to` | `--days` after the start | Search end — ISO 8601 or shorthand (see [Date Format](#date-format)). A day without a time includes that whole day. |
| `--days` | `7` | How far ahead to search when `--to` is omitted. |
| `--working-hours` | `09:00-17:00` | Daily window. `all` searches the whole day; overnight windows like `22:00-02:00` are supported. |
| `--weekdays` | `weekdays` | `mon,wed,fri`, a range (`mon-fri`, `fri-mon` wraps), or `weekdays` / `weekends` / `all`. An overnight window belongs to the day it *opens*, so `--working-hours 22:00-02:00 --weekdays mon-fri` includes Friday 22:00 – Saturday 02:00. |
| `--buffer` | `0` | Minutes to leave either side of every meeting, so back-to-back slots aren't proposed. |
| `--round` | `0` | Round slot starts up to the next multiple of N minutes (e.g. `15`), instead of whenever the previous meeting ended. |
| `--limit` | `20` | Maximum slots to return. |
| `--ignore-all-day` | off | Drop all-day events entirely instead of honouring their availability. |

### What counts as busy

An event blocks its time unless *you've already said it doesn't*, or its calendar gives you no way to say so:

- **Marked free** — `availability: free` never blocks. Everything else does, including `tentative`, `unavailable`, and the `notSupported` that calendars without availability report for a timed event.
- **Cancelled** — an event with a cancelled status doesn't block.
- **Declined** — an invitation you declined isn't a commitment, so it doesn't block.
- **All-day events** follow the same rule, so a busy all-day "Offsite" takes out the day while one marked free doesn't. One that can't be marked free, because its calendar has no availability (subscribed holidays, Birthdays), doesn't block either. That goes for every all-day entry of such a calendar, a colleague's leave in a subscribed feed included, so check those calendars yourself. `--ignore-all-day` skips all-day events altogether.

The rule leans on the availability you (or your calendar server) already recorded rather than guessing from event titles. The one guess is the all-day event that has no availability, which is taken as free.

When busy all-day events take whole days of the search, the JSON output says how many in `daysBlockedByAllDayEvents`, so a week of all-day markers isn't mistaken for a week without time. A day counts when those events alone leave it without a slot the search would offer. With `--ignore-all-day` the same number comes as `daysWithIgnoredAllDayEvents`: the slots on those days are open only if the all-day event really doesn't matter. Either field is left out when there is no such day.

### Examples

```bash
# An hour, in the next fortnight, with 15 minutes' padding around every meeting
ek-cli free --calendar work,personal --duration 60 --days 14 --buffer 15

# Early starts and Fridays off, with times landing on the quarter hour
ek-cli free --calendar work --working-hours 08:00-16:00 --weekdays mon-thu --round 15

# Any time at all this weekend — for scheduling that isn't work
ek-cli free --calendar personal --working-hours all --weekdays weekends

# Human-readable, for eyeballing
ek-cli free --calendar work --duration 45 --format text
```

The earliest workable start time, as a one-liner:

```bash
ek-cli free --calendar work --duration 30 --limit 1 | jq -r '.slots[0].startDate'
```

Slots are a first-class row type in CSV and text output, the same as events and reminders:

```bash
ek-cli free --calendar work --duration 30 --days 30 --format csv > openings.csv
```

## Reminders

### List Reminders

Open reminders (the default, same as `--completed false`):

```bash
ek-cli reminder list --list personal
```

Only completed:

```bash
ek-cli reminder list --list personal --completed true
```

All reminders, open and completed:

```bash
ek-cli reminder list --list personal --completed all
```

Substring filter on the title, and on notes when `--include notes` adds them:

```bash
ek-cli reminder list --list personal --search milk
ek-cli reminder list --list personal --search milk --include notes
```

**Output:**

```json
{
  "count": 2,
  "reminders": [
    {
      "id": "REM123-456-789",
      "title": "Buy groceries",
      "list": {
        "id": "4E367C6F-354B-4811-935E-7F25A1BB7D39",
        "title": "Reminders"
      },
      "dueDate": "2026-01-20T17:00:00+11:00",
      "completed": false,
      "priority": 0
    }
  ],
  "status": "success"
}
```

`dueDate` is `null` when unset, and `completionDate` appears once a reminder is completed. Like events, reminders are brief by default: `--include notes` adds `notes` (`null` when empty) and `--include url` adds `url` (only when set). The other detail names are accepted on reminder commands and add nothing.

```bash
ek-cli reminder list --list personal --include notes
```

### Show Reminder

**Command:**

```bash
ek-cli reminder show 'REMINDER_ID'

# With its notes and URL
ek-cli reminder show 'REMINDER_ID' --include notes,url
```

### Add Reminder

Simple reminder:

```bash
ek-cli reminder add --list personal --title "Call dentist"
```

With due date:

```bash
ek-cli reminder add --list personal --title "Submit expense report" --due "2026-01-25T09:00:00Z"
```

With priority and notes (priority: 0=none, 1=high, 5=medium, 9=low):

```bash
ek-cli reminder add \
  --list groceries \
  --title "Buy milk" \
  --due "2026-02-01T12:00:00Z" \
  --priority 1 \
  --notes "Check expiration date"
```

**Output:**

```json
{
  "status": "success",
  "message": "Reminder created successfully",
  "reminder": {
    "id": "NEWREM-123-456",
    "title": "Submit expense report",
    "list": {
      "id": "4E367C6F-354B-4811-935E-7F25A1BB7D39",
      "title": "Reminders"
    },
    "dueDate": "2026-01-25T09:00:00+11:00",
    "completed": false,
    "priority": 0
  }
}
```

### Update Reminder

**Command:**

```bash
ek-cli reminder update 'REMINDER_ID' --title "New title" --due "2026-02-01T09:00:00Z" --priority 1 --notes "Updated notes" --include notes
```

All flags are optional — only the fields you pass will be changed:

```bash
# Just change the title
ek-cli reminder update 'REMINDER_ID' --title "Renamed reminder"

# Bump priority and add a due date
ek-cli reminder update 'REMINDER_ID' --priority 1 --due "2026-03-10T09:00:00Z"

# Mark as completed via update (same effect as complete command)
ek-cli reminder update 'REMINDER_ID' --completed true
```

**Output:**

```json
{
  "status": "success",
  "message": "Reminder updated successfully",
  "reminder": {
    "id": "REM123-456-789",
    "title": "New title",
    "list": {
      "id": "4E367C6F-354B-4811-935E-7F25A1BB7D39",
      "title": "Reminders"
    },
    "dueDate": "2026-02-01T09:00:00+08:00",
    "completed": false,
    "priority": 1,
    "notes": "Updated notes"
  }
}
```

### Complete Reminder

**Command:**

```bash
ek-cli reminder complete 'REMINDER_ID'
```

**Output:**

```json
{
  "status": "success",
  "message": "Reminder marked as completed",
  "reminder": {
    "id": "REM123-456-789",
    "title": "Buy groceries",
    "list": {
      "id": "4E367C6F-354B-4811-935E-7F25A1BB7D39",
      "title": "Reminders"
    },
    "dueDate": "2026-01-20T17:00:00+11:00",
    "completed": true,
    "priority": 0,
    "completionDate": "2026-01-21T10:30:00+11:00"
  }
}
```

### Delete Reminder

**Command:**

```bash
ek-cli reminder delete 'REMINDER_ID'         # asks first
ek-cli reminder delete 'REMINDER_ID' --yes   # doesn't ask
```

See [Confirming a delete](#confirming-a-delete). To check what would be deleted first, add `--dry-run`: nothing is deleted and the reminder is reported in `wouldDelete`.

```bash
ek-cli reminder delete 'REMINDER_ID' --dry-run
```

The returned `deletedReminder` (and `wouldDelete` with `--dry-run`) is brief; pass `--include all` to keep a full copy of what was removed.

## Date Format

All date **inputs** (`--from`, `--to`, `--start`, `--end`, `--due`, `--recurrence-end-date`, `--occurrence`) accept an ISO 8601 timestamp, with or without a UTC offset, or a shorthand. They are interchangeable everywhere:

```bash
ek-cli event add --calendar work --title Standup --start "tomorrow 9am" --end "tomorrow 9:15am"
ek-cli event add --calendar work --title Review --start 2026-02-23T14:00 --end 2026-02-23T15:00
ek-cli event list --calendar work --from today --to +1w
ek-cli reminder add --list personal --title "Call the dentist" --due "fri 5pm"
```

### Shorthand

| Form | Example | Means |
| ------ | --------- | ------- |
| Now | `now` | The current instant |
| Offset | `+90m`, `+3d`, `+1w` | From now. Units: `m`/`min`, `h`/`hr`, `d`/`day`, `w`/`week` |
| Negative offset | `--from=-2h` | Same, backwards. Needs the `=` form — a bare `-2h` looks like a flag |
| Named day | `today`, `tomorrow`, `yesterday` | Local midnight of that day |
| Weekday | `fri`, `friday` | The next Friday, **today included** |
| Qualified weekday | `next fri`, `last fri` | The next / previous Friday, **today excluded** |
| Week | `next week`, `last week` | Seven days either side of today |
| Plain date | `2026-02-01` | Local midnight |
| Time | `14:30`, `3pm`, `9:15am` | That time today |
| Named time | `noon`, `midnight` | |
| Day + time | `tomorrow 3pm`, `next fri at 09:00`, `2026-02-01 14:30` | Any day above with any time above |

Case doesn't matter, and `at` is optional filler.

A bare day resolves to the **start** of that day. That's what `--from tomorrow` should mean, but it applies just as much to the other flags: `--start tomorrow` creates a midnight event and `--due tomorrow` sets a midnight due date. Add a time — `--start "tomorrow 9am"` — whenever you mean a point in the day rather than its beginning.

The exception is `--to`, the end of a range: a bare day there includes the **whole** day, so `--from today --to today` is today and `--to 2026-03-31` reaches the end of March. With a time (`--to "today 3pm"`), an offset or `now`, the range ends at that moment.

A bare number like `9` is **rejected**, not guessed — it could be 9am or the 9th, and being wrong there books a meeting three weeks out. Write `9am` or `09:00`. Months and years are not offset units for the same reason: `+3m` is unambiguously 3 minutes.

Times are grafted onto days by wall clock, so `tomorrow 09:00` is 9am even on the day the clocks change. A time the clocks skip or repeat is resolved the same way as [ISO 8601 without an offset](#iso-8601).

### ISO 8601

Accepted with any of these timezone suffixes, with or without fractional seconds, or with none at all. ISO is matched before the shorthand, and a timestamp with an offset is matched before one without, so a timestamp always parses as itself:

| Format | Example | Description |
| -------- | --------- | ------------- |
| UTC | `2026-01-15T09:00:00Z` | 9:00 AM UTC |
| Offset with colon | `2026-01-15T09:00:00+10:00` | 9:00 AM AEST (RFC 3339) |
| Compact offset | `2026-01-15T09:00:00+1000` | Same instant, jq-style `%z` form |
| No offset | `2026-01-15T09:00`, `2026-01-15T09:00:00`, `2026-01-15T09:00:00.250` | 9:00 AM in your Mac's time zone |
| No offset, space | `2026-01-15 09:00:00` | Same, in the form `date '+%F %T'` and databases print |

Without an offset, a timestamp is local wall-clock time, read in the Gregorian calendar whatever your region's calendar is set to. Every field has a fixed width (`09`, not `9`) and must be in range: `24:00`, `09:60`, `09:00:60` and `2026-02-31T09:00` are rejected rather than rolled over into the next hour, day or month. (`2026-01-15 9:00`, with a one-digit hour, still works as [shorthand](#shorthand), which has no seconds.)

Around a daylight-saving change, a local time can name no instant or two:

- **Skipped** (spring forward): the time moves forward by the length of the gap. In New York, `2026-03-08T02:30` is 3:30 AM EDT.
- **Repeated** (fall back): the first occurrence wins. In New York, `2026-11-01T01:30` is 1:30 AM EDT (`-04:00`), not the EST hour that follows.

The shorthand resolves times the same way, so `--start "tomorrow 2:30am"` and `--start 2026-03-08T02:30` always agree. Add an offset when you need the other occurrence of a repeated hour.

Timestamps in **output** are rendered in your local timezone and are always valid input, so values round-trip between commands. The rendering is controlled by `--time-format` on every command:

- `--time-format rfc3339` (default): colon-separated offset, `Z` for UTC — `2026-01-15T20:00:00+11:00`
- `--time-format compact`: no colon, and `+0000` instead of `Z` — `2026-01-15T20:00:00+1100`

`compact` exists because jq's `strptime` understands the `%z` offset form (`+1100`) but not the colon-separated `%:z` form (`+11:00`), so it can post-process ek-cli timestamps directly:

```bash
# "09:00AM Standup" — the next 5 events with 12-hour start times
ek-cli next --calendar work --count 5 --time-format compact |
  jq -r '.events[] | "\(.startDate | strptime("%Y-%m-%dT%H:%M:%S%z") | strftime("%I:%M%p")) \(.title)"'
```

## Scripting Examples

### Get calendar ID by name

```bash
CALENDAR_ID=$(ek-cli calendar list --type event | jq -r '.calendars[] | select(.title == "Work") | .id')
echo $CALENDAR_ID
```

### List today's events

```bash
ek-cli today --calendar "$CALENDAR_ID"
```

The `today` / `tomorrow` / `next` subcommands work out the date range locally, and they accept the same `--search`, `--availability`, `--include`, `--fields`, and `--format` flags as `event list`. (For anything they don't cover, `--from` and `--to` take the same shorthand — `--from today --to +1w` — so there's no need to wrangle `date -v+1d` either.)

```bash
# Tomorrow's busy meetings as CSV
ek-cli tomorrow --calendar work --availability busy --format csv

# Next 3 events with "standup" in the title
ek-cli next --calendar work --count 3 --search standup
```

### Create event from variables

```bash
TITLE="Sprint Planning"
START="2026-01-20T10:00:00Z"
END="2026-01-20T11:00:00Z"

ek-cli event add \
  --calendar "$CALENDAR_ID" \
  --title "$TITLE" \
  --start "$START" \
  --end "$END"
```

### Count incomplete reminders

```bash
ek-cli reminder list --list "$LIST_ID" --completed false | jq '.count'
```

### Export events to CSV

Use the built-in `--format csv` flag — no jq pipeline required. The CSV header is the union of every field across the returned events: the brief fields (or only those `--fields` names), plus any that `--include` adds. New fields are picked up automatically as they're added:

```bash
ek-cli event list \
  --calendar "$CALENDAR_ID" \
  --from "2026-01-01T00:00:00Z" \
  --to "2026-12-31T23:59:59Z" \
  --format csv \
  > events.csv
```

Nested objects flatten to dot-notated columns (e.g., `calendar.id`, `calendar.title`), and nested arrays (like `attendees`, with `--include attendees`) become a single JSON-encoded cell.

Event text comes from whoever sent the invitation, so CSV output neutralises it: a text field starting with `=`, `+`, `-` or `@` gets a leading `'`, so a spreadsheet doesn't run it as a formula, and control characters other than tab, CR and LF (which stay inside the quoted cell) are written as `\uXXXX`.

### Find a slot and book it

`free` and `event add` compose — the slot's `startDate` is already in a format `--start` accepts:

```bash
# --time-format compact so jq's strptime can read the offset (see Date Format)
SLOT=$(ek-cli free --calendar work --duration 30 --limit 1 --time-format compact)
START=$(echo "$SLOT" | jq -r '.slots[0].startDate')
END=$(echo "$SLOT" | jq -r '.slots[0].startDate as $s | $s
  | strptime("%Y-%m-%dT%H:%M:%S%z") | mktime + 1800
  | strftime("%Y-%m-%dT%H:%M:%S") + $s[19:]')

ek-cli event add --calendar work --title "Focus block" --start "$START" --end "$END"
```

`+ $s[19:]` re-attaches the slot's own UTC offset. Don't be tempted to write
`strftime("%Y-%m-%dT%H:%M:%SZ")` instead: jq's `strptime` hands back *local*
wall-clock fields and `mktime` reads them back as UTC, so labelling the result
`Z` books an event wrong by your whole UTC offset — a 30-minute focus block
becomes ten and a half hours in Sydney, and ends before it starts in New York.
This recipe relies on ek-cli rendering timestamps in your machine's own zone; it
isn't a general-purpose converter for timestamps from elsewhere.

### Human-readable plain text

`--format text` emits one `key: value` line per field, with a blank line between items — handy for `grep`, eyeballing, or quick `head`/`tail` checks:

```bash
ek-cli event list --calendar work --from "$TODAY" --to "$TOMORROW" --format text
```

Newlines and control characters in values are written as escapes (`\n`, `\u001B`), so each field stays on one line.

## Error Handling

All errors return JSON with `status: "error"` (or that object rendered as CSV or text under `--format`), except command lines the argument parser itself rejects; see the exit codes below:

```json
{
  "status": "error",
  "error": "No calendar has the ID, alias or title 'invalid-id'. Run `ek-cli calendar list` to see the calendars."
}
```

Common errors:

- `Permission denied`: Grant access in System Settings → Privacy & Security → Calendars/Reminders
- `No calendar has the ID, alias or title …`: find the calendar's ID or title with `ek-cli calendar list`
- `Invalid --<flag> date format`: the message echoes the value it rejected. Use an ISO 8601 timestamp (`2026-01-15T09:00:00Z`, `+10:00` or `+1000` offsets, or no offset for local time) or a shorthand such as `tomorrow 9am` or `+2h` — see [Date Format](#date-format)
- `Invalid --alarms value`: the message names the entry it rejected and why — see [Alarms and travel time](#alarms-and-travel-time)

Exit codes: `0` success, `1` failure (any `"status": "error"` output, including a refused or cancelled delete and a not-found event), `2` permission denied, `64` the argument parser rejected the command line (unknown command or flag, an ekctl 1.x command, missing value, a value outside a flag's fixed choices such as `--span sideways` or `--include birthday`, a non-number where a number is expected, `--geocode` without `--location`, or a `--fields` value or combination that isn't allowed), with plain usage text rather than JSON. So `ek-cli event delete "$ID" && echo done` only says done when something was deleted.

## Privacy

Whatever ek-cli prints goes wherever its caller sends it. When an AI agent runs ek-cli, the output becomes part of the conversation with its model provider and of the agent's session logs. Four things limit what gets there:

- **Brief records.** Events and reminders come back without location, notes, URL, attendees, organizer, alarms or recurrence rules unless [`--include`](#record-details---include) names them. `--search` looks only at fields the command returns.
- **Only the fields asked for.** [`--fields`](#fewer-fields---fields) cuts a record down to the basic fields it names: `--fields startDate,endDate` returns when events are, without their titles.
- **`ek-cli free`** answers "when am I free?" with time slots and a count of busy events, and no event text at all.
- **Your agent's permission rules.** `--include` is a request, and nothing in ek-cli stops an agent from making it. To be asked first, let plain reads through and require approval for any command line that contains `--include`. Match it anywhere on the line (`*--include*`): it can follow any sub-command, and it can be written `--include=notes`. Such a rule makes an agent that follows the skill ask first; it is not a barrier, since a command line can be written to hide the flag from a text match. `--fields` needs no rule of its own: it can only remove fields, and it rejects the names of details.

Some things still reach the caller by default: titles, times, calendar and reminder-list names, and the account name in `calendar.source`, which for some accounts is an email address. `calendar list` returns every calendar and list name; `--type event` or `--type reminder` narrows it to one kind. Granting Calendar or Reminders access to a terminal app also grants it to every program run from that terminal. ek-cli itself sends an address to Apple's geocoding service only when `--geocode` asks it to.

The bundled agent skill tells agents to read no more than a request needs.

## Help

```bash
ek-cli --help
ek-cli event --help
ek-cli event add --help
```
