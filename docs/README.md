# vale documentation

vale is an interactive terminal coding agent written in V. It sends a
conversation to an OpenAI-compatible `/chat/completions` endpoint, lets the
model call four tools (`read`, `write`, `edit`, `bash`), and shows the whole
exchange in a TUI built with [bobatea](https://git.catkin.dev/tauraamui/bobatea).

There is one binary and one conversation; responses stream as they arrive and
there is no plugin system. Configuration is an optional TOML file plus
environment variables. Diagnostics can be written to a file for debugging.

## Guides

| Document | What it covers |
| --- | --- |
| [architecture.md](architecture.md) | Components, the turn loop, logging, and how the TUI runs a turn |
| [commands.md](commands.md) | The slash-command palette, `/new`, `/init`, and `/help` |
| [mentions.md](mentions.md) | The unified `@` palette for project files and skills |
| [skills.md](skills.md) | Skill discovery, `@skill-name`, and `read_skill` |
| [shell.md](shell.md) | User-run `!` and `!!` shell commands and context injection |
| [tools.md](tools.md) | Tool behavior, schemas, limits, and failure handling |
| [modes.md](modes.md) | Plan/build modes and the read-only guarantee |
| [configuration.md](configuration.md) | TOML file, environment variables, logging, and provider setup |
| [development.md](development.md) | Build, test, layout, manual TUI checks, and debugging |

## The short version

1. `main.v` loads configuration, creates the agent, and starts the bobatea
   program.
2. `ui.v` collects input, draws the streaming transcript, and dispatches a turn
   in the background.
3. `agent/` owns the message history and loops: ask the model, execute any
   requested tools, send the results back, repeat until the model answers or
   `VALE_MAX_STEPS` is reached. It also consumes steering messages and checks
   for cancellation.
4. `provider/` performs the streaming HTTP request and assembles the reply.
5. `tools/` implements and describes the four tools.
6. `render/` converts markdown into styled runs for the transcript.
7. `logging/` writes optional diagnostics to a file without disturbing the TUI.
8. `commands/` holds the slash-command registry, fuzzy matcher, and `/init`
   prompt; the UI owns execution.
9. `shell/` runs user-typed `!` / `!!` commands and caps their output; the UI
   decides whether the result enters model context.
10. `files/` discovers project files for the `@` mention palette and validates
    referenced paths; the agent preloads their contents.

Read [architecture.md](architecture.md) next.
