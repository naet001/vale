# Configuration

vale reads configuration from an optional TOML file and from environment
variables. Both are read at startup. Most changes require a restart; reasoning
effort can also be cycled during a run.

## Config file

Path:

```
$XDG_CONFIG_HOME/vale/config.toml when set; otherwise `%APPDATA%\\vale\\config.toml` on Windows, or `$HOME/.config/vale/config.toml` elsewhere
```

On most Linux systems that is `~/.config/vale/config.toml`. On Windows, the fallback is `%APPDATA%\\vale\\config.toml` (typically under `C:\\Users\\<user>\\AppData\\Roaming`). An explicit `XDG_CONFIG_HOME` takes precedence on all platforms. If `APPDATA` is unavailable on Windows, config discovery returns no path rather than using the Unix-style fallback.

```toml
model = "gpt-4o-mini"
base_url = "https://api.openai.com/v1"
api_key = "sk-..."
max_steps = 500
log_level = "info"
log_file = "~/.local/state/vale/vale.log"
reasoning_effort = "medium"
reasoning_effort_levels = ["low", "medium", "high"]
```

All keys are optional. A missing file is normal: vale runs with environment
variables and defaults. On Windows, `%APPDATA%` must be available unless
`XDG_CONFIG_HOME` is explicitly set. Vale creates or updates the config file when the user
cycles reasoning effort with Alt+Tab; other settings are left unchanged. It does
not look for a project-local config file.

Cycling writes the config with mode `0600`, including when the file is
created. The file may contain an API key in plain text. Restrict it:

```sh
chmod 600 ~/.config/vale/config.toml
```

Using environment variables keeps the secret out of the file entirely.

### File rules

- Only the top-level keys `model`, `base_url`, `api_key`, `max_steps`,
  `log_level`, `log_file`, `reasoning_effort`, `reasoning_effort_levels`, and
  the internal `reasoning_effort_override` marker are allowed. Any other key
  stops startup with an error, which catches typos.
- A file that exists but cannot be parsed stops startup with the path and the
  TOML error.
- Types are handled by V's TOML decoder. Use strings for `model`, `base_url`,
  `api_key`, `log_level`, `log_file`, and `reasoning_effort`; use integers for
  `max_steps`, a list of strings for `reasoning_effort_levels`, and a boolean
  for the internal `reasoning_effort_override` marker.
- Values are literal. `${VAR}` expansion is not performed inside the file.
- Empty strings count as unset and fall through to environment variables and
  defaults.

## Environment variables

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `VALE_API_KEY` | yes* | — | Bearer token for the API |
| `OPENAI_API_KEY` | fallback | — | Used only when neither `VALE_API_KEY` nor the file's `api_key` is set |
| `VALE_MODEL` | yes | — | Model name sent in each request |
| `VALE_BASE_URL` | no | `https://api.openai.com/v1` | Base URL of the API |
| `VALE_MAX_STEPS` | no | `500` | Maximum model round trips per turn |
| `VALE_REASONING_EFFORT` | no | `medium` | Initial reasoning effort, unless an interactive override was saved |
| `VALE_LOG_LEVEL` | no | `info` | `off`, `error`, `warn`, `info`, or `debug` |
| `VALE_LOG_FILE` | no | XDG state path | Where the diagnostic log is written |

\* The API key may come from `VALE_API_KEY`, the file's `api_key`, or
`OPENAI_API_KEY`, in that order. At least one source must provide it. Local
servers often ignore the key, but vale still requires a placeholder.

An empty environment variable counts as unset.

## Precedence

Each setting is resolved independently. Effort cycles with Alt+Tab (the key modifier preserved by the current TUI dependency); the selection appears in the header and applies to the next model request. After a cycle, Vale saves the selected value and an override marker to the config file, which makes that saved selection win over `VALE_REASONING_EFFORT` on later launches. If the saved/current value is absent from `reasoning_effort_levels`, Vale uses the first normalized level and reports a warning.

