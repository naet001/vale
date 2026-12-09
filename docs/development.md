# Development

## Prerequisites

- [V](https://vlang.io) 0.5 or newer (developed with 0.5.2).
- A C compiler. V falls back to `cc` if `tcc` is unavailable; the fallback
  warning is harmless.
- The [bobatea](https://git.catkin.dev/tauraamui/bobatea) TUI library, tracked
  in `./bobatea` and pinned in `v.mod.lock`.

The pinned bobatea source is committed in `./bobatea`; a checkout therefore
has the dependency without installing it into `~/.vmodules/bobatea`. Its source
revision is recorded in `v.mod.lock`. To move bobatea forward, update the
tracked source and lock revision together, and verify the new version against
the parent project.

## Zig port prerequisites

The Zig implementation lives in `zig/` and builds alongside the V sources until
the migration completes. It needs:

- [Zig](https://ziglang.org) 0.17.1, exactly. `build.zig.zon` pins
  `minimum_zig_version`, and OpenTUI's native module requires that version.
- The **x86_64** Zig build. Check it before trusting any build error:

  ```sh
  file "$(command -v zig)"     # must say "ELF 64-bit", not "ELF 32-bit"
  zig env | grep target        # must say x86_64-linux, not x86-linux
  ```

  A 32-bit Zig runs fine on a 64-bit machine, but its native target is
  `x86-linux`, so `usize` is 32 bits. OpenTUI then fails on 64-bit atomics and
  length conversions, and its examples resolve the host target without a CPU
  model. Those errors look like upstream bugs and are not. `zig/build.zig`
  rejects a 32-bit toolchain with one clear message.
- No Bun, Node, or other JavaScript runtime.

`zig/vendor/opentui` holds the pinned OpenTUI native package and is not
committed. Prepare it once per checkout:

```sh
./zig/scripts/fetch-opentui.sh
```

The script downloads the `v0.9.12` source archive, verifies its SHA-256, keeps
only `packages/native`, and extracts the package's `zig-deps/` with upstream's
POSIX shell script. It is idempotent: re-running it is a no-op until the pinned
version or the marker file changes, so a `zig build` in a fresh clone must be
preceded by this step. Upstream's `prepare:zig` npm script is not used — it
wraps the same shell script and additionally builds a static FFmpeg for video,
which vale does not need.

Build, run, and test from `zig/`:

```sh
zig build          # debug binary in zig/zig-out/bin/vale
zig build run      # run it on the current terminal
zig build test     # unit tests
zig build -Doptimize=ReleaseFast
```

OpenTUI's own example defaults its target to the host. Because this project also
ships a prebuilt binary, cross builds should name the target explicitly:

```sh
zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast
```

That produces a statically linked 64-bit binary; a ReleaseFast build is about
22 MiB unstripped.

`build.zig` passes `-Dvideo=false` to OpenTUI, so builds are quiet. Without
that flag OpenTUI warns that no FFmpeg prefix exists; vale has no video, so the
warning is noise rather than a missing feature.

OpenTUI's native binding takes `*input_parser.Sink` but does not export the
module that declares it, so `zig/src/main.zig` derives the type from
`Context.sessionInputFeed`'s signature. If that signature changes, the build
fails in `inputSinkType` instead of silently misreading input.

TOML parsing comes from `sam701/zig-toml` at commit `4a13e49`, pinned by URL and
package hash in `build.zig.zon`. It is a normal Zig package dependency: Zig
fetches it into the global cache, so no preparation step is needed. Its
`disallow_unknown_fields` option is what keeps unknown config keys fatal, which
is existing vale behavior and must not regress.

## Build and run

The `Makefile` wraps the common commands:

```sh
make build    # debug binary at ./vale
make run      # build, then run the TUI
make test     # root tests plus each package
make fmt      # format all of vale's sources
make prod     # optimized -prod binary at ./vale
make install  # build debug binary and install/update ~/.local/bin/vale
make clean    # remove ./vale
make help     # list targets
```

Set `PREFIX` to choose another install prefix (the default is `~/.local`); use
`DESTDIR` to stage an install, for example `make install PREFIX=/usr
DESTDIR=/tmp/package`. Running `make install` again replaces the installed binary
with the newly built debug version.

`make test` targets the root sources explicitly for the same reason described
under [Tests](#tests): `.` recurses into the committed `bobatea/` dependency.

The equivalent raw commands:

```sh
v -o vale .
./vale
```

Or, during development:

```sh
VALE_API_KEY=dummy VALE_MODEL=test v run .
```

Without a real endpoint, the TUI still starts and the first turn shows an error
line when the request fails. Configuration errors are printed before the TUI
starts.

## Fixing the V TCP EINTR issue

Vale uses V's `net.http` streaming transport. The interrupted `recv()` happens
in V's standard library, not in Vale's retry logic. Vale must not replay a failed
chat-completions POST: the provider may already have accepted it and tool calls
could be duplicated.

The patch in `patches/vlang-eintr-safe-tcp-read.patch` changes
`vlib/net/tcp.c.v` so repeated `EINTR` from the socket read is retried at the
read boundary. Apply it to a V source checkout matching the installed compiler,
then rebuild V and compile Vale with that rebuilt compiler:

```sh
cd "$VROOT"
patch --dry-run -p1 < /path/to/vale/patches/vlang-eintr-safe-tcp-read.patch
patch -p1 < /path/to/vale/patches/vlang-eintr-safe-tcp-read.patch
make
./v version
cd /path/to/vale
/path/to/v "$PWD" -o vale
```

The patch is based on V 0.5.2's `vlib/net/tcp.c.v`. It is a workaround pending
an upstream V release that retries EINTR in socket reads. Do not apply the V
source patch to this Vale repository; it belongs in the V checkout.

## Tests

```sh
make fmt
make test     # v test *.v ./logging ./config ./turn ./provider ./tools ./agent ./render ./commands ./skills ./shell ./files
```

The package list is explicit: `.` would recurse into the `bobatea/` dependency
as well. `ui.v` and its tests stay in the root `main` package because
V 0.5.2's test runner rejects a subpackage test that imports bobatea (bobatea's
nested `lib/term/ui` module causes a duplicate `C.termios` declaration). Keep
bobatea-dependent code in `main`; `render/` is deliberately bobatea-free.

The suite is split by package:

| File | Covers |
| --- | --- |
| `config/config_test.v` | XDG TOML and environment parsing and validation |
| `provider/provider_test.v` | Request encoding, SSE parsing, stream assembly, retry policy, error decoding |
| `agent/agent_test.v` | Turn loop, tool dispatch, mode gating, events, steering, cancellation, shell context |
| `tools/tools_test.v` | read/write/edit/bash behavior, plan-mode allowlist and guards, truncation, timeout |
| `shell/shell_test.v` | user shell execution, stderr merge, exit codes, truncation, timeout |
| `files/files_test.v` | git index parsing, fallback walk ignores, path resolution and escape rejection |
| `ui_test.v` (root) | Input editing and layout, keys, command/mention palettes, shell input, tick/spinner, streaming rendering, table width bounds |
| `logging/log_test.v` | Levels, path resolution, previews, file writing, permissions |
| `main_test.v` (root) | Quit key handling |
| `render/render_test.v` | Markdown rendering and reflow, table layout, narrow fallback, display width |
| `commands/commands_test.v` | Command registry, fuzzy scoring/filtering, `/init` prompt |

Tests use temporary directories and a fake `Chatter`; they do not need network
access or an API key. Config tests pass explicit paths to `load_config_from()` or
set `XDG_CONFIG_HOME` to a temporary directory, so they never read your real
config. The test runner compiles each test file separately, so the first run can
take a while.

## Manual TUI checks

bobatea initializes a real terminal and queries its size. `script` and other
pseudo-terminal wrappers can be unreliable; a real terminal or `tmux` works:

```sh
tmux new-session -d -s vale-test -x 100 -y 30 \
  'VALE_API_KEY=dummy VALE_MODEL=test ./vale'
tmux capture-pane -p -t vale-test
tmux send-keys -t vale-test Tab
tmux kill-session -t vale-test
```

A small local HTTP server is useful for checking the full loop without spending
tokens. Point `VALE_BASE_URL` at it and return `text/event-stream` events:

```
data: {"choices":[{"index":0,"delta":{"content":"hello "}}]}

data: {"choices":[{"index":0,"delta":{"content":"world"}}]}

data: [DONE]
```

Write and flush each event with a short delay to watch the transcript update
incrementally. To exercise tool calls, stream a `delta.tool_calls` fragment with
`id`, `function.name`, and `function.arguments`, finish with
`finish_reason: "tool_calls"`, then stream a plain message on the next request
after the tool result is sent. A buffered non-SSE JSON response also works
through the fallback path, so an existing mock server can stay as it is.

With the app running in tmux, `send-keys` checks the interaction keys: `Enter`
sends, `Shift+Enter` inserts a newline when the terminal reports the modifier,
`PageUp`/`PageDown` scroll, `C-c` clears a draft or cancels a running turn, and
`C-d` quits when the input is empty. `Alt+Enter` remains a fallback where the
terminal reports it distinctly; some terminals treat it as a bare Escape. The
mouse wheel can be injected as an SGR sequence, for example `\x1b[<65;10;5M`
for one notch down and `\x1b[<64;10;5M` for one notch up.

The command palette is easy to check the same way. Type `/`, then letters to
filter (`/nw` leaves `new`), `Down` to change the highlight, `Tab` to complete,
and `Enter` to run. `Enter` on a bare `/` completes instead of running. `/help`
prints the command and key reference; `/new` clears the transcript; `/init`
starts a build-mode turn with the AGENTS.md prompt. Check the log for
`ui command /name` to confirm which command ran.

To test the config file, put it at `$XDG_CONFIG_HOME/vale/config.toml` and
launch with that `XDG_CONFIG_HOME`:

```sh
mkdir -p /tmp/vale-config/vale
$EDITOR /tmp/vale-config/vale/config.toml
XDG_CONFIG_HOME=/tmp/vale-config ./vale
```

## Debugging a turn

The TUI logs to a file, so keep a second terminal open and tail it:

```sh
VALE_LOG_LEVEL=debug VALE_LOG_FILE=/tmp/vale.log ./vale
tail -f /tmp/vale.log
```

The log records the whole lifecycle:

- `turn start` and `request step=...` show how far the loop got.
- `provider request` without a following `provider response` points at the
  network or the server. On Linux, `request interrupted by Linux EINTR (errno
  4)` means the socket operation was interrupted. Vale accepts the response only
  if the provider's `[DONE]` marker arrived first; otherwise it reports the
  interruption rather than replaying a request that may already have reached the
  provider. Update V if repeated interruptions persist, since retrying EINTR
  safely belongs in the socket read loop.
- `provider retry` shows a 429/503 retry, attempt count, delay, and `Retry-After` value.
- `provider api error status=...` shows terminal non-200 API responses and their bodies.
- `sse content` and `sse tool fragment` show streamed events as they arrive.
- `sse invalid event` includes a truncated payload when the server sends
  something the parser cannot decode.
- `tool start` and `tool done` bracket execution; `tool error` includes a
  preview of the returned error.
- `turn done`, `turn cancelled`, and `request failed` record the outcome.
- `ui tick delayed` means the update thread was blocked long enough to be worth
  investigating.

The API key and Authorization header are never logged. Use
`VALE_LOG_LEVEL=off` to confirm the no-logging path, or point
`VALE_LOG_FILE` at a temporary path when testing.

## Project layout

```
.
├── main.v          entry point and wiring
├── ui.v            bobatea model and rendering (root main package)
├── ui_test.v       TUI tests (root main package)
├── main_test.v     quit-key tests (root main package)
├── agent/          conversation loop and modes
├── provider/       OpenAI-compatible client and wire types
├── tools/          tool implementations and schemas
├── config/         TOML and environment configuration
├── logging/        diagnostic logger
├── turn/           shared turn events, cancellation, steering
├── render/         markdown renderer (no bobatea dependency)
├── commands/       command registry, fuzzy matcher, /init prompt
├── shell/          user-run !/!! command execution
├── files/          project file discovery and @ path resolution
├── bobatea/        tracked TUI dependency source
├── docs/           documentation
├── v.mod           module metadata
└── v.mod.lock      pinned dependency revisions
```

## Style

- `make fmt` before committing. It lists vale's sources explicitly: `.` would
  also format the project-local `bobatea/` dependency.
- Conventional commit messages, one logical change per commit.
- Keep each commit compiling and passing `make test`.
- Prefer small functions and explicit error strings over abstractions.
- Tool errors are returned as text to the model; programming errors are not
  silently swallowed.

## Adding a tool

1. Implement `tool_<name>` in `tools/tools.v` and return a `ToolResult`.
2. Add `<name>_tool_def()` with its JSON schema.
3. Add it to `all_tool_defs()` and to `execute_tool`'s dispatch.
4. Decide which mode may use it in `tool_defs_for`.
5. Add unit tests for success, failure, and mode gating.
6. Update `docs/tools.md` and `docs/modes.md` if behavior changes.
