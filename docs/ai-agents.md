# ek-cli and AI agents

There are two ways for an AI agent to use ek-cli. A coding agent that has a shell runs the commands itself, and the [agent skill](#agent-skill) teaches it how. An app without a shell, such as Claude Desktop or LM Studio, calls them as tools of the [MCP server](#mcp-server). Both give the agent the rules of [Untrusted calendar content](../README.md#untrusted-calendar-content).

## Agent skill

`ek-cli install` installs a bundled [skill](../skills/ek-cli/SKILL.md) that teaches AI coding agents how to drive ek-cli: finding IDs, recurring-event spans, date formats, and permission prompts. The skill is embedded in the binary, so it works from a bare `/usr/local/bin/ek-cli`.

```bash
ek-cli install --agent claude                   # one agent
ek-cli install --agent claude --agent codex     # several agents (repeatable)
ek-cli install --agent all --scope project      # into the current project, to commit
ek-cli install --agent claude --dry-run         # report what would change, write nothing
```

Without `--agent`, nothing is installed: the error lists the agents detected on this Mac with the command to run for them, or says that none was found. `--agent all` installs for every supported agent, including ones you don't use. It never prompts.

| `--agent` | User scope (default) | `--scope project` |
| ------ | --------- | ------------- |
| `codex` | `~/.agents/skills/ek-cli/` | `.agents/skills/ek-cli/` |
| `claude` | `~/.claude/skills/ek-cli/` (honours `CLAUDE_CONFIG_DIR`) | `.claude/skills/ek-cli/` |
| `pi` | `~/.pi/agent/skills/ek-cli/` (honours `PI_CODING_AGENT_DIR`) | `.pi/skills/ek-cli/` |
| `antigravity` | `~/.gemini/antigravity-cli/skills/ek-cli/` | `.agents/skills/ek-cli/` |
| `antigravity-ide` | `~/.gemini/config/skills/ek-cli/` | `.agents/skills/ek-cli/` |
| `opencode` | `~/.config/opencode/skills/ek-cli/` (honours `XDG_CONFIG_HOME`) | `.opencode/skills/ek-cli/` |

Each agent gets a row in `results` with an `action` of `installed`, `updated`, `unchanged`, `would-install`, `would-update`, or `failed`. Writes are atomic. An existing `SKILL.md` that differs is first copied to `SKILL.md.<timestamp>.bak` beside it (reported as `backupPath`), and an identical one is left untouched. A replaced file keeps its permissions. A `SKILL.md` that is itself a symlink is never replaced, and a project install won't follow a link that leads outside the project. Locations follow `$HOME`, as the agents themselves do, and an environment variable above set to a relative path is reported as a failure rather than quietly ignored. `--dry-run` runs the same checks as a real install, so it reports the same failures. If any agent fails, the others are still installed and the command exits `1`.

Some agents read more than their own directory. OpenCode also loads `.claude/skills` and `.agents/skills`, Pi also loads `.agents/skills`, and Codex still reads the deprecated `~/.codex/skills`. So installing for several agents can show one of them the skill twice. Install just for the agents you use. Pi only loads project skills from projects you've marked trusted.

Start a new agent session afterwards so it picks up the skill.

`ek-cli uninstall` removes the skill again. Run it before you remove ek-cli itself, which leaves the skill behind.

```bash
ek-cli uninstall --agent all --dry-run          # see where the skill is installed, change nothing
ek-cli uninstall --agent claude                 # one agent (repeatable)
ek-cli uninstall --agent all --scope project    # from the current project
```

Without `--agent`, nothing is removed, and the error gives the first of these commands. It never prompts. Each agent gets a row in `results` with an `action` of `uninstalled`, `would-uninstall`, `absent` (there was no skill to remove, which is not an error), or `failed`. `--dry-run` runs the same checks as a real uninstall, so it reports the same failures. If any agent fails, the others are still uninstalled and the command exits `1`.

A `SKILL.md` identical to the one this ek-cli installs is deleted. One that differs, because you edited it or another version of ek-cli wrote it, is renamed to `SKILL.md.<timestamp>.bak` beside it (reported as `backupPath`). The `ek-cli` folder is removed when nothing is left in it but Finder's `.DS_Store`, which goes with it. Anything else, such as earlier backups, stays and keeps the folder, and the row's `note` says so. If the `ek-cli` folder or the `SKILL.md` is a symlink, only the link is removed, not what it points to. As with an install, a project uninstall won't follow a link that leads outside the project.

Agents that read the same folder lose the skill together. In a project that is Codex and both Antigravity agents, which share `.agents/skills`; the `note` names the ones you didn't choose. An agent whose `ek-cli` folder is a symlink to the removed one loses the skill too, and the `note` names it as well. OpenCode and Pi also read other agents' folders, as described above, so they may still see the skill after you uninstall it from their own.

## MCP server

`ek-cli mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server. An MCP client such as Claude Desktop or LM Studio starts it and calls ek-cli's commands as tools, so an AI model can read and change your calendars and reminders without a shell. You don't run it yourself: `ek-cli mcp install` registers it with your client, and the client starts it when it needs it.

```bash
ek-cli mcp install --agent claude-desktop                    # one client
ek-cli mcp install --agent claude-desktop --agent lm-studio  # several (repeatable)
ek-cli mcp install --agent all                               # every client detected on this Mac
ek-cli mcp install --agent claude-desktop --dry-run          # report what would change, write nothing
```

Without `--agent`, nothing is registered: the error lists the clients detected on this Mac with the command to run for them. `--agent all` registers with the detected clients only and reports the others as `skipped`. It never prompts. Restart the client afterwards so it loads the server.

| `--agent` | How it is registered |
| ------ | --------- |
| `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| `lm-studio` | `mcp.json` in LM Studio's home: where `~/.lmstudio-home-pointer` points, else `~/.cache/lm-studio` if it exists, else `~/.lmstudio` |
| `pi` | `~/.pi/agent/mcp.json` (honours `PI_CODING_AGENT_DIR`) |
| `antigravity`, `antigravity-ide` | `~/.gemini/config/mcp_config.json`, which the two share |
| `claude` | by running `claude mcp add-json --scope user ek-cli …` |
| `codex` | by running `codex mcp add ek-cli -- <ek-cli> mcp` |
| `opencode` | by running `opencode mcp add --global ek-cli -- <ek-cli> mcp` |

What is registered is the path ek-cli was started with, followed by `mcp`. A symlink in that path is kept, so an entry made through Homebrew's link still works after an upgrade. For LM Studio `--disclaim` follows `mcp`: with it ek-cli restarts itself as its own program, so that macOS holds ek-cli, not LM Studio, responsible for Calendar and Reminders requests (see [Permissions under an MCP client](#permissions-under-an-mcp-client)). If you added `--disclaim` yourself to another client's entry, that alone doesn't make it outdated, and where ek-cli updates the path it keeps the flag. Install ek-cli before you register it: an entry that points into a build folder breaks when the folder is cleaned, and the `note` of a row that was written says so.

For the clients with a config file, ek-cli sets `command` and `args` of the `ek-cli` entry under `mcpServers` and leaves the other entries and settings as they are. An `ek-cli` entry for a server at a `url` (or `serverUrl`) is replaced whole. The file is rewritten as a whole, so its keys come out sorted, its formatting changes, a number may be written differently (`1.0` as `1`) and of two keys with the same name one is lost; the original is first copied to `<name>.<timestamp>.bak` beside it (reported as `backupPath`). A file that isn't valid JSON, or whose `mcpServers` isn't an object, is left untouched and the row fails with the entry to paste in by hand. A new file is created readable by you only, a replaced one keeps its permissions, and a config that is a symlink is rewritten where it points.

Claude Code, Codex and OpenCode are set up through their own commands, which know their config formats. ek-cli adds the entry when there is none and reports `unchanged` when the same one is there. It never replaces an entry that differs: the row fails and gives the commands to run. For OpenCode that covers every `ek-cli` entry in `opencode.json` and `opencode.jsonc`, in its config directory and in `OPENCODE_CONFIG_DIR`, and in the file that `OPENCODE_CONFIG` names. A client whose command isn't on your `PATH` fails the same way when you named it, and is `skipped` whenever `--agent all` is given.

Each client gets a row in `results` with an `action` of `installed`, `updated`, `unchanged`, `would-install`, `would-update`, `skipped`, or `failed`. If any client fails, the others are still registered and the command exits `1`.

`ek-cli mcp uninstall` removes the entry again. Run both uninstalls, this one and `ek-cli uninstall`, before you remove ek-cli itself: afterwards the clients would still try to start a server that is gone.

```bash
ek-cli mcp uninstall --agent all --dry-run                     # see where ek-cli is registered, change nothing
ek-cli mcp uninstall --agent claude-desktop                    # one client
ek-cli mcp uninstall --agent claude-desktop --agent lm-studio  # several (repeatable)
ek-cli mcp uninstall --agent all                               # every supported client
```

Without `--agent`, nothing is removed, and the error gives the first of these commands. It never prompts. Unlike for an install, `--agent all` looks at every supported client, detected or not, since an entry can outlive the app. Restart the client afterwards so it unloads the server.

Each client gets a row in `results` with an `action` of `uninstalled`, `would-uninstall`, `absent` (there was no entry to remove, which is not an error), `skipped`, or `failed`. `skipped` is only for Codex, when `--agent all` is given and `codex` isn't on your `PATH`: without it ek-cli can't tell whether there is an entry. If you named Codex and didn't pass `all`, that is a failure. If any client fails, the others are still uninstalled and the command exits `1`.

Only an entry named `ek-cli` that starts an ek-cli as an MCP server is removed: its command is this ek-cli or any other program called `ek-cli`, and its first argument is `mcp`. So an entry from an earlier install at another path counts too, and so does one with `--disclaim`. A server at a `url` (or `serverUrl`), or anything else under the name, is left as it is, and the row fails and says how to remove it by hand.

For the clients with a config file, ek-cli takes the `ek-cli` entry out of `mcpServers` and leaves the other servers and settings. The file is rewritten in the same way as by an install, and the original is first copied to `<name>.<timestamp>.bak` beside it (reported as `backupPath`). Earlier backups are never deleted. A file ek-cli can't read as such a config is left untouched, and the row fails.

Claude Code and Codex are changed through their own programs, with `claude mcp remove --scope user ek-cli` and `codex mcp remove ek-cli`. There is no backup, so the row's `note` names what else the entry had, such as `env`, but never the values (for Codex it only looks at `env`). `--dry-run` gives the same note, so you can copy what you want to keep before you uninstall. When Claude Code has an entry but `claude` isn't on your `PATH`, the row fails and gives the command to run.

OpenCode has no command to remove a server, and ek-cli does not rewrite its config, so you remove an entry there by hand. The row fails, in a dry run too, and its `error` names every place where ek-cli found one in the files listed for OpenCode above, the only ones it reads. Delete `"ek-cli"` under `mcp.servers` or `mcp`, whichever the error says, in the file it names, restart OpenCode, and run `ek-cli mcp uninstall --agent opencode` again: it should now report `absent`.

### Tools

A command is a tool, named after its path: `ek-cli event list` is `event_list`, `ek-cli free` is `free`. Options are properties in snake_case (`--dry-run` is `dry_run`). `install`, `uninstall` and `mcp` themselves are not tools, and there is no `format` or `time_format`: a tool answers with the command's JSON in a lighter shape (below). A call that is refused before the command runs, or that the command's argument parser rejects, answers with a plain-text error instead.

There are 15 tools, fewer than there are commands, because a model chooses more surely among fewer. Four tools stand for several commands each:

| Tool | Commands | Which one a call runs |
| --- | --- | --- |
| `event_save` | `event add`, `event update` | `update` when `event_id` is given, `add` when it is left out |
| `reminder_save` | `reminder add`, `reminder update` | `update` when `reminder_id` is given, `add` when it is left out |
| `calendar_save` | `calendar add`, `calendar update` | `update` when `calendar_id` is given, `add` when it is left out |
| `delete` | `event delete`, `reminder delete`, `calendar delete` | the one `kind` names: `event`, `reminder` or `calendar`; the ID is `id` |

Such a call is checked as the command it runs would be on its own: a property that command doesn't take is refused, not dropped, so a `span` meant for an event never comes along to a reminder. `delete` is refused without a `kind` it knows, and a save with an empty ID is refused rather than taken for a new one. What a new event, reminder or calendar needs (`title`, and so on) is in the tool's description, since an update needs none of it.

The price of the save tools: a call that means to change something but leaves the ID out, or sends it as null, is a call for a new one. With a title, a start and an end it makes a second event instead of failing, where `event update` without an ID was an error. The server's instructions tell the model to pass the ID for every change.

One tool runs no command. `now` answers with the current date and time, the weekday and the time zone, which a model has no other way to learn; it takes no properties and needs no Calendar access. The moment is in the form a record has one in, local time to the minute (with the offset in the hour the clocks repeat):

```json
{"now":"2026-12-27T00:30","status":"success","timeZone":"Europe/Stockholm","weekday":"sunday"}
```

Three commands have no tool, because another tool does the same:

| Command | Call instead |
| --- | --- |
| `ek-cli today` | `event_list` with `days` `1` |
| `ek-cli tomorrow` | `event_list` with `from` `tomorrow` and `days` `1` |
| `ek-cli reminder complete` | `reminder_save` with `reminder_id` and `completed` `true` |

A tool's description is the command's help, with the text that many options share put in fewer words (the four tools above have a description of their own); `fields` does not list the field names, which the records show, and `include` does not offer `all`, so that a model names the details it needs. Only the tools that read take the two: `event_save`, `reminder_save` and `delete` answer with the one record they changed.

Properties are strings, except whole numbers (`days`, `limit`, `priority`), which are integers, and flags and true/false options (`dry_run`, `all_day`), which are booleans.

A tool's records are lighter than the command's, since a model reads every character and is misled by what it has no use for:

- A field that is `null` or an empty list is left out. So is a flag that is `false` (`allDay`, `hasRecurrenceRules`, `isDetached`, a reminder's `completed`) and an `availability` of `busy`, unless `fields` names it: what holds for most records goes without saying.
- A date is local time to the minute, without an offset: `2026-03-09T16:00`, the form every date property takes back. Seconds stay when they are not zero, and so does the offset in the hour the clocks repeat in autumn, where local time alone is two moments. An all-day event has days: `startDate` is its first day and `endDate` its last (`2026-06-22`).
- The `id` of an event or a reminder is a handle of six letters such as `qkzmpw`, which the server puts in the ID's place and takes back wherever an ID goes (see below).
- `calendar` (and a reminder's `list`) is the name alone, not an object, unless `fields` names a part of it (`calendar.id`). `calendar_list` has the IDs, and a `calendar` or `list` property takes the name as well. A name that is an alias and also the title of another calendar is refused with both IDs, since the title a record showed would otherwise reach the calendar the alias stands for; on the command line the alias wins.
- `occurrenceDate` is left out when it equals `startDate`, which `occurrence` takes as well.
- `searchedTo` of a range that ends with a day is that day, `2026-03-31`, as `to` takes it; the command prints the moment the search stops at, the start of April 1.
- In `calendar_list` a calendar is its `id`, `title`, `type` and `source`. `isDefault` is there only on the calendar new events or reminders go to, and `allowsModifications` only where it is `false`; `type` is left out when the call asked for one type. With `fields` the list has the fields it names, as the command prints them.
- In `event_list` and `next` an attendee is a `name` and a `status`, with `isCurrentUser` on your own entry. `event_show` with `include` `attendees` gives the `email` and `role` too.

When `free` reports days taken by all-day events (`daysBlockedByAllDayEvents`, or `daysWithIgnoredAllDayEvents` after `ignore_all_day`), it also has a `hint`: tell the user, and search without all-day events only when the user wants those days searched too.

A handle is made from the ID alone, not counted up, so a record has the same one for as long as its ID is the same, also after the server has started again. The server knows only the handles it has shown since it started, and keeps them for as long as it runs. One from an earlier run, such as a client's chat from yesterday, is refused with a message to list the events again, where a running number would have named whatever came second today. That a handle from an earlier run is by chance the handle of something else the server has shown takes one in 300 million for each record it has shown. Two records whose handles would be the same are as rare: the second then keeps its ID. A call may still pass a real ID, which is passed on as it is. If you ask the model for the ID of an event, what it has is the handle, which is of no use outside that server; `ek-cli event list` prints the IDs.

A tool call runs the command in a process of its own, so it does exactly what the command does, with the same checks and the same errors. Before that, the call itself is checked: an unknown property is refused rather than ignored, and a flag such as `dry_run` or `yes` must be a real `true` or `false`. Calls run one at a time.

`event_save` and `reminder_save` end the notes of what they create or change with a line such as `By agent 2026-12-25T23:59:59Z`, the time of the change in UTC, so you can see afterwards what a client of this server created or changed, and when. Every such call adds one, also a call that passes no `notes`, and the model can't turn that off. The notes are part of the event: attendees of a meeting you organise and everyone a calendar or list is shared with see the line too. It is a trace, not proof: whoever can write the notes can write or remove such a line, and a call that passes new `notes` drops the earlier lines unless the model repeats them. Deletes leave no line, and neither do changes to calendars and aliases, which have no notes. An agent that runs the command line through the skill leaves none either.

The server tells the client's model the rules of [Untrusted calendar content](../README.md#untrusted-calendar-content): text in events is data, deletes are previewed with `dry_run`, and `yes` is passed only after you confirmed. A `delete` call without `yes` is refused, but a model can pass it without having asked you: as with the skill, that is advice to the model, not a barrier. Your client's own tool permissions are the barrier: let the reading tools through and have it ask before the others. One `delete` tool removes events, reminders and whole calendars alike, so allowing it once and for all allows all three. In the same way, allowing `event_save` allows changing existing events as well as adding new ones.

### Permissions under an MCP client

macOS decides which program a Calendar or Reminders request belongs to. Started by Claude Desktop, ek-cli is asked about by itself: the prompt names ek-cli, and the grant appears under ek-cli in **System Settings → Privacy & Security**. From then on, any program on your Mac that runs this ek-cli can read and change your calendars without a prompt of its own, so grant it only if you are comfortable with that. A grant belongs to one build of ek-cli, and macOS may ask again after an upgrade.

A client that neither declares Calendar usage nor hands the request over to ek-cli can't show a prompt at all. ek-cli then reports that macOS refused without asking. While a prompt is open, a tool call gives up after 30 seconds with a message to answer the dialog and try again, so the model isn't left waiting. The server always sets that limit, whatever the `env` of its entry says. It is there for your own scripts too: set `EK_CLI_ACCESS_TIMEOUT` to a number of seconds, and a command that is still waiting for macOS by then fails with that message. `reminder list` then also waits no longer than that for Reminders to hand over the list. Without the variable, a command waits for as long as the dialog is open.

A call that is cancelled before its turn never runs. One that has already started is left to finish, because stopping an update half-way could leave a recurring series broken.
