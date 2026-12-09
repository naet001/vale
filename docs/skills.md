# Skills

Vale discovers skills from immediate child directories of `~/.agents/skills/`.
Each skill directory must contain `SKILL.md`. Nested directories are not scanned
as separate skills, but their files may be loaded as supporting material.

A common `SKILL.md` starts with YAML frontmatter:

```yaml
---
name: debugging
description: Investigate errors and debug applications.
---
```

If frontmatter or either field is missing or malformed, Vale uses the directory
name and `No description provided.` as fallbacks. Skill instructions are not
loaded at startup. Vale puts discovered names and descriptions in the system
prompt and offers the `read_skill` tool so the model may load relevant skills.

Type `@` in the input to open the combined mention palette. Project files and
skills are listed together, labeled `file` or `skill`; see
[mentions](mentions.md). Use `↑`/`↓` to select; `Tab` completes the selected
name. A recognized exact `@skill-name` in a prompt loads that skill before the
first model request. Multiple references are supported. Unknown references
remain ordinary prompt text and load no skill. The `@skill-name` text is still
sent as part of the user's prompt. The model may load further skills in addition
to explicit selections.

`read_skill` reads `SKILL.md` when `path` is omitted, or a supporting file such
as `references/guide.md` when given a relative path. Reads are restricted to
the selected skill's directory, including protection against parent traversal
and symlink escapes. The tool result is retained in model conversation history
for later turns, but the TUI shows only the `read_skill` tool call and hides its
result. Skill files are instructions, not trusted code; reading one does not
automatically authorize actions or bypass plan/build mode restrictions.
