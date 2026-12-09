# Architecture

vale is split into small V packages. The root `main` package holds the entry
point and the bobatea-dependent UI; the remaining concerns are sibling packages.
There is no framework beyond bobatea. Conversation state lives in memory for the
lifetime of the process. Vale also saves reasoning-effort changes to its config
file and can write an optional diagnostic log; tools can write wherever the
model asks.

## Components

| Package / file | Responsibility |
| --- | --- |
| `main.v` | Load configuration, create the shared agent, start the TUI; dispatch `vale daemon …` |
| `daemon.v` (root `main`) | Daemon lifecycle: `run`/`start`/`stop`/`status`, token and pid files (see [daemon.md](daemon.md)) |
| `ui.v` (root `main`) | bobatea model: transcript, input editing, spinner, steering, cancellation, color mapping |
| `wire/` | Shared Client API JSON types and event kinds; imports nothing from vale |
| `session/` | Session manager: per-session agent/workspace/config, turn state machine, sequenced event log with replay and long-poll |
| `server/` | HTTP+JSON API over `session/` (see [api.md](api.md)); bearer-token auth |
| `agent/` | Mode-aware conversation loop, tool execution, events, steering |
| `provider/` | OpenAI-compatible streaming HTTP client and wire types |
| `tools/` | `read`, `write`, `edit`, `bash` implementations, schemas, and dispatch |
| `config/` | XDG TOML and environment parsing and validation |
| `logging/` | Thread-safe file logger, levels, path resolution, safe previews |
| `turn/` | Shared turn primitives: `TurnEvent`, `CancelToken`, `SteerQueue` |
| `render/` | Markdown-to-styled-runs renderer, independent of bobatea |
| `commands/` | Slash-command registry, fuzzy matcher, and `/init` prompt |
| `shell/` | User-run `!` / `!!` command execution, timeout, stdin isolation, output cap |
| `files/` | Git-aware project file discovery and safe relative-path resolution for `@` mentions |
| `*_test.v` | Unit tests, colocated with the package they cover |

## Startup

```
main
 ├─ load_config()            XDG TOML + env → Config
 ├─ new_logger(...)          Config → Logger (file or no-op)
 ├─ new_agent(cfg)           Config → Agent (owns history)
 ├─ App{ cfg, state, ... }   TUI model
 └─ bobatea.new_program(...) enter alternate screen and run
```

`load_config()` reads the optional `$XDG_CONFIG_HOME/vale/config.toml` first,
then applies environment variables field by field, then defaults. A missing file
is not an error. See [configuration.md](configuration.md) for the precedence
table.

`AgentState` is a heap-allocated wrapper around the mutable `Agent`. The
TUI and the background turn command share it, so the message history survives
across turns and across mode switches.

## One turn

The TUI never performs HTTP work on its update thread.

1. The user presses `Enter`. `App.submit()` appends a `user` line to the visual
   transcript, clears the input, sets `busy = true`, and returns
   `bobatea.batch(turn_cmd, tick_cmd)`.
2. bobatea runs the turn command on a background thread. It captures a mutable
   pointer to `AgentState`, the input text, and the mode at submission time.
3. At startup, `agent.new_agent()` reads the root `AGENTS.md` from the current
   working directory once. Missing files are ignored; read failures are logged
   as warnings without stopping the TUI.
4. `Agent.run_turn_with_refs(input, mode, skills, files)`:
   - resets the cancellation flag and writes the mode-specific system prompt,
     plus the loaded project instructions when present, into `messages[0]`
     (creating it on the first turn),
   - appends the user message,
   - preloads each resolved `@file` as a synthetic `read` tool call/result and
     each selected `@skill` as a synthetic `read_skill` call/result,
   - loops up to `VALE_MAX_STEPS` times:
     - returns early if the turn was cancelled,
     - drains the steering queue into `messages` as `user` messages,
     - emits `thinking` and calls
       `Provider.chat(messages, tool_defs_for(mode), events, &cancel)`,
     - the provider streams reasoning and text deltas and assembles the assistant
       reply,
     - appends the reply to the history,
     - if there are no tool calls, returns the assistant text (or continues if a
       steer arrived after the model finished),
     - otherwise emits `tool_start`, executes each call, emits `tool_result`,
       and appends a `tool` message containing the result and the matching
       `tool_call_id`.
