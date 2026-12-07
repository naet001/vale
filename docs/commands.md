# Commands

Type `/` as the first character of the input to open the command palette. The
text after the slash is a fuzzy query: matching is a case-insensitive
subsequence over the command name and its keywords, and direct name matches rank
first. Shell commands use a separate `!` / `!!` prefix; see
[shell.md](shell.md).

```
 /new          Start a fresh conversation (clears context and history)
 /init         Inspect the project and create or update AGENTS.md
 /help         Show commands, keybindings, and tips
────────────────────────────────────────────────────────────
 > /n
 command · ↑/↓ select · tab complete · enter run · esc close
```

| Key | Action |
| --- | --- |
| characters | filter the command list |
| `Up` / `Down` | move the highlighted command |
| `Tab` | complete the highlighted command into the input |
| `Enter` | run the highlighted command |
| `Esc` | clear the input and close the palette |
| `PgUp` / `PgDn`, wheel | scroll the transcript (clicks do not pass through the palette) |

`Enter` on a bare `/` completes the highlighted command instead of running it,
so a stray `Enter` cannot clear a conversation. Normal text that starts with
`/` is treated as a command query; commands take precedence over steering.

## Commands

### `/new`

Clears both histories:

- the model-facing history in `Agent.messages`, so the next turn starts from
  scratch,
- the visible transcript.

Streaming, reasoning, tool, scroll, and hover state are reset, and one info line
is printed. Mode, reasoning effort, and configuration are unchanged. `/new` is
refused while a turn or user shell command is running because background work
would otherwise write into reset history.

### `/init`

`/init` starts a model turn with the AGENTS.md-generator prompt from
`commands/init_prompt()`. The model inspects the repository, checks for existing
agent instructions, and creates or updates a root-level `AGENTS.md` with
evidence-based sections for project overview, tech stack, structure,
architecture, commands, guidelines, testing, and important rules. It is
explicitly told not to make source-code changes.

The turn always runs in **build** mode, because it needs `write` (and possibly
`edit`), even when the header is in plan mode. The status line shows the mode the
turn actually uses. The transcript shows a compact `› /init` line rather than the
long prompt, with an extra info line when plan mode was overridden.

`/init` is idle-only. It is also a model turn, so it can take a while and needs
a working provider.

At startup, Vale reads the root `AGENTS.md` from its current working directory
once and includes it in the system context for every turn. If the file is absent,
Vale starts normally without extra project guidance; a read error is logged as a
warning and also does not prevent startup. The instructions survive mode
switches and `/new`, since those only rebuild the system message from the loaded
startup content. After `/init` creates or updates `AGENTS.md`, restart Vale to
load the new contents.

### `/help`

Appends the command list, palette usage, keybindings, and tips to the
transcript. It only edits the transcript, so it is available during a turn.

## Busy behavior

| Command | Idle | Turn running |
| --- | --- | --- |
| `/help` | runs | runs |
| `/new` | runs | refused with an info line |
| `/init` | runs | refused with an info line |
| `!cmd` | runs; output queued for the next turn | runs; output queued for the next turn |
| `!!cmd` | runs; display only | runs; display only |

## Implementation

- `commands/commands.v` is a leaf package: command metadata, `fuzzy_score()`,
  `filter()`, and the `/init` prompt. It has no imports and no UI state.
- `ui.v` owns the palette state (`palette_index`), input integration, command
  execution, and rendering. While the palette is open, `Up`/`Down` and `Tab` are
  owned by the palette; `Enter` is routed through `submit()`.
- `Agent.clear_history()` drops `messages`, steers, and the cancellation flag.
- `App.turn_mode` records the mode a running turn actually uses, so `/init` can
  run in build mode while `App.mode` (the header) stays in plan mode.

See [architecture.md](architecture.md) for how the palette fits the TUI, and
[development.md](development.md#tests) for the test layout.
