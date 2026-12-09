# AGENTS.md

`vale` is a coding agent written in V with a bobatea TUI. The repo root is the
`main` package (wiring + the bobatea-dependent UI); every other concern is a
sibling package under its own directory. There is no persistence beyond the
optional diagnostic log. Detailed behavior docs live in `docs/`.

## Setup and checks

- V 0.5+ plus a C compiler. The `tcc` fallback warning during builds/tests is
  harmless.
- `bobatea` is a tracked source dependency under `./bobatea`, with its upstream
  revision recorded in `v.mod.lock`. It is committed with this repository, so a
  fresh checkout already has the dependency; do not rely on a shared
  `~/.vmodules/bobatea`.
- Build: `v -o vale .` (the `vale` binary is gitignored), or `make build`.
- Run: `VALE_API_KEY=dummy VALE_MODEL=test v run .`, or `make run` for the
  debug binary. Without a working endpoint the TUI still starts and shows an
  error on the first turn.
- No CI or pre-commit hooks. Before finishing:
  `make fmt` (or `v fmt -w main.v ui.v logging config turn provider tools agent
  render commands skills shell files`) and `make test`.
- `make test` runs `v test *.v ./logging ./config ./turn ./provider ./tools
  ./agent ./render ./commands ./skills ./shell ./files`. The package list is explicit because `v test .`
  recurses into `bobatea/` and some of its tests do not compile.
- Why `ui.v` stays in the root `main` package: V 0.5.2's test runner rejects a
  subpackage test that imports bobatea (its nested `lib/term/ui` module causes a
  duplicate `C.termios` declaration). Keep bobatea-dependent code in `main`.
  `render/` deliberately has no bobatea dependency, so it is a normal package.
- Tests compile each `*_test.v` separately, so the first run is slow. No network
  or API key is needed.
- Run one test: `v test <dir_or_file> -run-only test_name` (the flag is
  `-run-only`, not `-run`). Run one file: `v test agent/agent_test.v`.
- The TUI needs a real terminal because bobatea queries its size. Use `tmux` for
  scripted checks; `script` is unreliable. See `docs/development.md`.

## Architecture and invariants

- `main.v` loads config, creates the shared `Agent`, and starts bobatea;
  `vale daemon …` instead runs the daemon entrypoint in `daemon.v`.
  `ui.v` owns the model/transcript/input and the command palette. Packages:
  `agent/` the turn loop and mode gating, `provider/` HTTP/SSE and wire types,
  `tools/` tool implementations/schemas, `config/` XDG TOML + env, `logging/`
  the diagnostic file logger, `turn/` the shared
  `TurnEvent`/`CancelToken`/`SteerQueue` primitives, `render/` the
  markdown-to-styled-runs renderer, `commands/` the slash-command registry,
  fuzzy matcher, and `/init` prompt, `shell/` user-run `!`/`!!` command
  execution, and `files/` project file discovery and @ reference path
  resolution. Vale is daemon-first: `session/` owns per-session agents,
  workspaces and sequenced event logs, `server/` exposes them over the one
  Client API in `docs/api.md`, and `wire/` is the shared JSON protocol.
  Frontends must not grow their own agent runtime; the daemon works with no
  frontend connected. (The TUI still drives its in-process agent directly;
  migrating it to the daemon client is the next milestone.)
- Import direction is one-way: `logging`, `turn`, `commands`, `shell`, and
  `files` are leaves; `wire` is a leaf; `config` imports `logging`; `provider` imports `config`,
  `logging`, `turn`; `tools` imports `provider`; `agent` imports `config`,
  `logging`, `turn`, `provider`, `tools`; `render` imports only `x.markdown`;
  `session` imports `agent` (and its deps), `shell`, `files`, `skills`, `turn`,
  `wire`; `server` imports `session` and `wire`; the root `main` package
  imports `agent`, `commands`, `config`, `files`, `logging`, `render`,
  `server`, `session`, `shell`, `skills`, `turn`, and `wire`. Do not introduce a cycle:
  V has no circular imports.
- Never block `App.update`/`handle_key`. `App.submit()` dispatches the turn
  through `bobatea.cmd_fn` and re-arms an 80 ms tick while busy; HTTP and tool
  execution happen on the background thread. User `!`/`!!` commands use the
  same mechanism through `shell.run`, and one tick chain serves both `busy` and
  `shell_running`. The UI drains the bounded event channel on every tick and
  again in `handle_reply`.
- Editing, submit, scrolling, and mode toggling stay live while busy. `Enter`
  with text during a turn pushes onto `SteerQueue`; do not reintroduce a `busy`
  guard that drops keys. Mouse wheel events arrive as `bobatea.MouseMsg` and
  share `scroll_lines` with `PgUp`/`PgDn`, so both keep the same follow state.
- Keep the turn's shared state in the existing primitives in `turn/`: a
  `TurnEvent` channel for agent → UI updates, `SteerQueue` for UI → agent
  messages drained before each request, and a mutex-based `CancelToken` checked
  between chunks and around tools. A cancellation channel would consume the
  signal; the flag is read by both the loop and the provider.
- `provider/provider.v` streams with `on_progress_body` and assembles `tool_calls`
  fragments by index. Keep the buffered JSON fallback for servers that ignore
  `stream: true`. The request uses `stream: true`, disables HTTP/2 and
  connection reuse, allows a two-minute read timeout, and caps copied progress
  at 1 MiB.
