# Architecture

vale is a single V module (`main`) split into a few small files. There is no
framework beyond bobatea, and no persistence: the conversation lives in memory
for the lifetime of the process.

## Components

| File | Responsibility |
| --- | --- |
| `main.v` | Load configuration, create the shared agent, start the TUI |
| `ui.v` | bobatea model: transcript, input editing, status bar, dispatching turns |
| `agent.v` | Mode-aware conversation loop and tool execution |
| `provider.v` | OpenAI-compatible HTTP client and wire types |
| `tools.v` | `read`, `write`, `bash` implementations, schemas, and dispatch |
| `config.v` | XDG TOML and environment parsing and validation |
| `*_test.v` | Unit tests for each component |

## Startup

```
main
 ├─ load_config()            XDG TOML + env → Config
 ├─ new_agent(cfg)           Config → Agent (owns history)
 ├─ App{ cfg, state, ... }   TUI model
 └─ bobatea.new_program(...) enter alternate screen and run
```

`load_config()` reads the optional `$XDG_CONFIG_HOME/vale/config.toml` first,
then applies environment variables field by field, then defaults. A missing file
is not an error. See [configuration.md](configuration.md) for the precedence
table.

`AgentState` is a small heap-allocated wrapper around the mutable `Agent`. The
TUI and the background turn command share it, so the message history survives
across turns and across mode switches.

## One turn

The TUI never performs HTTP work on its update thread.

1. The user presses `Enter`. `App.submit()` appends a `user` line to the visual
   transcript, clears the input, sets `busy = true`, and returns a
   `bobatea.cmd_fn(...)` command.
2. bobatea runs that command on a background thread. It captures a mutable
   pointer to `AgentState`, the input text, and the mode at submission time.
3. `Agent.run_turn(input, mode)`:
   - writes the mode-specific system prompt into `messages[0]` (creating it on
     the first turn),
   - appends the user message,
   - loops up to `VALE_MAX_STEPS` times:
     - calls `Provider.chat(messages, tool_defs_for(mode))`,
     - appends the assistant reply to the history,
     - if there are no tool calls, returns the assistant text,
     - otherwise executes each call and appends a `tool` message containing the
       result and the matching `tool_call_id`.
4. The command returns an `AgentReplyMsg`. bobatea delivers it to `App.update`.
5. `App.handle_reply()` clears `busy`, appends the tool steps and the final
   assistant text (or the error) to the transcript, and resets scrolling.

Only one turn can run at a time: while `busy` is true, `Enter` and editing keys
are ignored. Mode toggling still works, but it only affects the next turn.

## Two kinds of history

- **Agent history** (`Agent.messages`) is what the model sees. It includes the
  system prompt, user messages, assistant tool calls, and tool results. It is
  sent in full on every request, because the API is stateless.
- **UI transcript** (`App.transcript`) is what the user sees. It stores typed
  lines (`LineKind`) and is wrapped to the terminal width at draw time.

They intentionally differ: the model needs structured tool calls, while the
transcript only needs readable text.

## Rendering

`App.view` draws:

- a header with the product name, the current mode, and the model,
- horizontal rules,
- a wrapped transcript window that follows the bottom unless scrolled,
- an input line with a visible cursor,
- a status/help line.

The transcript is wrapped by rune count, not by word, which keeps the
implementation tiny and predictable for code output.

## HTTP layer

`Provider.chat` builds a JSON request with `model`, `messages`, and the mode's
`tools`, POSTs it to `${base_url}/chat/completions`, and decodes the first
choice. Non-200 responses are turned into an error string that includes the
API's error message when one is present. Responses are not streamed.

## Limits and failure handling

- Tool output is capped at 64 KiB with a truncation marker.
- `bash` commands time out after 30 seconds when a `timeout` (or `gtimeout`)
  binary is available.
- A turn stops with an error after `VALE_MAX_STEPS` model round trips (default
  500).
- Tool errors are returned to the model as normal tool result text, so the model
  can react to them instead of the process crashing.
- Network and API errors abort the turn and appear as an error line.

## Why no streaming?

Streaming would complicate the provider, the message assembly, and the TUI for
little benefit at this size. Each turn is a request followed by a response, and
the status line shows `working…` while it runs.