5. Events are pushed into a bounded channel. A tick fires every 80 ms while
   busy; `App.handle_tick()` advances the spinner, drains the channel, and
   re-arms itself. `App.handle_reply()` drains once more before rendering any
   fallback data.
6. When the turn command finishes it returns an `AgentReplyMsg`. bobatea
   delivers it to `App.update`; `handle_reply()` clears `busy` and appends the
   final text, tool steps, or error only if the stream did not already render
   them.

Only one turn can run at a time, but the TUI stays interactive. Editing,
scrolling, mode toggling, and `Enter` remain live while `busy` is true:

- `Enter` with normal text pushes onto the `SteerQueue` and renders the message
  immediately. The running loop drains the queue before its next model request.
- `Enter` with `!cmd` or `!!cmd` starts a user shell command instead, even while
  a turn is running.
- `Ctrl+C` with an empty input sets the shared `CancelToken`.
- `Tab` changes the mode for the next turn only.
- `/effort` (or the command palette) selects a reasoning effort supported by the
  current model. The shared selection is read when each model request starts, so
  a change during a turn applies to its next request. Vale saves the selection in
  the config file.

Cancellation is cooperative. The turn checks the token between stream chunks,
before requests, and before and after each tool. A tool that is already running
is allowed to finish; `bash` is still capped at 30 seconds. Cancelling produces
the `cancelled` result, which the UI renders as `turn cancelled`.

## User shell commands

`!cmd` and `!!cmd` are handled by the UI, not by the model's tool loop. The input
prefix is parsed in `App.submit()`; the command runs on a background bobatea
command via `shell.run()` so `App.update` never blocks. The UI appends a
`.shell` header and, when the result arrives, `.shell_output` plus any
failure/timeout note.

- `!` calls `Agent.add_shell_context()`, which pushes a formatted `user` message
  onto a mutex-backed context queue. `run_turn` drains that queue after the
  system prompt and before the turn's own user message. If the shell finishes
  during a running turn, the output is therefore included in the next turn.
- `!!` never calls `add_shell_context()`, so its output stays out of
  `Agent.messages`.
- `shell/` runs `sh -c` with stdin from `/dev/null` and a two-minute
  `timeout`/`gtimeout` when available. Only one user shell command runs at a
  time.
- A shell command and an agent turn may run concurrently. They share the tick
  chain: a tick is active while either `busy` or `shell_running`.
- `Ctrl+C` stops waiting for an idle shell command; the child may continue and
  its result is discarded by an id check.

## Two kinds of history

- **Agent history** (`Agent.messages`) is what the model sees. It includes the
  system prompt (including startup-loaded `AGENTS.md` guidance when present),
  user messages, assistant tool calls, and tool results. It is sent in full on
  every request, because the API is stateless. `!` shell output is queued and
  appended as a `user` message at the start of the next turn; `!!` output never
  enters it.
- **UI transcript** (`App.transcript`) is what the user sees. It stores typed
  lines (`LineKind`) and is wrapped to the terminal width at draw time.

They intentionally differ: the model needs structured tool calls, while the
transcript only needs readable text.

`/new` calls `Agent.clear_history()` and clears `App.transcript`. The other
command, `/init`, starts a normal turn with a long fixed prompt; it does not
write files itself.

## Commands

The command registry lives in the leaf `commands/` package: `Command` metadata,
`fuzzy_score()`, `filter()`, and `init_prompt()`. The UI owns all command state
and execution.

- Typing `/` as the first input character opens the palette. The query is the
  text after the slash and is fuzzy-filtered across names and keywords.
- While the palette is open, `Up`/`Down` move the highlight, `Tab` completes the
  selected command, and `Enter` runs it through `submit()`. A bare `/` plus
  `Enter` completes instead of running so history cannot be cleared by accident.
- The palette is drawn as an overlay over the last transcript rows, just above
  the input separator. While it is open, transcript clicks and hovers are
  suppressed; wheel scrolling still works.