- The two histories are deliberate: `Agent.messages` is structured and resent in
  full each request; `App.transcript` is display-only. `Agent.run_turn` rewrites
  `messages[0]` with the current mode's system prompt on every turn.
  `Agent.clear_history()` (used by `/new`) clears the model history, steers, and
  pending shell context. `!` output is queued via `Agent.add_shell_context` and
  drained at the start of the next turn, before that turn's user message; `!!`
  output never enters `Agent.messages`.
- Commands are slash-prefixed and live in `commands/`; the UI executes them.
  Typing `/` at the start of the input opens the palette, `Up`/`Down` and `Tab`
  belong to the palette while it is open, and `Enter` routes through `submit()`.
  Keep the registry and fuzzy matcher pure (no imports beyond V builtins) and
  test them in `commands/commands_test.v`. `/help` is safe while a turn runs;
  `/new` must refuse while busy or while a user shell command runs; `/init` must
  refuse while busy. `/init` is a model turn in `.build` mode and stores it in
  `App.turn_mode` so the header can keep showing the user's selected mode. Do not
  make `/init` write `AGENTS.md` locally, and do not start loading `AGENTS.md`
  into context without an explicit request.
- Typing `@` opens one mention palette for project files and skills. Keep the
  file index loaded in the background (`files/`), never in `handle_key`, and
  render the two kinds distinctly. Completion inserts `@path` (quoted when the
  path has whitespace) or `@skill-name`. On submit, `file_references_from`
  resolves only regular files under the working directory; absolute paths,
  parent traversal, and symlink escapes are rejected, and an exact skill name
  keeps precedence. The agent preloads each referenced file as a synthetic
  `read` tool call, capped at 10 file references per turn, exactly like
  selected skills. See `docs/mentions.md`.
- Input starting with `!` is a user shell command handled by the UI, not a model
  tool and not a slash command. `!cmd` runs through `shell.run` and queues the
  command, exit code, and output for the next turn; `!!cmd` is display-only.
  Shell commands are allowed in both modes and while a turn runs, but only one
  may be in flight. `shell.run` uses `sh -c`, redirects stdin from `/dev/null`,
  caps output at 64 KiB, and applies a 120-second `timeout`/`gtimeout` when
  available. Suppress the `@` mention palette for `!` input. See `docs/shell.md`.
- Reasoning is display-only. `delta.reasoning_content` (falling back to
  `delta.reasoning`) becomes `.reasoning_delta` and a transcript block that
  collapses to `Thought for Xs`. It must never enter `provider.ChatMessage` or
  `Agent.messages`, be replayed to the provider, or be logged; logs may record a
  character count only.
- Plan mode is enforced twice: `tool_defs_for(.plan)` sends `read` and `bash`,
  and `run_turn` routes every plan call through `tools.execute_plan_tool`, which
  rejects any other tool and runs `bash` through the no-shell, read-only
  allowlist in `tools/tools.v`. Keep both layers.
- Plan-mode `bash` never uses a shell: it tokenizes to argv and calls `os.exec`.
  Unquoted shell operators are rejected. Adding a command to `plan_bash_allow`
  also requires guarding any write or exec flag/subcommand; `find`, `git`, `rg`,
  `fd`, `sort`, `tree`, and `date` already have guards. `write`, `edit`, `sed`,
  `awk`, `perl`, `xargs`, `tee`, `env`, and `printenv` stay out.
- Plan-mode `git` runs with `GIT_OPTIONAL_LOCKS=0` and `--no-pager`, and `rg`
  with `--no-config`, so neither refreshes the index nor reads user config.
- To add a tool: implement `tool_<name>` and `<name>_tool_def` in
  `tools/tools.v`, register it in `all_tool_defs` and `execute_tool`, decide
  mode access in `agent/agent.v`, add tests, and update `docs/tools.md` +
  `docs/modes.md`.
- Tool arguments are decoded into `map[string]string`, and tool schemas only
  support string properties. Generalize dispatch before adding non-string
  arguments.
- Tool failures are returned to the model as `error: ...` text;
  provider/network failures end the turn.
- Config precedence is per field: environment → `$XDG_CONFIG_HOME/vale/config.toml`
  → default. The API key is the exception: `VALE_API_KEY` → file `api_key` →
  `OPENAI_API_KEY`, so a globally exported `OPENAI_API_KEY` never replaces an
  explicit config key. Unknown TOML keys are fatal. Config tests must use
  `load_config_from(path)` or a temporary `XDG_CONFIG_HOME` so they never read
  the developer's real config, and must unset `VALE_LOG_LEVEL`/`VALE_LOG_FILE`
  so they never inherit the developer's environment.
- `logging/log.v` must stay nil-safe (`Logger{}` is a no-op), thread-safe, and
  non-fatal: a failed log open disables logging but never aborts a turn. Logs go
  to a file because the TUI owns the terminal. Never log the API key or
  Authorization header; content previews are truncated and single-line. Keep
  `info` metadata-only-ish and put per-event payload previews behind `debug`.
  `logging/log_test.v` must use temporary paths, never the real XDG state
  directory.
- `bash` uses `sh -c` and merges stderr. It only time-limits commands when
  `timeout` or `gtimeout` is on `PATH`; the timeout test assumes `timeout`.
- Root `index.html` and `styles.css` are a standalone portfolio mockup, separate
  from the V CLI. `.gitignore` ignores `*.js` repo-wide.

## Conventions

- `make fmt` before committing; `.v` files use tabs and LF.
- Conventional commits, one logical change each; every commit should compile and
  pass `make test` (`docs/development.md`).
- Keep `docs/*.md` in sync with behavior; they are detailed and currently
  accurate.
