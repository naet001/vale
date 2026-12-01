# AGENTS.md

`vale` is a small interactive coding agent written in V with a bobatea TUI. All
source is a single V module (`main`) in the repo root; there is no package split
and no persistence. Detailed behavior docs live in `docs/`.

## Setup and checks

- V 0.5+ plus a C compiler. The `tcc` fallback warning during builds/tests is
  harmless.
- `bobatea` is imported but **not declared in `v.mod`** (`dependencies: []`).
  Install it once:
  `v install --git https://git.catkin.dev/tauraamui/bobatea`
- Build: `v -o vale .` (the `vale` binary is gitignored).
- Run: `VALE_API_KEY=dummy VALE_MODEL=test v run .`. Without a working endpoint
  the TUI still starts and shows an error on the first turn.
- No CI or pre-commit hooks. Before finishing:
  `v fmt -w .`
  `v test .`
- `v test .` compiles each `*_test.v` separately, so the first run is slow. No
  network or API key is needed.
- Run one test: `v test . -run-only test_name` (the flag is `-run-only`, not
  `-run`). Run one file: `v test agent_test.v`.
- The TUI needs a real terminal because bobatea queries its size. Use `tmux` for
  scripted checks; `script` is unreliable. See `docs/development.md`.

## Architecture and invariants

- `main.v` loads config, creates the shared `Agent`, and starts bobatea.
  `ui.v` owns the model/transcript/input, `agent.v` the turn loop and mode
  gating, `provider.v` HTTP/JSON, `tools.v` tool implementations/schemas, and
  `config.v` XDG TOML + env.
- Never block `App.update`/`handle_key`. `App.submit()` dispatches the whole turn
  through `bobatea.cmd_fn`; HTTP and tool execution happen on the background
  thread. UI tests call `handle_key`/`handle_reply` directly.
- Keep new editing/submit keys behind the `busy` guard; mode toggling and
  scrolling intentionally remain active during a turn.
- The two histories are deliberate: `Agent.messages` is structured and resent in
  full each request; `App.transcript` is display-only. `Agent.run_turn` rewrites
  `messages[0]` with the current mode's system prompt on every turn.
- Plan mode is enforced twice: `tool_defs_for(.plan)` sends only `read`, and
  `run_turn` rejects any non-`read` call the model returns anyway. Keep both
  layers.
- To add a tool: implement `tool_<name>` and `<name>_tool_def` in `tools.v`,
  register it in `all_tool_defs` and `execute_tool`, decide mode access in
  `agent.v`, add tests, and update `docs/tools.md` + `docs/modes.md`.
- Tool arguments are decoded into `map[string]string`, and tool schemas only
  support string properties. Generalize dispatch before adding non-string
  arguments.
- Tool failures are returned to the model as `error: ...` text;
  provider/network failures end the turn.
- Config precedence is per field: environment (`OPENAI_API_KEY` only as an
  API-key fallback) → `$XDG_CONFIG_HOME/vale/config.toml` → default. Unknown
  TOML keys are fatal. Config tests must use `load_config_from(path)` or a
  temporary `XDG_CONFIG_HOME` so they never read the developer's real config.
- `bash` uses `sh -c` and merges stderr. It only time-limits commands when
  `timeout` or `gtimeout` is on `PATH`; the timeout test assumes `timeout`.
- Root `index.html` and `styles.css` are a standalone portfolio mockup, separate
  from the V CLI. `.gitignore` ignores `*.js` repo-wide.

## Conventions

- `v fmt -w .` before committing; `.v` files use tabs and LF.
- Conventional commits, one logical change each; every commit should compile and
  pass `v test .` (`docs/development.md`).
- Keep `docs/*.md` in sync with behavior; they are detailed and currently
  accurate.
