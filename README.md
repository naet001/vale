# vale

A coding agent in [V](https://vlang.io). It talks to any OpenAI-compatible chat
completions API and can read files, write files, and run shell commands from a
terminal UI.

```
 vale  [BUILD] model: gpt-4o-mini
────────────────────────────────────────────────────────
 › read main.v
 ⚙ read {"path":"main.v"}
   module main
   ...
 ● main.v defines the entry point.

────────────────────────────────────────────────────────
 > _
 build · enter send · shift+enter newline · tab mode · pgup/pgdn · ctrl+d quit
```

## What it does

- **read** — read a file from disk.
- **write** — create or overwrite a file, creating parent directories.
- **edit** — replace one exact occurrence of a string in an existing file.
- **bash** — run a shell command and return its output.
- **plan mode** — read-only. `read` and a no-shell, allowlisted `bash` are
  offered to the model.
- **build mode** — all four tools are available. Commands run without an
  approval prompt.
- **one conversation** — switching modes keeps the transcript and the model
  history; `/new` starts a fresh conversation.
- **commands** — type `/` to fuzzy-search slash commands: `/new`, `/init`, and
  `/help`. See [Commands](#commands).
- **file references** — type `@` to fuzzy-search project files and skills.
  Select a file to add its relative path; the agent preloads its contents before
  the next request. See [docs/mentions.md](docs/mentions.md).
- **shell input** — start a line with `!` to run a command and add its output to
  context, or `!!` to run it without adding output to context. See
  [docs/shell.md](docs/shell.md).
- **streaming** — assistant text appears as it arrives, and tool calls show up
  as they run instead of waiting for the whole turn.
- **thinking blocks** — reasoning streams under an animated `Thinking…` header,
  then collapses to `Thought for 12s`. Reasoning never enters the model history
  or the log.
- **steering** — type and press `Enter` while a turn runs; the message is
  injected before the next model request.
- **cancellation** — `Ctrl+C` with an empty input cancels the turn after any
  running tool finishes.
- **diagnostics** — an optional file log records turns, requests, SSE events,
  tool calls, and errors. See [Logging](#logging).

## Quick start

Requirements: V 0.5 or newer and a C compiler. The pinned bobatea source is
committed under `./bobatea`, so no dependency installation step is required.

```sh
export VALE_API_KEY=sk-...
export VALE_MODEL=gpt-4o-mini

v -o vale .
./vale
```

`VALE_API_KEY` overrides the file's `api_key`; the file overrides
`OPENAI_API_KEY`, which is only a fallback. Point `VALE_BASE_URL` at any
OpenAI-compatible server; the default is `https://api.openai.com/v1`.

## Configuration

Instead of environment variables, put values in
`$XDG_CONFIG_HOME/vale/config.toml` when set; otherwise `%APPDATA%\vale\config.toml` on Windows or `~/.config/vale/config.toml` elsewhere:

```toml
model = "gpt-4o-mini"
base_url = "https://api.openai.com/v1"
api_key = "sk-..."
max_steps = 500
log_level = "info"
```

All file keys are optional; anything not set in the file falls back to the
environment or a default. XDG paths take precedence; Windows uses `%APPDATA%` for
configuration and `%LOCALAPPDATA%` for logs and daemon state when the XDG
variables are unset. Environment variables override the file per field,
except `OPENAI_API_KEY`, which is only a fallback when neither `VALE_API_KEY`
nor the file's `api_key` is set. A missing file is fine. If the file contains an
API key, restrict it with `chmod 600 ~/.config/vale/config.toml`. See
[docs/configuration.md](docs/configuration.md) for the full precedence rules.

## Logging

Logs go to a file because the TUI owns the terminal:

```sh
# Default: $XDG_STATE_HOME/vale/vale.log; on Windows without XDG_STATE_HOME: %LOCALAPPDATA%\vale\vale.log
```

- `VALE_LOG_LEVEL` or `log_level` sets `off`, `error`, `warn`, `info` (default),
  or `debug`.
- `VALE_LOG_FILE` or `log_file` overrides the default path.
- `debug` includes short, single-line previews of prompts, SSE payloads, tool
  arguments, and tool results. Reasoning is counted but never previewed. The API
  key and Authorization header are never logged.
- The log file is created with `0600` permissions. Set `VALE_LOG_LEVEL=off` to
  write nothing.

When logging is enabled, the startup transcript shows the active log path. See
[docs/development.md](docs/development.md#debugging-a-turn) for a debugging
recipe.

## Commands

Type `/` at the start of the input to open the command palette. Keep typing to
fuzzy-filter by command name or keyword, use `Up`/`Down` to select, `Tab` to
complete the highlighted command, and `Enter` to run it. `Esc` closes the
palette. Pressing `Enter` on a bare `/` completes the selection instead of
running it.

| Command | Action |
| --- | --- |
| `/new` | Clear the model context and the visible transcript. Mode, effort, and config are kept. Idle only. |
| `/init` | Ask the model to inspect the project and create or update a root `AGENTS.md`. Runs as a build-mode turn even when the header is in plan mode. Idle only. |
| `/help` | Show the command list, keybindings, and tips. Available during a turn. |

`/init` is a model turn, not a local file write: it uses `read`, `write`, and
`edit` to inspect the repository and produce an evidence-based `AGENTS.md`, and
it does not make unrelated source changes. Vale does not load `AGENTS.md` into
the context on startup.

## Keys

| Key | Action |
| --- | --- |
| `/` | open the fuzzy command palette when typed at the start of the input |
| `@` | open the fuzzy file/skill mention palette; `Tab` completes the selection |
| `!cmd` | run a shell command and add its output to context |
| `!!cmd` | run a shell command without adding its output to context |
| `Enter` | send the input or run the highlighted command; while a turn runs, queue normal text as steering |
| `Shift+Enter` | insert a newline (`Alt+Enter` is also supported where the terminal reports it) |
| `Tab` | toggle plan/build mode; complete the highlighted command while the palette is open |
| `PgUp` / `PgDn` | scroll the transcript 10 lines |
| Mouse wheel | scroll the transcript 3 lines |
| `Esc` | clear the input and close the command palette |
| `Ctrl+C` | clear the input; with an empty input, cancel the running turn or stop waiting for a shell command |
| `Ctrl+D` | quit, but only when the input is empty |
| `←` `→` `↑` `↓` `Home` `End` | move the cursor, including across wrapped rows |

Mouse tracking is enabled so the wheel scrolls the transcript. Terminals route
click-drag selection to vale while tracking is on; hold `Shift` while dragging
to select text natively (the exact modifier is terminal-dependent).

## Documentation

- [docs/README.md](docs/README.md) — documentation index
- [docs/architecture.md](docs/architecture.md) — how the pieces fit together
- [docs/commands.md](docs/commands.md) — the slash-command palette and commands
- [docs/mentions.md](docs/mentions.md) — the unified `@` palette for files and skills
- [docs/skills.md](docs/skills.md) — skill discovery and `read_skill`
- [docs/shell.md](docs/shell.md) — user-run `!` and `!!` shell commands
- [docs/tools.md](docs/tools.md) — the read, write, edit and bash tools
- [docs/modes.md](docs/modes.md) — plan and build modes
- [docs/configuration.md](docs/configuration.md) — TOML file and environment variables
- [docs/development.md](docs/development.md) — building, testing, layout

## Safety

Build mode executes shell commands as soon as the model asks for them. Run vale
in a directory you are willing to change, and use plan mode when you want
inspection without side effects. Plan mode's `bash` has no shell and runs only
an allowlist of read-only commands; it is a guardrail, not a sandbox.

## Development

```sh
make fmt
make test
```

See [docs/development.md](docs/development.md) for details.
