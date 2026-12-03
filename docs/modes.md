# Modes

vale has two modes. The current mode is shown in the header (`[PLAN]` or
`[BUILD]`) and at the start of the bottom status line. It is switched with
`Tab`. Terminals report Tab as `Ctrl+I`, so both spellings toggle the mode.
Use `Alt+Tab` to cycle the reasoning effort; this does not change the mode.

The mode affects two things: the system prompt sent to the model and the set of
tools offered in the request. The transcript and the model history carry over
unchanged when you switch.

## Plan mode

Plan mode is for inspection and planning. It is read-only.

- The only tool offered to the model is `read`.
- The system prompt tells the model to inspect the project and produce a short,
  concrete plan, and that it cannot write files or run commands.
- As a second layer of defense, the agent refuses to execute any non-`read`
  tool call in plan mode, even if a model returns one anyway. The refusal is
  returned as a tool result:

  ```
  error: tool write is not available in plan mode
  ```

- Nothing in plan mode touches the filesystem except reading files.

The read-only guarantee is therefore enforced twice: the dangerous tools are
absent from the API request, and the executor rejects them.

## Build mode

Build mode is the default. It is for making changes.

- `read`, `write`, and `bash` are all offered.
- The system prompt tells the model to inspect files, make changes, verify its
  work, and keep replies short.
- `write` and `bash` execute immediately. There is no approval prompt and no
  dry-run step. In particular, a `bash` call can do anything the user's shell
  can do.

Run vale in a directory you are willing to modify, and prefer plan mode when
you only want analysis.

## Switching

```
Tab          plan → build → plan → …
Alt+Tab      cycle configured reasoning effort
```

Effort levels and the startup default are set in the config file. A new effort
value applies to the next model request, including the next request in a running
turn, and Vale saves the selection for later runs. See
[configuration](configuration.md#precedence) for details.

Switching does not reset anything:

- the visual transcript stays on screen,
- `Agent.messages` keeps the full conversation, including earlier tool calls
  and results,
- the next turn rewrites `messages[0]` with the system prompt for the new mode
  and offers that mode's tools.

A turn that is already running keeps the mode it started with. If you press
`Tab` while the spinner is active, the toggle applies to the next turn. Steering
messages typed during the turn are seen by that same turn, under its original
mode.

## Prompt text

The prompts are intentionally short. They live in `system_prompt(mode)` in
`agent.v`:

- **plan** — "You are vale, a coding agent running in PLAN mode. Inspect
  the project with the read tool and produce a clear, step-by-step plan. You
  cannot write files or run commands in plan mode. Do not claim you made
  changes. Keep the plan short and concrete."
- **build** — "You are vale, a coding agent running in BUILD mode. Use read
  to inspect files, write to create or edit files, and bash to run commands.
  Work in small steps and verify your changes. Keep replies short."
