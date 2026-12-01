# vale

A tiny interactive coding agent in [V](https://vlang.io). It talks to any
OpenAI-compatible chat completions API and can read files, write files, and run
shell commands — all from a small terminal UI.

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
 build · enter send · tab mode · pgup/pgdn scroll · ctrl+c quit
```

## What it does

- **read** — read a file from disk.
- **write** — create or overwrite a file, creating parent directories.
- **bash** — run a shell command and return its output.
- **plan mode** — read-only. Only the `read` tool is offered to the model.
- **build mode** — all three tools are available. Commands run without an
  approval prompt.
- **one conversation** — switching modes keeps the transcript and the model
  history.
- **no streaming** — responses arrive complete; a turn may make several
  requests when tools are used.

## Quick start

Requirements: V 0.5 or newer, plus the `bobatea` TUI library.

```sh
v install --git https://git.catkin.dev/tauraamui/bobatea

# from the repository root
export VALE_API_KEY=sk-...
export VALE_MODEL=gpt-4o-mini

v -o vale .
./vale
```

`VALE_API_KEY` falls back to `OPENAI_API_KEY`. Point `VALE_BASE_URL` at any
OpenAI-compatible server; the default is `https://api.openai.com/v1`.

## Configuration

Instead of environment variables, put values in
`$XDG_CONFIG_HOME/vale/config.toml` (usually `~/.config/vale/config.toml`):

```toml
model = "gpt-4o-mini"
base_url = "https://api.openai.com/v1"
api_key = "sk-..."
max_steps = 500
```

All file keys are optional; anything not set in the file falls back to the
environment or a default. Environment variables override the file per field, and
a missing file is fine. If the file contains an API key, restrict it with
`chmod 600 ~/.config/vale/config.toml`. See
[docs/configuration.md](docs/configuration.md) for the full precedence rules.

## Keys

| Key | Action |
| --- | --- |
| `Enter` | send the current input |
| `Tab` | toggle plan/build mode |
| `PgUp` / `PgDn` | scroll the transcript |
| `Esc` | clear the input |
| `Ctrl+C` | quit |

## Documentation

- [docs/README.md](docs/README.md) — documentation index
- [docs/architecture.md](docs/architecture.md) — how the pieces fit together
- [docs/tools.md](docs/tools.md) — the read, write and bash tools
- [docs/modes.md](docs/modes.md) — plan and build modes
- [docs/configuration.md](docs/configuration.md) — TOML file and environment variables
- [docs/development.md](docs/development.md) — building, testing, layout

## Safety

Build mode executes shell commands as soon as the model asks for them. Run vale
in a directory you are willing to change, and use plan mode when you want
inspection without side effects.

## Development

```sh
v fmt -w .
v test .
```

See [docs/development.md](docs/development.md) for details.
