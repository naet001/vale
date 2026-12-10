# Tools (daemon v1)

The daemon agent (`daemon/agent/`) offers the model these tools. Tool
arguments decode into `map[string]string`; schemas support string properties
only. Tool failures return to the model as `error: ...` text; provider or
network failures end the run.

| Tool | Approval | Notes |
| --- | --- | --- |
| `read` | no | Read a file (via `tools/`, workspace = daemon user's home). Output capped at 64 KiB. |
| `fetch` | no | Read-only web fetch of an http/https URL; body capped at 64 KiB. |
| `create_schedule` / `list_schedules` / `delete_schedule` | no | Manage cron schedules in SQLite. `create_schedule` stores `next_fire=0`; the daemon tick resolves it via the scheduler (invalid expressions are disabled with a warning). |
| `remember_fact` / `forget_fact` | no | Explicit long-term facts, injected into the system prompt every turn. |
| `write` | **yes** | Write a file, creating parent directories. Parks the run in `awaiting_approval` until approved/rejected or the approval deadline (default 24h) drops it. |
| `bash` | **yes** | `sh -c` via `tools/`, stderr merged, 30s timeout, 64 KiB output cap. Same approval parking as `write`. |

Each approval-gated call is approved individually: if the model calls
`bash` again in a later step, it parks again. Rejection injects an
`error: the user rejected this ...` tool result so the model can adapt
instead of retrying blindly.

The `tools/` package also still implements `edit`, `read_skill`, and the
plan-mode read-only `bash` allowlist from the coding-agent era; the daemon
agent does not expose those tool definitions in v1.
