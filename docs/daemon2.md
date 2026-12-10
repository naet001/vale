# Daemon v2 (personal assistant)

`daemon/` is the layered daemon, replacing the coding-agent runtime that
previously lived in `server/` + `session/` + the root `agent/` package (all
deleted in the cleanup; see git history).

## Product

Single-user personal assistant on an always-on host, run as a
`systemd --user` service. Not a coding agent: no workspaces, modes, or
`@file` mentions. Frontends (TUI first; web and Telegram later) are thin
API clients — they never touch the database.

## Layers (one-way imports, bottom-up)

| Package | Responsibility |
| --- | --- |
| `daemon/store` | The only SQLite layer. One connection behind a mutex, WAL, `BEGIN IMMEDIATE` write transactions, parameterized queries, `PRAGMA user_version` migrations. Tables: conversations, messages, facts, schedules, runs, events. |
| `daemon/scheduler` | Pure cron engine: 5-field expressions (`*`, lists, ranges, steps), Vixie dom/dow OR semantics, next-fire search. No state, no threads. |
| `daemon/agent` | Executes one run (chat message, cron firing, or background job) as an agent turn: context = problem-solving-protocol system prompt + explicit facts + conversation history. Tools: `read`, `write`, `bash`, `fetch`, schedule management, fact memory. |
| `daemon/queue` | Worker pool (default 2). Polls the store, claims runs atomically, executes them concurrently across conversations. |
| `daemon/api` | HTTP/JSON on loopback with bearer-token auth. The only frontend surface. |
| `daemon/main.v` | Supervisor: state dir, token file (0600), config (lenient — the daemon starts without provider credentials; runs then fail clearly), 1s tick loop, graceful shutdown via `/v1/admin/shutdown`. |

## Policies

- **Missed cron runs: skip.** Next fire is always computed from *now*, so
  fire times that passed while the host was off are never made up.
- **Approvals:** `write` and `bash` calls park the run in
  `awaiting_approval` (pending call persisted). Approve/reject via
  `POST /v1/runs/:id/approve`. Unanswered approvals time out
  (`approval_timeout`, default 24h) and the call is dropped.
- **Recovery:** runs left `running` by a killed process return to `queued`
  at startup; queued runs survive restarts in SQLite.
- **Memory:** conversation history plus an explicit, editable facts table.
  No auto-extraction, no embeddings in v1.
- **Reasoning** from the provider is never persisted (events record an
  empty text for `reasoning_delta`).

## API (v1)

All endpoints except `GET /healthz` require `Authorization: Bearer <token>`.

```
GET  /healthz
POST /v1/conversations                              {title, cwd?} -> Conversation
GET  /v1/conversations
GET  /v1/conversations/:id/messages
POST /v1/conversations/:id/messages                 {text} -> 202 {run_id}
POST /v1/runs                                       {prompt, conversation_id?, title?, cwd?} -> 202
GET  /v1/runs | /v1/runs/:id
POST /v1/runs/:id/approve                           {approved} 
POST /v1/runs/:id/steer                             {text} -> 202 (409 unless running)
POST /v1/runs/:id/cancel
GET  /v1/schedules
POST /v1/schedules                                  {name, cron, prompt, conversation_id?}
DELETE /v1/schedules/:id
GET  /v1/facts
POST /v1/facts                                      {key, value}
DELETE /v1/facts/:key
GET  /v1/events?after=<seq>&limit=<n>               -> {events, head_seq}
GET  /v1/admin/doctor                           -> DoctorResp (counts, db, provider; no secrets)
POST /v1/admin/shutdown
```

## Build and run

```sh
# One-time per V install (no sudo / system sqlite package needed):
v vlib/db/sqlite/install_thirdparty_sqlite.vsh

v -o vale-daemon ./daemon
VALE_API_KEY=… VALE_MODEL=… ./vale-daemon   # or rely on ~/.config/vale/config.toml
```

State lives in `$XDG_STATE_HOME/vale/` (`vale.db`, `token`); override the DB
with `VALE_DB`, the listen address with `VALE_DAEMON_ADDR` (default
`127.0.0.1:8765`), worker count with `VALE_WORKERS`.

## TUI client (`tui/`)

`vale-tui` is a thin bobatea client — it owns no agent state and never
spawns or stops the daemon (systemd owns the lifecycle; the daemon runs
24/7 with or without frontends). Layout:

| Package | Responsibility |
| --- | --- |
| `tui/client` | Discovery (`VALE_DAEMON_ADDR`, `VALE_DAEMON_TOKEN`, token file), typed HTTP calls (including `steer()` and `cancel()`), long-poll `events()`, error sanitizing/explanation helpers. No bobatea — unit-tested directly. |
| `tui/state` | Pure reducer: daemon events → conversations/blocks/runs/approvals view model, including rich tool blocks (paired `tool_start`/`tool_result`, persisted `tool_calls` on resume), collapsed `Thought for …` blocks for reasoning turns, and steer echo de-duplication. No bobatea. |
| `tui/palette` | Fuzzy matching engine: the slash-command registry (including `/cancel`) and subsequence filtering/ranking for commands and `/resume` conversations. No bobatea. |
| `tui/composer` | Pure multi-line composer layout: hard-wrapped rows, explicit newlines, cursor row/column, vertical cursor motion. No bobatea. |
| `tui/main.v`, `tui/view.v` | bobatea shell rebuilt around the old in-process TUI's interaction model: model/effort header, always-on footer status line with an 80 ms spinner tick while a run is live, multi-line composer (`Shift+Enter` newline, arrows move the cursor), tool blocks with status icons and click-to-expand output, steering (Enter while a run streams queues text into it via `POST /v1/runs/:id/steer`), command-driven navigation (`/new`, `/resume`, `/doctor`, `/schedules`, `/facts`, `/cancel`, `/help`, `/quit`) via a bottom palette, full-width transcript (raw while streaming, markdown via `render/` when complete), inline y/n approval banner, read-only schedules/facts views, disconnected banner with poller-thread retry. |

Live updates come from a dedicated poller thread pushing messages into the
bobatea program queue (a cmd-chain poller was tried and intermittently
stalled: a bare `CmdFn` returned from `update` runs synchronously on the
update thread; even batched delivery proved fragile over long polls).

Navigation is command-driven (Claude Code-style), not a sidebar: the header is
a connection dot + `vale` + model/effort, every launch starts a fresh conversation (the
empty transcript shows a one-line `new message` hint until the first message),
and slash commands in the input drive everything else. Typing `/` opens a
fuzzy command palette over the bottom rows (type to filter by name, keywords,
or summary; `Tab` completes the highlighted command, `Enter` runs it, `Esc`
clears the input; a bare `/` + `Enter` only completes). `/resume` opens the
same palette in resume mode: the composer becomes the search box (an optional
`/resume <text>` argument prefills it), fuzzy-matching conversation titles and
cwds (score first, then newest), scoped to conversations started in the TUI's
current directory — `Tab` toggles to all conversations. Conversations record
their creating frontend's cwd (`conversations.cwd`, schema v2). `/doctor`
renders the daemon's `GET /v1/admin/doctor` report (database, counts, provider
— never the key); when the daemon is unreachable it shows the humanized cause
plus the raw error as wrapped detail lines.

Connection loss is shown as a single status row above the composer separator
(`⚠ daemon offline (<addr>) — connection refused · retrying`), never as raw
multi-line transport text; the poller reports the first failure of an outage
with its cause, and a reconnect flashes `✓ reconnected` for a few seconds.
Enter while offline sends nothing and keeps the draft verbatim. Request
failures inside a conversation (failed send/approve/load, unknown commands)
become transient warn-colored transcript notes instead of the status row —
a failed send restores the draft and drops its optimistic echo — while a
failed first send (no conversation yet) uses the status row. Notes drop on
conversation switch, `/new`, and successful resync. All dynamic single-row
text (status, approvals, schedules, facts, palette rows) is sanitized to one
line before drawing, since raw control characters would corrupt the frame.

Keys: while a palette is open, `↑`/`↓` select, `PgUp`/`PgDn` page, and the
mouse wheel moves the selection; otherwise `PgUp`/`PgDn` and mouse wheel scroll
(clamped at the history top), and `↑`/`↓` move the composer cursor between
visual rows (falling back to transcript scrolling on a single-row draft).
`Shift+Enter` inserts a newline (the composer grows to at most 8 rows, then
scrolls internally). `y`/`n` answer a pending approval when the input is
empty and no palette is open. `Esc` closes the palette, returns to chat, or
clears the draft. `Ctrl+C` clears the draft, then cancels the live run
(`POST /v1/runs/:id/cancel`, same as `/cancel`); `Ctrl+D` on an empty draft
quits. Clicking a tool header toggles its output. The header shows the
connection dot plus the daemon's provider model and reasoning effort (from
`/v1/admin/doctor`'s provider info); the footer status row is always
reserved and shows spinner activity (`thinking…`/`working…` with the run's
retry activity when set) while a run streams. Reasoning text itself is
never persisted or replayed — the daemon records `thinking` and
empty-text `reasoning_delta` events, `tool_start` (name + arguments) before
each tool executes, and `steer` events for steered text — so the TUI renders
a live `Thinking…` header that collapses to `Thought for 12s` only when
reasoning actually streamed. Build with `make tui`; zero-config on a host
where the daemon already runs.

The old in-process TUI and its supporting stack (`server/`, `session/`,
`wire/`, root `agent/`, `commands/`, `shell/`, `files/`) were deleted once
this client was verified; `provider/`, `tools/`, `config/`, `logging/`,
`turn/`, `render/`, and `skills/` remain in use.

## systemd

`daemon/vale-daemon.service` is a `--user` unit (`Restart=on-failure`).
Install per its header comments; `loginctl enable-linger` keeps it up after
logout.
