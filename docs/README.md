# vale documentation

vale is a personal assistant written in V: a layered daemon (`daemon/`)
running 24/7 under systemd, plus a terminal client (`tui/`) that talks to it
over a localhost HTTP API. The daemon owns conversations, memory (explicit
facts), cron schedules, background jobs, tool execution, and approvals in a
single SQLite store; frontends are thin API clients and never touch the
database. See [daemon2.md](daemon2.md) for the full architecture and API.

## Guides

| Document | What it covers |
| --- | --- |
| [daemon2.md](daemon2.md) | Daemon layers, policies (skip-missed cron, approvals), API v1, build/run, systemd unit |
| [tools.md](tools.md) | The daemon agent's v1 tools and approval gating |
| [configuration.md](configuration.md) | TOML file, environment variables, logging, and provider setup |
| [development.md](development.md) | Build, test, layout, and debugging |
| [api.md](api.md) / [daemon.md](daemon.md) / [architecture.md](architecture.md) | Archived: pre-rewrite coding-agent daemon. Kept as pointers to daemon2.md |

## The short version

1. `daemon/main.v` loads config, opens the SQLite store, starts the worker
   pool and tick loop, and serves the HTTP API.
2. `daemon/store/` is the only SQLite layer; `daemon/scheduler/` is the pure
   cron engine; `daemon/agent/` runs one job as an agent turn;
   `daemon/queue/` is the worker pool; `daemon/api/` is HTTP + token auth.
3. `tui/` is a bobatea client: `tui/client` (HTTP/discovery), `tui/state`
   (pure event reducer), and the shell in `tui/main.v`/`tui/view.v`.
4. `provider/` performs the streaming HTTP request to an OpenAI-compatible
   endpoint; `tools/` implements `read`/`write`/`bash`; `render/` converts
   markdown for the TUI transcript; `logging/` writes optional diagnostics.
