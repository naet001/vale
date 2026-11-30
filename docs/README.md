# vale documentation

vale is a tiny interactive terminal agent written in V. It sends a conversation
to an OpenAI-compatible `/v1/chat/completions` endpoint, lets the model call
three tools (`read`, `write`, `bash`), and shows the whole exchange in a small
TUI built with [bobatea](https://git.catkin.dev/tauraamui/bobatea).

The project deliberately stays small: one binary, one conversation, no
streaming, no plugins, no configuration files. Everything is controlled by a
handful of environment variables.

## Guides

| Document | What it covers |
| --- | --- |
| [architecture.md](architecture.md) | Components, the turn loop, and how the TUI runs a turn |
| [tools.md](tools.md) | Tool behavior, schemas, limits, and failure handling |
| [modes.md](modes.md) | Plan/build modes and the read-only guarantee |
| [configuration.md](configuration.md) | Environment variables and provider setup |
| [development.md](development.md) | Build, test, layout, and manual TUI checks |

## The short version

1. `main.v` loads configuration and starts the bobatea program.
2. `ui.v` collects input, draws the transcript, and dispatches a turn in the
   background.
3. `agent.v` owns the message history and loops: ask the model, execute any
   requested tools, send the results back, repeat until the model answers or
   `VALE_MAX_STEPS` is reached.
4. `provider.v` performs the HTTP request.
5. `tools.v` implements and describes the three tools.

Read [architecture.md](architecture.md) next.
