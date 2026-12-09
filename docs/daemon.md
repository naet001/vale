# Daemon

`vale daemon` runs the persistent runtime every frontend attaches to. The
daemon loads configuration once, owns all sessions/agents, and stays up with
no frontend connected — closing the TUI leaves running work untouched.

## Commands

```
vale daemon run      # foreground (supervisor/systemd friendly)
vale daemon start    # detached; logs to $XDG_STATE_HOME/vale/daemon.log
vale daemon status
vale daemon stop     # POST /v1/admin/shutdown, pid kill as fallback
```

The daemon requires a configured provider (the same config the TUI's login
writes); without one it exits with a message pointing at the login flow. On
Windows, `LOCALAPPDATA` must be available unless `XDG_STATE_HOME` is set.

## State files

Under `$XDG_STATE_HOME/vale/` when set; otherwise `%LOCALAPPDATA%\\vale\\` on Windows or `~/.local/state/vale/` elsewhere. If `LOCALAPPDATA` is unavailable on Windows, daemon state storage is unavailable:

| File | Purpose |
| --- | --- |
| `token` | API bearer token, mode `0600`, generated on first run |
| `daemon.pid` | Running daemon pid (stale pids are detected and ignored) |
| `daemon.log` | Detached-mode stdout/stderr |

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `VALE_DAEMON_ADDR` | `127.0.0.1:8765` | Listen address |
| `VALE_DAEMON_TOKEN` | generated token file | Bearer token override |

Provider/model/log settings come from the normal config precedence
(environment → `$XDG_CONFIG_HOME/vale/config.toml` → defaults); see
[configuration.md](configuration.md). Per-session overrides (`workspace`,
`model`, default `mode`) are set at session creation through the API
([api.md](api.md)).

## Notes

- Single instance: a second `run`/`start` while a live pid is recorded
  refuses to start.
- Sessions are in memory in v0.1; restarting the daemon drops them.
  Persistence is a later milestone behind the session store.
- Shutdown is graceful via the admin endpoint (the HTTP server stops
  listening); `SIGTERM` to the pid also works for `stop`.
