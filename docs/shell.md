# Shell commands

Typing `!` at the start of the input runs a shell command directly, without
asking the model to call the `bash` tool. `!!` runs it without adding anything
to the model's context.

```
> !git status
! git status
  On branch main
  ...
> !!echo this stays local
!! echo this stays local
  this stays local
  · output not added to context
```

## Syntax

| Input | Behavior |
| --- | --- |
| `!cmd` | Runs `cmd` and adds the command and its output to model context |
| `!!cmd` | Runs `cmd` and displays the output without adding it to context |
| `!` / `!!` | Does nothing; the input stays in the editor |

A space after the marker is optional. The command is passed to `sh -c` in
vale's current working directory, with stdout and stderr merged. It runs as the
user with no approval prompt, and is not restricted by plan mode: plan mode
limits the model's tools, not commands the user types. A line whose first
non-whitespace character is `!` is always a shell command; there is no escape
sequence for sending a normal message that begins with `!`.

## Context

`!` output is not sent to the model immediately. It is queued as a `user`
message and included at the start of the next turn, before that turn's user
message. If the command finishes while a turn is already running, the running
turn does not see it; the context is available on the next turn. `!!` never
enters `Agent.messages`, so it cannot be replayed to the provider.

Context includes the command, exit code (with a timeout marker), and output.
Output is capped at 64 KiB; longer output ends with
`[output truncated at 65536 bytes]`.

## Running safely

- Commands time out after **2 minutes** when a `timeout` or `gtimeout` binary
  is on `PATH`. Without either, they run until they exit.
- stdin is `/dev/null`, so interactive and full-screen programs are not
  supported. Use a real terminal for those.
- Only one user shell command runs at a time. A second one is refused with an
  info line until the first finishes.
- `Ctrl+C` with an empty input stops waiting for a shell command. The child may
  still be running; its result is discarded and is not added to context.
- `/new` is refused while a shell command is running, because a result arriving
  after the reset would repopulate context. `/help` always works.
- Shell commands are allowed while a model turn is running. The output is
  displayed immediately and, for `!`, queued for the next turn.

Shell output is untrusted data. It is sent to the model as context only for
`!`; treat commands from untrusted sources with the same care as any other
output.
