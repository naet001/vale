# Modes

vale has two modes. The current mode is shown in the header (`[PLAN]` or
`[BUILD]`) and at the start of the bottom status line. It is switched with
`Tab`. Terminals report Tab as `Ctrl+I`, so both spellings toggle the mode.
Skills are available in either mode; see [skills](skills.md).
Use `/effort` to choose a reasoning effort for the current model; this does not
change the mode.

The mode affects two things: the system prompt sent to the model and the set of
tools offered in the request. The transcript and the model history carry over
unchanged when you switch.

## Plan mode

Plan mode is for inspection and planning. It is read-only.

- The tools offered to the model are `read`, `read_skill`, and `bash`. `read_skill` only reads skill files beneath `~/.agents/skills/` and does not weaken the mode's read-only restrictions.
- `bash` in plan mode has no shell. vale splits the command into arguments and
  executes it directly, so pipes, redirects, separators, globs, and variable
  expansion do not work. Unquoted shell operators are rejected with a clear
  error.
- Only an audited allowlist of read-only commands runs: `ls`, `cat`, `head`,
  `tail`, `wc`, `find`, `grep`, `rg`, `jq`, `git status`/`log`/`diff`/`show`,
  and similar. Commands with write or exec paths in their arguments are blocked
  too, for example `find -delete`/`-exec`, `git checkout`, `sort -o`, `tree -o`,
  and `rg --pre`.
- The system prompt tells the model to use `read`, `read_skill`, and the read-only `bash` to
  inspect relevant files, identify requirements and constraints, check the plan
  against the architecture, and include suitable tests. It also says to state
  assumptions and blockers.
- As a second layer of defense, every plan-mode call goes through
  `tools.execute_plan_tool`, which rejects any tool other than `read` and `bash`
  and refuses unsafe commands. A refusal is returned as a tool result:

  ```
  error: tool write is not available in plan mode
  error: command `rm` is not allowed in plan mode
  ```

- `read` and the allowlisted commands do not write files. `git` runs with
  `GIT_OPTIONAL_LOCKS=0` and `--no-pager`, and `rg` with `--no-config`, so
  neither refreshes the index nor starts a pager.

The read-only guarantee is therefore enforced twice: `write` and `edit` are
absent from the API request, and the plan executor rejects them plus any unsafe
`bash` command. The allowlist is a guardrail, not a sandbox: it blocks
destructive commands and shell injection, but a repository can still influence a
tool through its own configuration.

Plan mode restricts the model, not the user. A `!` or `!!` shell command typed
into the input still runs with your privileges in either mode. See
[shell.md](shell.md).

## Build mode

Build mode is the default. It is for making changes.

- `read`, `write`, `edit`, and `bash` are all offered.
- The system prompt guides the model to inspect current behavior, make the
  smallest safe change, consider edge cases, add tests when needed, verify the
  result, and report changes and remaining issues.
- `write`, `edit`, and `bash` execute immediately. There is no approval prompt
  and no dry-run step. In particular, a `bash` call can do anything the user's
  shell can do.

Run vale in a directory you are willing to modify, and prefer plan mode when
you only want analysis.

## Switching

```
Tab      plan → build → plan → …
/effort  choose a supported reasoning effort for the current model
```

Effort levels come from provider/model metadata when available, or from explicit
config. A new effort value applies to the next model request, including the next
request in a running turn, and Vale saves the selection for later runs. See
[configuration](configuration.md#precedence) for details.

Switching does not reset anything:

- the visual transcript stays on screen,
- `Agent.messages` keeps the full conversation, including earlier tool calls
  and results,
- the next turn rewrites `messages[0]` with the system prompt for the new mode,
  including the `AGENTS.md` content loaded once from the startup working
  directory and the current skill catalog, and offers that mode's tools.

A turn that is already running keeps the mode it started with. If you press
`Tab` while the spinner is active, the toggle applies to the next turn. Steering
messages typed during the turn are seen by that same turn, under its original
mode.

## Commands and modes

`/new` clears both histories but keeps the current mode, reasoning effort, and
configuration. The next turn uses the mode shown in the header.

`/init` needs `write`, so it always runs its turn in build mode. From plan mode,
the header stays `[PLAN]` while the status line shows `build`; the transcript
also prints `running /init in build mode`. See [commands.md](commands.md).

## Prompt text

The prompts live in `system_prompt(mode)` in `agent/agent.v`. Both ask the model to
reason privately and not expose its chain-of-thought.

- **plan** — inspect relevant files with `read`, `read_skill`, and the read-only `bash`,
  identify requirements, constraints, and edge cases, then check a short,
  ordered plan against the architecture. Include relevant files, decisions,
  tests, assumptions, and blockers. Use only `read`, `read_skill`, and
  allowlisted read-only commands; never write or edit files, use shell operators, or claim
  implementation or tests.
- **build** — inspect current behavior, define the smallest safe change, and
  implement it with available tools. Avoid unrelated changes; add tests when
  needed; run relevant checks; fix issues introduced by the change. Report what
  changed, files modified, verification, and remaining issues. Do not perform
  destructive actions, deployments, or external side effects without approval.
