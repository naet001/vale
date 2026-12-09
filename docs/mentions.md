# Files and skills: `@` mentions

Typing `@` in the input opens one fuzzy palette for project files and skills.
Use `↑`/`↓` to move, `Tab` to complete, and `Enter` to complete and add a
trailing space. `Esc` clears the input. The palette is suppressed when the line
is a `!` or `!!` shell command.

Rows are labeled `file` or `skill`. An empty query lists project files first,
then skills; typing filters both. A skill is referenced as `@skill-name`, with
the same exact-name matching described in [skills](skills.md). A file is
referenced as `@relative/path`; a path containing whitespace is completed as
`@"relative/path with spaces"`.

## Which files are listed

The index uses `git ls-files --cached --others --exclude-standard`, so tracked
files and untracked files that are not ignored are offered. Outside a git work
tree, or when git is unavailable, vale falls back to a bounded recursive walk
that skips `.git`, `node_modules`, `.build`, `target`, `dist`, and similar
directories. Paths are relative to the directory where vale was started, sorted,
and capped at 20,000 entries.

The index is loaded in the background the first time `@` opens the palette; the
palette still shows skills while it is loading. Opening the palette again
refreshes a stale index after two seconds.

## What a reference does

When a prompt is submitted, vale resolves each unquoted or quoted `@path` token.
Only regular files below the startup directory are accepted. Absolute paths,
`..`, the `.git` directory, and symlinks that escape the working directory are
rejected and left as ordinary prompt text. A token that exactly names a skill
keeps its skill meaning.

For every resolved file, the agent preloads a synthetic `read` tool call and its
result before the first model request, just like an explicitly selected skill.
The transcript shows the normal `Read (path)` row and its output. This works in
both plan and build mode because `read` is available in both.

- Duplicate references are collapsed.
- At most 10 file references are loaded per turn.
- Each file is capped by the normal tool-output limit, 64 KiB.
- A file that disappears before the turn starts produces an error tool result
  rather than failing the turn.

The `@` text itself remains part of the user message. Files are not watched or
re-read after the preload; use the `read` tool or a new reference to see later
changes.
