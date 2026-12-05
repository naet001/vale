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
 build · enter send · ctrl+o newline · tab mode · pgup/pgdn · ctrl+d quit
```

## What it does

- **read** — read a file from disk.
- **write** — create or overwrite a file, creating parent directories.
- **edit** — replace one exact occurrence of a string in an existing file.
- **bash** — run a shell command and return its output.
- **plan mode** — read-only. Only the `read` tool is offered to the model.
- **build mode** — all four tools are available. Commands run without an
  approval prompt.
- **one conversation** — switching modes keeps the transcript and the model
  history.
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

Requirements: V 0.5 or newer with project dependency lock support
(`v install --locked --local`).

```sh
# from the repository root; installs the pinned bobatea checkout into ./bobatea
v install --locked --local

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
`$XDG_CONFIG_HOME/vale/config.toml` (usually `~/.config/vale/config.toml`):

```toml
model = "gpt-4o-mini"
base_url = "https://api.openai.com/v1"
api_key = "sk-..."
max_steps = 500
log_level = "info"
```

All file keys are optional; anything not set in the file falls back to the
environment or a default. Environment variables override the file per field,
except `OPENAI_API_KEY`, which is only a fallback when neither `VALE_API_KEY`
nor the file's `api_key` is set. A missing file is fine. If the file contains an
API key, restrict it with `chmod 600 ~/.config/vale/config.toml`. See
[docs/configuration.md](docs/configuration.md) for the full precedence rules.

## Logging

Logs go to a file because the TUI owns the terminal:

```sh
tail -f "${XDG_STATE_HOME:-$HOME/.local/state}/vale/vale.log"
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

## Keys

| Key | Action |
| --- | --- |
| `Enter` | send the input; while a turn runs, queue it as steering |
| `Ctrl+O` | insert a newline (`Alt+Enter` too, where the terminal reports it) |
| `Tab` | toggle plan/build mode |
| `PgUp` / `PgDn` | scroll the transcript 10 lines |
| Mouse wheel | scroll the transcript 3 lines |
| `Esc` | clear the input |
| `Ctrl+C` | clear the input; with an empty input, cancel the running turn |
| `Ctrl+D` | quit, but only when the input is empty |
| `←` `→` `↑` `↓` `Home` `End` | move the cursor, including across wrapped rows |

Mouse tracking is enabled so the wheel scrolls the transcript. Terminals route
click-drag selection to vale while tracking is on; hold `Shift` while dragging
to select text natively (the exact modifier is terminal-dependent).

## Documentation

- [docs/README.md](docs/README.md) — documentation index
- [docs/architecture.md](docs/architecture.md) — how the pieces fit together
- [docs/tools.md](docs/tools.md) — the read, write, edit and bash tools
- [docs/modes.md](docs/modes.md) — plan and build modes
- [docs/configuration.md](docs/configuration.md) — TOML file and environment variables
- [docs/development.md](docs/development.md) — building, testing, layout

## Safety

Build mode executes shell commands as soon as the model asks for them. Run vale
in a directory you are willing to change, and use plan mode when you want
inspection without side effects.

## Development

```sh
make fmt
make test
```

See [docs/development.md](docs/development.md) for details.
