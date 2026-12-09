# Daemon v2 (personal assistant)

`daemon/` is the new layered daemon, replacing the coding-agent runtime in
`server/` + `session/` + `agent/`. The old packages remain in-tree until the
TUI is migrated to the new API; nothing new should be built on them.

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
| `daemon/agent` | Executes one run (chat message, cron firing, or background job) as an agent turn: context = system prompt + explicit facts + conversation history. Tools: `read`, `write`, `bash`, `fetch`, schedule management, fact memory. |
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
POST /v1/conversations                              {title} -> Conversation
GET  /v1/conversations
GET  /v1/conversations/:id/messages
POST /v1/conversations/:id/messages                 {text} -> 202 {run_id}
POST /v1/runs                                       {prompt, conversation_id?, title?} -> 202
GET  /v1/runs | /v1/runs/:id
POST /v1/runs/:id/approve                           {approved} 
POST /v1/runs/:id/cancel
GET  /v1/schedules
POST /v1/schedules                                  {name, cron, prompt, conversation_id?}
DELETE /v1/schedules/:id
GET  /v1/facts
POST /v1/facts                                      {key, value}
DELETE /v1/facts/:key
GET  /v1/events?after=<seq>&limit=<n>               -> {events, head_seq}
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

## systemd

`daemon/vale-daemon.service` is a `--user` unit (`Restart=on-failure`).
Install per its header comments; `loginctl enable-linger` keeps it up after
logout.
