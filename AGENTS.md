# AGENTS.md

`vale` is a personal assistant written in V: a layered daemon (`daemon/`)
running 24/7 under systemd, plus a bobatea TUI client (`tui/`). The daemon
owns conversations, explicit facts memory, cron schedules, background jobs,
tool execution, and approvals in one SQLite store; the TUI is a thin HTTP
client and never touches the database. There is no persistence beyond that
store and the optional diagnostic log. Canonical docs: `docs/daemon2.md`.

## Setup and checks

- V 0.5+ plus a C compiler. The `tcc` fallback warning during builds/tests is
  harmless.
- SQLite comes from the amalgamation (`v vlib/db/sqlite/install_thirdparty_sqlite.vsh`
  once per V install) — no system `libsqlite3-dev` needed.
- `bobatea` is a tracked source dependency under `./bobatea`, with its upstream
  revision recorded in `v.mod.lock`. It is committed with this repository; do
  not rely on a shared `~/.vmodules/bobatea`.
- Build: `make build` (both `vale-daemon` and `vale-tui`, `-prod`), or
  `make daemon` / `make tui`. Binaries are gitignored.
- Run: start the daemon (`./vale-daemon`, or the systemd `--user` unit in
  `daemon/vale-daemon.service`), then `./vale-tui`. Without a working provider
  endpoint the daemon still starts; runs fail with a clear error and the TUI
  shows the failure in the transcript.
- Before finishing: `make fmt` and `make test`.
- `make test` runs the explicit package list (`./logging ./config ./turn
  ./provider ./tools ./render ./skills ./daemon/store ./daemon/scheduler
  ./daemon/agent ./daemon/queue ./daemon/api ./tui/client ./tui/state
  ./tui/palette ./tui/composer`). The
  list is explicit because `v test .` recurses into `bobatea/` and some of its
  tests do not compile.
- Why `tui/` main-package code stays bobatea-only at the top level: V 0.5.2's
  test runner rejects a subpackage test that imports bobatea (its nested
  `lib/term/ui` module causes a duplicate `C.termios` declaration). All testable
  logic lives in bobatea-free subpackages (`tui/client`, `tui/state`,
  `tui/palette`, `tui/composer`); `render/`
  likewise has no bobatea dependency. `tui/` itself carries no tests.
- Tests compile each `*_test.v` separately, so the first run is slow. No network
  or API key is needed (the live long-poll test in `tui/client` is env-gated).
- Run one test: `v test <dir_or_file> -run-only test_name` (the flag is
  `-run-only`, not `-run`). Run one file: `v test daemon/store/store_test.v`.
- The TUI needs a real terminal because bobatea queries its size. Use `tmux`
  for scripted checks; `script` is unreliable. See `docs/development.md`.

## Architecture and invariants

- `daemon/main.v` is the supervisor: state dir, token file, lenient config,
  store open + interrupted-run recovery, worker pool, 1s tick loop, HTTP serve.
  `tui/main.v` is the bobatea model; `tui/view.v` renders it.
- Packages: `daemon/store/` the only SQLite layer (one connection behind a
  mutex, WAL, `BEGIN IMMEDIATE` writes, `user_version` migrations, parameterized
  queries only — raw SQL, no ORM); `daemon/scheduler/` pure cron engine;
  `daemon/agent/` one run = one agent turn (system prompt + facts + history,
  tool loop, approval parking); `daemon/queue/` worker pool with atomic claims;
  `daemon/api/` loopback HTTP + bearer token; `provider/` HTTP/SSE and wire
  types; `tools/` tool implementations/schemas; `config/` XDG TOML + env;
  `logging/` diagnostic file logger; `turn/` `TurnEvent`/`CancelToken`
  primitives; `render/` markdown-to-styled-runs; `tui/client/` daemon HTTP
  client + discovery; `tui/state/` pure event reducer; `tui/palette/` fuzzy
  matching engine for the slash-command palette and `/resume` search;
  `tui/composer/` pure multi-line composer layout (wrapped rows, cursor);
  `skills/` skill registry
  still used by the `tools/` `read_skill` path (not exposed by the daemon agent
  in v1). Frontends must not grow their own agent runtime; the daemon works
  with no frontend connected.
- Import direction is one-way: `logging`, `turn`, `render`, `skills` are leaves;
  `config` imports `logging`; `provider` imports `config`, `logging`, `turn`;
  `tools` imports `provider`, `skills`; `daemon/store` imports `db.sqlite`;
  `daemon/scheduler` is pure; `daemon/agent` imports `daemon/store`, `provider`,
  `tools`, `turn`, `config`; `daemon/queue` imports `daemon/agent`,
  `daemon/store`; `daemon/api` imports `daemon/agent`, `daemon/scheduler`,
  `daemon/store`; `tui/client` is a leaf; `tui/state` imports `tui/client`;
  `tui/palette` imports `tui/client`; `tui/composer` imports `render`;
  `tui` (main) imports `bobatea`, `tui/client`, `tui/composer`, `tui/palette`,
  `tui/state`, `render`. Do not
  introduce a cycle: V has no circular imports.
