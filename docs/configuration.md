# Configuration

vale is configured entirely through environment variables, read once at
startup. There is no configuration file.

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `VALE_API_KEY` | yes* | — | Bearer token for the API |
| `OPENAI_API_KEY` | fallback | — | Used when `VALE_API_KEY` is unset |
| `VALE_MODEL` | yes | — | Model name sent in each request |
| `VALE_BASE_URL` | no | `https://api.openai.com/v1` | Base URL of the API |
| `VALE_MAX_STEPS` | no | `20` | Maximum model round trips per turn |

\* At least one of `VALE_API_KEY` or `OPENAI_API_KEY` must be set and non-empty.
Local servers often ignore the key, but vale still requires a placeholder.

## Validation

Startup fails with a one-line error and exit code 1 when:

- no API key is set,
- `VALE_MODEL` is empty,
- `VALE_MAX_STEPS` is not a number,
- `VALE_MAX_STEPS` is less than 1.

Trailing slashes are stripped from `VALE_BASE_URL`.

## OpenAI

```sh
export VALE_API_KEY=sk-...
export VALE_MODEL=gpt-4o-mini
./vale
```

## Other OpenAI-compatible servers

Point `VALE_BASE_URL` at the server's `/v1` root. The endpoint vale calls is
`${VALE_BASE_URL}/chat/completions`.

```sh
export VALE_BASE_URL=http://localhost:11434/v1
export VALE_API_KEY=local
export VALE_MODEL=qwen2.5-coder
./vale
```

The server must support:

- `POST /chat/completions`,
- the `tools` / `tool_calls` fields,
- `role: "tool"` messages with `tool_call_id`.

A server that ignores tools may still answer plain questions, but it cannot use
vale's read/write/bash loop.

## `VALE_MAX_STEPS`

One step is one request to the model. A step that requests tools is followed by
another step that sends the results back. The limit prevents runaway loops.

- Low values (for example `4`) make vale stop quickly on multi-file tasks.
- The default `20` is enough for small edits and test runs.
- When the limit is reached, the turn ends with
  `stopped after N steps` and any completed tool steps are still shown.

## Conversation state

Nothing is written to disk. The conversation, transcript, and mode reset when
vale exits. Starting vale in a different directory changes the working
directory for relative paths and shell commands, but not any stored state.