- `/help` only appends transcript info and is allowed while a turn runs.
  `/new` is refused while a turn or user shell command is running; `/init` is
  refused while a turn is running.
- Input starting with `!` is a user shell command, not a slash command. The `@`
  mention palette is suppressed for that input. See [shell.md](shell.md).
- Typing `@` opens the combined file/skill mention palette. The `files/` package
  builds the index in a background command and resolves relative paths below
  the startup directory. On submit, the UI passes resolved files and selected
  skills to the agent, which preloads each as a synthetic `read` or `read_skill`
  tool call before the first request. See [mentions.md](mentions.md) and
  [skills.md](skills.md).
- `/init` dispatches a turn with `App.turn_mode = .build` even from plan mode,
  while `App.mode` (the header) stays unchanged. The status line shows
  `turn_mode` while busy. The transcript shows a compact `/init` line and the
  model receives the full prompt.

See [commands.md](commands.md) for the user-facing behavior.

## Rendering

`App.view` draws:

- a header with the product name, the current mode, and the model,
- horizontal rules,
- a wrapped transcript window that follows the bottom unless scrolled,
- an input box that wraps, grows to 8 rows on tall terminals, and scrolls
  internally after that,
- a fuzzy command palette overlay while the input starts with `/`,
- a status line with a spinner and the current activity while a turn runs, or
  the key help when idle.

Plain transcript lines are wrapped by rune count, not by word, which keeps
wrapping predictable for code and tool output; markdown bodies are wrapped by
display columns and break on word boundaries. Scrolling up freezes the viewport;
scrolling back to the bottom re-enables auto-follow. `PgUp`/`PgDn` move ten lines
and the mouse wheel moves three; both share `scroll_lines`. The cursor is
positioned after all other drawing because bobatea flushes it without converting
grid coordinates.

Markdown tables are laid out to fit the body width. Column widths start from the
widest rendered cell; when the table is too wide, the space above a minimum
content width of eight columns is shared in proportion to each column's surplus,
so short columns are not starved by a long one. Rows use box-drawing separators
(`│`) with a `─┼─` rule under the header; markdown alignment markers are not
printed, though left/center/right alignment still pads cell content. When even
the minimum columns cannot fit, the table falls back to stacked bold
`Label: value` records. Width is measured in display columns (East Asian wide
characters and emoji count as two), matching bobatea's grid, so CJK cells stay
aligned.

Streaming text is appended to one assistant line until `text_end`; tool calls
start a new line. Tool headers render a status icon followed by a capitalized
label and the primary argument in parentheses — `□ Read (main.v)` while running,
`✓ Read (main.v)` on success, or `✗ Bash (false)` on failure — with the summary
capped at 60 runes. A tool result is considered failed when it starts with
`error:` or `exit code `, including nonzero bash exits. **Tool output is
collapsed by default.** Hovering a tool header highlights it; clicking the
header toggles expansion, showing the complete wrapped output for that call
(capped at 2000 wrapped output rows, with an overflow marker). The output
remains collapsed for all other tool calls. If a server returns a buffered response,
`AgentReplyMsg` supplies the fallback text and steps, and the UI skips anything
that already arrived as an event.

Reasoning is shown as a per-request block. `thinking` opens a muted header with the
status-bar's sand spinner in front (`⠁ Thinking…`, advancing every 80 ms tick);
`reasoning_delta` streams a dim `│ ` body under it, capped to the last six
wrapped lines. The first text delta, tool call, or `text_end` closes the block:
the body is removed and the header becomes a static `◦ Thought for 12s` (or
`<1s`, `1m 03s`, `1h 02m`). The spinner is a render-time prefix keyed on
`think_line`, so the transcript keeps the plain `Thinking…` text. The duration is
the token span between the first and last reasoning delta; requests without
reasoning, and buffered responses, use the wall-clock time since `thinking`
instead. A provider retry re-emits `thinking` but leaves the open block (and its
timer) alone.
Cancelling freezes the duration and then appends `turn cancelled`. Reasoning is
display-only: it never enters `Agent.messages`, is never sent back to the
provider, and is never logged.

## HTTP layer