- The daemon never blocks on frontends: workers poll SQLite claims, the tick
  thread fires schedules/expires approvals, the API serves long-poll events
  (`wait_ms`, cap 30s). Live updates reach the TUI from a dedicated poller
  thread pushing into bobatea's program queue — never from a cmd chain
  returned by `update`: a bare `CmdFn` executes synchronously on bobatea's
  update thread and blocks the UI, and even batched delivery intermittently
  stalled over long polls. Short request cmds (send/approve/refresh) are fine
  batch-wrapped from `update`.
- Approval policy: `write` and `bash` park the run in `awaiting_approval`
  with the pending call persisted; each gated call is approved individually.
  Rejection injects an `error:` tool result. Unanswered approvals expire to
  `approval_timeout` (default 24h) and are dropped. The inline TUI banner is
  derived state (`pending_approval_for(active)`), reconstructed at startup via
  `seed_runs`, so it survives restarts.
- Steering: a frontend may `POST /v1/runs/:id/steer` while a run is
  `running` (409 otherwise). The agent registers a `turn.SteerQueue` per
  executing run, drains it into history (user message + `steer` event)
  before each model request and once more before finishing a no-tool-call
  step, and drains+unregisters when parking for approval. The daemon also
  records `thinking` before each model request and `tool_start`
  (`name: args`) before each undecided tool call executes/parks; reasoning
  text is still never persisted (see below).
- Cron policy: expressions live in SQLite; next fire is always computed from
  *now* — missed runs are **skipped**, never made up. Schedules created by the
  agent tool store `next_fire=0` and the tick resolves them; invalid cron is
  disabled (`next_fire=-1`) with a warning.
- Recovery: runs left `running` by a killed process return to `queued` at
  startup. Queued and awaiting-approval runs survive restarts.
- Memory is conversation history plus an explicit, editable facts table
  injected into the system prompt. No auto-extraction, no embeddings in v1.
- Keep the provider contract in `provider/provider.v`: streaming with
  `on_progress_body`, `tool_calls` assembled by index, buffered JSON fallback
  for servers that ignore `stream: true`, retries only on 429/503, two-minute
  read timeout, 1 MiB copy cap. Reasoning is display-only: `reasoning_delta`
  events carry empty text into the store (never persisted, never replayed,
  never logged beyond counts); it must never enter `ChatMessage` or history.
- `daemon/agent` tool set (v1): `read`, `write`, `bash` (via `tools/`),
  `fetch`, schedule management, fact memory. Tool arguments are
  `map[string]string`; schemas support string properties only — generalize
  dispatch before adding non-string arguments. Tool failures return to the
  model as `error: ...` text; provider/network failures end the run.
  `tools/` still contains the coding-agent-era `edit`/`read_skill`/plan-mode
  implementations; they are unused by the daemon agent — do not wire them
  back in without an explicit decision.
- Config precedence is per field: environment → `$XDG_CONFIG_HOME/vale/config.toml`
  → default. The API key is the exception: `VALE_API_KEY` → file `api_key` →
  `OPENAI_API_KEY`, so a globally exported `OPENAI_API_KEY` never replaces an
  explicit config key. Unknown TOML keys are fatal. The daemon loads config
  leniently and starts without credentials (runs then fail clearly); the
  provider store (`providers.toml`) fills missing values. Config tests must use
  `load_config_from(path)` or a temporary `XDG_CONFIG_HOME` so they never read
  the developer's real config, and must unset `VALE_LOG_LEVEL`/`VALE_LOG_FILE`.
- `logging/log.v` must stay nil-safe (`Logger{}` is a no-op), thread-safe, and
  non-fatal: a failed log open disables logging but never aborts a run. Logs go
  to a file because the TUI owns the terminal. Never log the API key or
  Authorization header; content previews are truncated and single-line. Keep
  `info` metadata-only-ish and put per-event payload previews behind `debug`.
  `logging/log_test.v` must use temporary paths, never the real XDG state
  directory.
- Daemon auth: every request except `GET /healthz` requires the bearer token
  (`VALE_DAEMON_TOKEN` or the `0600` token file in the state dir). Loopback
  binding alone is not sufficient protection — the daemon holds provider
  credentials and executes tools. Never expose it unauthenticated off-host.
- Root `index.html` and `styles.css` are a standalone portfolio mockup, separate
  from the V binaries. `.gitignore` ignores `*.js` repo-wide.

## Conventions

- `make fmt` before committing; `.v` files use tabs and LF.
- Conventional commits, one logical change each; every commit should compile
  and pass `make test` (`docs/development.md`).
- Keep `docs/*.md` in sync with behavior; `docs/daemon2.md` is canonical for
  the daemon/TUI.
