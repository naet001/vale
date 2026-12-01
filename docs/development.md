# Development

## Prerequisites

- [V](https://vlang.io) 0.5 or newer (developed with 0.5.2).
- The [bobatea](https://git.catkin.dev/tauraamui/bobatea) TUI library.
- A C compiler. V falls back to `cc` if `tcc` is unavailable; the fallback
  warning is harmless.

Install bobatea once:

```sh
v install --git https://git.catkin.dev/tauraamui/bobatea
```

It is installed into `~/.vmodules/bobatea` and shared by other V projects.

## Build and run

```sh
v -o vale .
./vale
```

Or, during development:

```sh
VALE_API_KEY=dummy VALE_MODEL=test v run .
```

Without a real endpoint, the TUI still starts and the first turn shows an error
line when the request fails. Configuration errors are printed before the TUI
starts.

## Tests

```sh
v fmt -w .
v test .
```

The suite is split by component:

| File | Covers |
| --- | --- |
| `config_test.v` | XDG TOML and environment parsing and validation |
| `provider_test.v` | Request encoding, SSE parsing, stream assembly, error decoding |
| `agent_test.v` | Turn loop, tool dispatch, mode gating, events, steering, cancellation |
| `tools_test.v` | read/write/bash behavior, truncation, timeout |
| `ui_test.v` | Input editing and layout, keys, tick/spinner, streaming rendering |
| `main_test.v` | Quit key handling |

Tests use temporary directories and a fake `Chatter`; they do not need network
access or an API key. Config tests pass explicit paths to `load_config_from()` or
set `XDG_CONFIG_HOME` to a temporary directory, so they never read your real
config. `v test .` compiles each test file separately, so the first run can take
a while.

## Manual TUI checks

bobatea initializes a real terminal and queries its size. `script` and other
pseudo-terminal wrappers can be unreliable; a real terminal or `tmux` works:

```sh
tmux new-session -d -s vale-test -x 100 -y 30 \
  'VALE_API_KEY=dummy VALE_MODEL=test ./vale'
tmux capture-pane -p -t vale-test
tmux send-keys -t vale-test Tab
tmux kill-session -t vale-test
```

A small local HTTP server is useful for checking the full loop without spending
tokens. Point `VALE_BASE_URL` at it and return `text/event-stream` events:

```
data: {"choices":[{"index":0,"delta":{"content":"hello "}}]}

data: {"choices":[{"index":0,"delta":{"content":"world"}}]}

data: [DONE]
```

Write and flush each event with a short delay to watch the transcript update
incrementally. To exercise tool calls, stream a `delta.tool_calls` fragment with
`id`, `function.name`, and `function.arguments`, finish with
`finish_reason: "tool_calls"`, then stream a plain message on the next request
after the tool result is sent. A buffered non-SSE JSON response also works
through the fallback path, so an existing mock server can stay as it is.

With the app running in tmux, `send-keys` checks the interaction keys: `Enter`
sends, `C-o` inserts a newline, `PageUp`/`PageDown` scroll, `C-c` clears a draft
or cancels a running turn, and `C-d` quits when the input is empty. `Alt+Enter`
is often indistinguishable from a bare Escape at the terminal level, which is
why `Ctrl+O` is the documented newline key.

To test the config file, put it at `$XDG_CONFIG_HOME/vale/config.toml` and
launch with that `XDG_CONFIG_HOME`:

```sh
mkdir -p /tmp/vale-config/vale
$EDITOR /tmp/vale-config/vale/config.toml
XDG_CONFIG_HOME=/tmp/vale-config ./vale
```

## Project layout

```
.
├── main.v          entry point
├── ui.v            bobatea model and rendering
├── agent.v         conversation loop and modes
├── provider.v      OpenAI-compatible client
├── tools.v         tool implementations and schemas
├── config.v        TOML and environment configuration
├── *_test.v        unit tests
├── docs/           documentation
└── v.mod           module metadata
```

## Style

- `v fmt -w .` before committing.
- Conventional commit messages, one logical change per commit.
- Keep each commit compiling and passing `v test .`.
- Prefer small functions and explicit error strings over abstractions.
- Tool errors are returned as text to the model; programming errors are not
  silently swallowed.

## Adding a tool

1. Implement `tool_<name>` in `tools.v` and return a `ToolResult`.
2. Add `<name>_tool_def()` with its JSON schema.
3. Add it to `all_tool_defs()` and to `execute_tool`'s dispatch.
4. Decide which mode may use it in `tool_defs_for`.
5. Add unit tests for success, failure, and mode gating.
6. Update `docs/tools.md` and `docs/modes.md` if behavior changes.
