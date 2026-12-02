# Configuration

vale reads configuration from an optional TOML file and from environment
variables. Both are read once at startup; later changes are ignored.

## Config file

Path:

```
${XDG_CONFIG_HOME:-$HOME/.config}/vale/config.toml
```

On most Linux systems that is `~/.config/vale/config.toml`.

```toml
model = "gpt-4o-mini"
base_url = "https://api.openai.com/v1"
api_key = "sk-..."
max_steps = 500
log_level = "info"
log_file = "~/.local/state/vale/vale.log"
```

All keys are optional. A missing file is normal: vale runs with environment
variables and defaults. vale never creates or rewrites the file, and it does not
look for a project-local config file.

The file may contain an API key in plain text. Restrict it:

```sh
chmod 600 ~/.config/vale/config.toml
```

Using environment variables keeps the secret out of the file entirely.

### File rules

- Only the top-level keys `model`, `base_url`, `api_key`, `max_steps`,
  `log_level`, and `log_file` are allowed. Any other key stops startup with an
  error, which catches typos.
- A file that exists but cannot be parsed stops startup with the path and the
  TOML error.
- Types are handled by V's TOML decoder. There is no additional type-validation
  layer, so use the obvious types: strings for the three string keys, an
  integer for `max_steps`.
- Values are literal. `${VAR}` expansion is not performed inside the file.
- Empty strings count as unset and fall through to environment variables and
  defaults.

## Environment variables

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `VALE_API_KEY` | yes* | — | Bearer token for the API |
| `OPENAI_API_KEY` | fallback | — | Used when `VALE_API_KEY` is unset |
| `VALE_MODEL` | yes | — | Model name sent in each request |
| `VALE_BASE_URL` | no | `https://api.openai.com/v1` | Base URL of the API |
| `VALE_MAX_STEPS` | no | `500` | Maximum model round trips per turn |
| `VALE_LOG_LEVEL` | no | `info` | `off`, `error`, `warn`, `info`, or `debug` |
| `VALE_LOG_FILE` | no | XDG state path | Where the diagnostic log is written |

\* The API key may come from either environment variable or the file's
`api_key`. At least one source must provide it. Local servers often ignore the
key, but vale still requires a placeholder.

An empty environment variable counts as unset.

## Precedence

Each setting is resolved independently:

| Setting | First | Then | Then |
| --- | --- | --- | --- |
| `api_key` | `VALE_API_KEY` | `OPENAI_API_KEY` | file `api_key` |
| `model` | `VALE_MODEL` | file `model` | error |
| `base_url` | `VALE_BASE_URL` | file `base_url` | built-in default |
| `max_steps` | `VALE_MAX_STEPS` | file `max_steps` | `500` |
| `log_level` | `VALE_LOG_LEVEL` | file `log_level` | `info` |
| `log_file` | `VALE_LOG_FILE` | file `log_file` | XDG state path |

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

Or put the same values in `~/.config/vale/config.toml`.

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
vale's read/write/bash loop.

## Logging

vale writes diagnostics to a file because stderr would interfere with the TUI.

Default path:

```
${XDG_STATE_HOME:-$HOME/.local/state}/vale/vale.log
```

On most Linux systems that is `~/.local/state/vale/vale.log`. `VALE_LOG_FILE` or
`log_file` overrides it; a leading `~` is expanded to the home directory.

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

vale never writes the conversation, transcript, or config to disk. They live in
memory and reset when vale exits. Starting vale in a different directory changes
the working directory for relative paths and shell commands, but not any stored
state.

The diagnostic log is the exception: at `debug` level it can contain truncated
previews of prompts, tool arguments, and tool output. Use `VALE_LOG_LEVEL=off`
when that must not be written.
