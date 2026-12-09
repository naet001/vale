# Daemon API

Vale is daemon-first: the daemon owns the agent runtime, sessions,
conversation history, provider connections, API keys, tool execution, skills
and background work. Frontends (TUI, website, mobile) only send instructions
and render events. No frontend runs its own agent.

This document describes the v0.1 Client API served by `vale daemon`
(see [daemon.md](daemon.md) for lifecycle). One protocol serves every
frontend; there are no per-frontend APIs.

## Transport and auth

- HTTP/1.1 JSON on `127.0.0.1:8765` by default (`VALE_DAEMON_ADDR` overrides
  host or port).
- Every request except `GET /healthz` requires
  `Authorization: Bearer <token>`. The token comes from `VALE_DAEMON_TOKEN`
  or a generated file under the platform state directory: `$XDG_STATE_HOME/vale/token` when set, `%LOCALAPPDATA%\\vale\\token` on Windows, or `~/.local/state/vale/token` elsewhere (mode `0600`).
- The daemon binds loopback by default. Never expose it unauthenticated:
  it holds provider credentials and can execute tools.

## Errors

All errors use one shape with a machine-readable `code`:

```json
{"error": {"code": "conflict", "message": "session ses_… already has a running turn"}}
```

| Code | HTTP | Meaning |
| --- | --- | --- |
| `invalid` | 400 | Malformed body, unknown mode, bad workspace or file reference |
| `unauthorized` | 401 | Missing/invalid bearer token |
| `not_found` | 404 | Unknown session or route |
| `conflict` | 409 | Session state forbids the operation (second turn, steer while idle, clear while running, second shell command) |
| `resync_required` | 409 | Requested `after` seq fell out of the retained event window; replay from `head_seq` |

## Sessions

```
POST   /v1/sessions                  {workspace?, model?, mode?}  -> 201 SessionInfo
GET    /v1/sessions                                            -> 200 {sessions:[…]}
GET    /v1/sessions/:id                                      -> 200 SessionInfo
DELETE /v1/sessions/:id                                      -> 200 {ok:true}
```

`SessionInfo` is `{id, workspace, model, mode, state, active_turn_id,
head_seq, created_at}`. `state` is `idle` or `running`. An empty `workspace`
means the daemon's working directory. A session owns its agent, workspace
(instructions from `<workspace>/AGENTS.md`, tool paths resolved against it)
and configuration snapshot. `DELETE` refuses while a turn is running.

## Turns, steering, shell

```
POST /v1/sessions/:id/turns   {text, mode?, skills?, files?}  -> 202 {ok, session_id, turn_id}
POST /v1/sessions/:id/steer   {text}                          -> 202 {ok, session_id, turn_id}
POST /v1/sessions/:id/cancel                                  -> 202 {ok, session_id, turn_id}
POST /v1/sessions/:id/shell   {command, include_context}      -> 202 {ok, session_id, id}
POST /v1/sessions/:id/clear                                   -> 200 {ok:true}
```

- One active turn per session. A second `turns` start is `409`; clients
  submitted while busy should call `steer` instead (queued into the model
  history before its next request, exactly like the TUI).
- `mode` is `build` or `plan` (empty = session default). Plan-mode
  enforcement (tool gating and the read-only, no-shell `bash` allowlist) is
  unchanged and happens in the daemon.
- `@skill` and `@file` references in `text`, plus explicit `skills`/`files`
  lists, resolve daemon-side against the session workspace. Explicit file
  references that escape the workspace are `400`.
- `shell` runs one user command at a time per session through `sh -c` in the
  session workspace (120 s timeout, 64 KiB output cap). With
  `include_context: true` (the TUI's `!`) the output joins the next turn's
  history; `false` (`!!`) is display-only and never enters the history.
- `clear` drops the model history (the `/new` operation) and is refused
  while a turn runs.
- `cancel` is idempotent, including when no turn is running.

## Events

```
GET /v1/sessions/:id/events?after=<seq>&limit=<n>&wait_ms=<ms>
  -> 200 {events:[…], head_seq}
```

Every event is an envelope sequenced per session starting at 1:

```json
{"v":1,"id":"evt_7","seq":7,"session_id":"ses_…","turn_id":"turn_…",
 "ts":1796823266331,"kind":"text_delta","text":"…","tool":"","args":"",
 "result":"","failed":false,"buffered":false,"exit_code":0,"error":""}
```

Kinds: `session_created`, `user_message`, `steer`, `turn_started`,
`turn_completed`, `turn_failed`, `turn_cancelled`, `shell_started`,
`shell_result`, `session_cleared`, and the streamed turn kinds `thinking`,
`retry`, `reasoning_delta`, `text_delta`, `text_end`, `tool_start`,
`tool_result`.

Reconnect semantics: ask for `after=<last seq seen>`; the daemon replays
everything retained after it. `wait_ms` (max 30000) long-polls instead of
returning immediately when nothing new is available — the stdlib HTTP server
cannot flush a stream, so long-polling replaces SSE with identical replay
semantics. The retained window is the last 10000 events; falling behind it
returns `409 resync_required`.

Reasoning is display-only: `reasoning_delta` text is forwarded live but must
never be persisted or replayed from history (a persisted event log stores
only a character count for reasoning). See [architecture.md](architecture.md).

## Admin

```
GET  /healthz                  -> 200 {ok:true}   (no auth)
POST /v1/admin/shutdown        -> 200 {ok:true}   (auth; graceful stop)
```