| Setting | First | Then | Then |
| --- | --- | --- | --- |
| `api_key` | `VALE_API_KEY` | file `api_key` | `OPENAI_API_KEY` |
| `model` | `VALE_MODEL` | file `model` | error |
| `base_url` | `VALE_BASE_URL` | file `base_url` | built-in default |
| `max_steps` | `VALE_MAX_STEPS` | file `max_steps` | `500` |
| `log_level` | `VALE_LOG_LEVEL` | file `log_level` | `info` |
| `log_file` | `VALE_LOG_FILE` | file `log_file` | platform state path (XDG, Windows LocalAppData, or home fallback) |
| `reasoning_effort` | saved interactive override | `VALE_REASONING_EFFORT` | file value, then `medium` |

`reasoning_effort_levels` defaults to `["low", "medium", "high"]`. Entries are trimmed and blank or duplicate values are removed while preserving order. If the resulting list is empty, startup fails.

`OPENAI_API_KEY` is deliberately the last source for `api_key`: many tools
export it for other providers, and an explicit `api_key` in the config file
should not be silently replaced by that global value. Use `VALE_API_KEY` for a
one-off override.

So the file can hold your usual defaults while a single run overrides them:

```sh
VALE_MODEL=gpt-4o ./vale
```

## Validation

Startup fails with a one-line error and exit code 1 when:

- no API key is available from the environment or the file,
- no model is available from the environment or the file,
- an unknown key appears in the config file,
- the config file is malformed,
- `VALE_MAX_STEPS` is not a number,
- the resolved `max_steps` is less than 1,
- the resolved log level is not one of `off`, `error`, `warn`, `info`, or
  `debug`.

Trailing slashes are stripped from `base_url`.

## OpenAI

Using environment variables:

```sh
export VALE_API_KEY=sk-...
export VALE_MODEL=gpt-4o-mini
./vale
```

Or put the same values in the platform config file path described above.

## Other OpenAI-compatible servers

Point `base_url` (or `VALE_BASE_URL`) at the server's `/v1` root. The endpoint
vale calls is `${base_url}/chat/completions`.

```sh
export VALE_BASE_URL=http://localhost:11434/v1
export VALE_API_KEY=local
export VALE_MODEL=qwen2.5-coder
./vale
```

The server must support:

- `POST /chat/completions`,
- the `tools` / `tool_calls` fields,
- `role: "tool"` messages with `tool_call_id`.

A server that ignores tools may still answer plain questions, but it cannot use
vale's read/write/edit/bash loop.

## Logging

vale writes diagnostics to a file because stderr would interfere with the TUI.

Default path: `$XDG_STATE_HOME/vale/vale.log` when set; otherwise `%LOCALAPPDATA%\\vale\\vale.log` on Windows or `$HOME/.local/state/vale/vale.log` elsewhere. `VALE_LOG_FILE` or `log_file` overrides it; a leading `~` is expanded to the home directory.

```toml
log_level = "debug"
log_file = "~/logs/vale.log"
```

Levels:

| Level | Records |
| --- | --- |
| `off` | Nothing; no file is created |
| `error` | Turn failures, request errors, and decode errors |
| `warn` | Tool errors, malformed stream events, delayed UI ticks |
| `info` | Startup, turn/request/tool lifecycle, durations, stream summaries |
| `debug` | Per-event SSE details and short previews of prompts, tool arguments, and results |

`info` is the default. `debug` previews are escaped to one line and truncated;
the API key and Authorization header are never logged. The log directory and
file are restricted to `0700` and `0600`. If the file cannot be opened, vale
prints one warning and continues without logging.

Configuration errors happen before the logger is configured, so they are printed
to stderr without being logged.

Logs are appended across runs. Delete the file to start fresh:

```sh
rm "${XDG_STATE_HOME:-$HOME/.local/state}/vale/vale.log"
```

## `VALE_MAX_STEPS`

One step is one request to the model. A step that requests tools is followed by
another step that sends the results back. The limit prevents runaway loops.

- The default is `500`.
- Lower it for cost control, for example `VALE_MAX_STEPS=20` or
  `max_steps = 20` in the file.
- When the limit is reached, the turn ends with `stopped after N steps` and any
  completed tool steps are still shown.

## Conversation state

vale never writes the conversation or transcript to disk. They live in memory
and reset when vale exits. Starting vale in a different directory changes
the working directory for relative paths and shell commands, but not any stored
state.

The diagnostic log is the exception: at `debug` level it can contain truncated
previews of prompts, tool arguments, and tool output. Use `VALE_LOG_LEVEL=off`
when that must not be written.