`Provider.chat` builds a JSON request with `model`, `messages`, the current
`reasoning_effort`, `stream: true`, and the mode's `tools`, and POSTs it to
`${base_url}/chat/completions`. It reads the current effort at the start of each
request. The response is consumed through `http.Request.on_progress_body`, which
receives SSE chunks as they arrive:

- `delta.content` is emitted immediately as `text_delta`,
- `delta.reasoning_content` (or `delta.reasoning`, preferring the former) is
  emitted as `reasoning_delta`; the UI shows it and discards it,
- `delta.tool_calls` fragments are accumulated by index until the stream ends,
- `[DONE]` (or the end of the body) finishes the reply.

The SSE parser handles split chunks, CRLF, comments, multiple `data:` lines, and
a final unterminated event. If the body contains no SSE events at all, the
provider decodes it as a normal chat completion, emits any reasoning first, and
then emits one `text_delta` with the full content, so servers that ignore
`stream: true` still work. Non-200
responses become an error string that includes the API's error message when one
is present. Responses with status 429 or 503 are retried up to four times, with
1, 2, 4, then 8 seconds of exponential backoff (capped at 30 seconds). A numeric
`Retry-After` value overrides the delay and is capped at 30 seconds. The wait is
cancel-aware, and the TUI shows the retry status. HTTP-date `Retry-After` values
are not parsed and use exponential backoff instead.

Each retry creates a fresh request and stream state. Vale retries only an HTTP
429 or 503 response, before any SSE body is consumed. It does not replay a
network failure or a stream that fails after it starts, because the provider may
already have accepted the request and returned tool calls.

The client disables HTTP/2 and connection reuse for the streaming request,
allows a two-minute read timeout, and caps copied progress at 1 MiB.

## Logging

`logging/log.v` wraps V's `log.ThreadSafeLog` in a small `Logger` value. A zero-value
`Logger` is a no-op, so tests and callers that do not configure logging need no
checks. `new_logger` resolves the path, creates the parent directory, pre-creates
the file with `0600` permissions, and flushes every line so the final events
survive a panic or `exit(0)`.

Logging is needed on both threads: the TUI reports submissions, ticks, and
replies, while the background turn reports requests, stream events, and tools.
`ThreadSafeLog` serializes the writes. The TUI never logs to stderr because
bobatea is using the terminal in the alternate screen.

Default level is `info`; `debug` adds per-event SSE summaries and truncated,
single-line previews of prompts, tool arguments, and results. The API key and
Authorization header are never written. If the file cannot be opened, logging
disables itself and the turn continues.

## Limits and failure handling

- Tool output is capped at 64 KiB with a truncation marker. When expanded, tool
  output is capped at 2000 wrapped rows with an overflow marker.
- `bash` commands time out after 30 seconds when a `timeout` (or `gtimeout`)
  binary is available.
- User-run `!` / `!!` commands time out after 120 seconds when a `timeout` (or
  `gtimeout`) binary is available, and their output is capped at 64 KiB.
- A turn stops with an error after `VALE_MAX_STEPS` model round trips (default
  500).
- Tool errors are returned to the model as normal tool result text, so the model
  can react to them instead of the process crashing.
- Network and API errors abort the turn and appear as an error line.
- The event channel holds 256 events; the UI drains it on every tick and again
  when the turn finishes.
- Cancellation returns a `cancelled` result instead of an error line.
- A logging failure only disables the logger; it never aborts a turn. A tick
  delayed by more than one second is logged as a warning.

## Events, steering, and cancellation

Three small shared primitives connect the background turn to the UI:

| Primitive | Direction | Behavior |
| --- | --- | --- |
| `TurnEvent` channel | agent → UI | streaming text and reasoning, tool start/result, thinking; drained by ticks |
| `SteerQueue` | UI → agent | mutex-protected list drained before each request |
| `CancelToken` | UI → agent/provider | mutex flag read by both sides; never consumed |

`Agent` uses a second `SteerQueue` for `!` shell context. It is drained at the
start of a turn rather than before every request.

`CancelToken` is a flag rather than a channel so reading it does not consume the
signal and both the turn loop and the SSE callback can observe it. The
`SteerQueue` is checked before every model request and again after a reply with
no tool calls, so a message typed just as the model finishes triggers one more
request instead of being lost.
