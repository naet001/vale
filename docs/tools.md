# Tools

vale exposes five tools to the model. Each tool has a JSON schema in the
request, and each call is executed locally by `tools/tools.v`. Tool failures are not
fatal: they are returned to the model as text beginning with `error:`.

`read_skill` is available in both plan and build mode. It reads skills discovered
from immediate subdirectories of `~/.agents/skills/`; supporting-file paths are
relative to the named skill directory and cannot escape it. Its result is retained
in model history, while the TUI displays only the tool call.

Tool results are capped at **64 KiB**. Longer output is cut and followed by:

```
[output truncated at 65536 bytes]
```

## `read`

Reads a file and returns its contents.

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `path` | string | yes | File to read |

Behavior:

- Relative paths resolve against the directory vale was started in.
- The whole file is read; there are no line ranges.
- Missing files and permission errors become `error: ...` tool results.
- Large files are truncated at the output cap.

## `write`

Writes a file, creating parent directories as needed.

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `path` | string | yes | File to write |
| `content` | string | yes | Full contents |

Behavior:

- Existing files are overwritten completely. There is no append mode; use
  `edit` for targeted replacements.
- Parent directories are created with `mkdir_all` when they do not exist.
- Success is reported as `wrote N bytes to PATH`.
- Empty `content` is allowed and produces an empty file.
- This tool is not offered in plan mode, and plan mode refuses it even if the
  model requests it.

## `edit`

Replaces one exact occurrence of a string in an existing file.

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `path` | string | yes | File to edit |
| `old_string` | string | yes | Exact text to replace; must occur exactly once |
| `new_string` | string | yes | Replacement text; may be empty to delete |

Behavior:

- The file must already exist. `edit` never creates a file; use `write` for
  that.
- Matching is byte-exact, so whitespace, indentation, and line endings must
  match the file.
- `old_string` must occur exactly once. Zero matches and multiple matches both
  return an `error: ...` result and leave the file unchanged; include more
  surrounding context to disambiguate.
- Only the matched text is replaced; the rest of the file is preserved.
- An empty `new_string` deletes the matched text.
- `old_string` and `new_string` must differ.
- Success is reported as `edited PATH (N -> M bytes)`.
- This tool is not offered in plan mode, and plan mode refuses it even if the
  model requests it.

## `bash`

Runs a shell command through `sh -c` and returns its output.

| Argument | Type | Required | Meaning |
| --- | --- | --- | --- |
| `command` | string | yes | Shell command |

Behavior:

- stdout and stderr are combined (`2>&1`).
- A zero exit code returns the output unchanged.
- A non-zero exit code prefixes the output with `exit code N`.
- Commands are killed after **30 seconds** when a `timeout` or `gtimeout`
  binary is found on `PATH`. If neither exists, the command runs without a
  timeout. This keeps vale portable at the cost of a weaker guarantee.
- Large output is truncated at the output cap.
- There is no approval prompt in build mode. The command runs immediately.

### Plan mode

The same `bash` tool is offered, but plan mode uses a different executor:

- No shell. The command string is split into arguments and executed directly
  with `os.exec`, so there is no injection surface. Pipes, redirects,
  separators, globs, and variable expansion are unavailable; unquoted `|`, `&`,
  `;`, `<`, and `>` are rejected.
- Only an allowlisted set of read-only commands runs: `ls`, `cat`, `head`,
  `tail`, `wc`, `pwd`, `stat`, `file`, `tree`, `du`, `df`, `find`, `grep`, `rg`,
  `fd`, `git`, `jq`, `sort`, `cut`, `tr`, `column`, `nl`, `basename`, `dirname`,
  `realpath`, `readlink`, `which`, `diff`, `cmp`, checksum tools, `strings`,
  `tac`, `rev`, `fold`, `paste`, `join`, `comm`, `pgrep`, `uname`, `whoami`,
  `id`, `groups`, `echo`, `printf`, and `date`.
- Per-command guards block argument-level writes and execution. For example,
  `find -delete`/`-exec`, `git checkout`, `git branch <name>`, `git diff
  --output`, `git diff --ext-diff`, `git grep -O`, `sort -o`, `tree -o`,
  `date -s`, `rg --pre`, and `fd --exec` are refused.
- `git` runs with `GIT_OPTIONAL_LOCKS=0`, `--no-pager`, and
  `--no-ext-diff --no-textconv` (`--no-textconv` only for `blame`) so it cannot
  refresh the index, start a pager, or invoke a configured external diff driver.
  `git remote` is limited to listing URLs or resolving a configured URL;
  `git remote show` is blocked because it may contact a remote. `rg` always
  gets `--no-config`.
- Unsafe commands return `error: ...` and never run. There are no pipes, so the
  model calls the tool again or uses `read` for the next step.

The allowlist is a guardrail, not a sandbox. It blocks destructive commands and
shell injection, but a repository can still influence a tool through its own
configuration.

## Dispatch

The model returns tool calls as JSON arguments:

```json
{
  "id": "call_abc",
  "type": "function",
  "function": {
    "name": "read",
    "arguments": "{\"path\":\"main.v\"}"
  }
}
```

`execute_tool` decodes `arguments` into `map[string]string`, dispatches on the
function name, and returns a `ToolResult`. Invalid JSON or an unknown tool name
becomes an error result rather than a crash. The result is appended to the
conversation with the call's `id` so the next request is well-formed.

Plan mode uses `execute_plan_tool` instead. It rejects every name except `read`
and `bash`, and routes `bash` through the no-shell allowlist described above.
Build-mode `bash` continues to use `sh -c`.

## Schemas

The schemas sent to the provider live next to the implementations:

- `read_tool_def()`
- `write_tool_def()`
- `edit_tool_def()`
- `bash_tool_def()`
- `read_skill_tool_def()`
- `all_tool_defs()`

`tool_defs_for(mode)` selects which set is sent: `tools.plan_tool_defs()` returns
`read`, `read_skill`, and `bash` in plan mode, and `tools.all_tool_defs()` returns
all five in build mode. Keeping the schemas beside the code means adding a tool
requires changing one file (plus its tests).
