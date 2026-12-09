module session

import files
import skills

// resolve_text_refs extracts @skill and @file references from raw user text,
// daemon-side, against the session workspace. It mirrors the TUI's mention
// semantics: an exact skill name wins over a file path, quoted paths may
// contain spaces, and file references must resolve to a regular file inside
// the workspace (absolute paths, traversal and symlink escapes rejected by
// files.resolve).
pub fn resolve_text_refs(text string, registry skills.Registry, root string) ([]string, []string) {
	return skill_refs_from(text, registry), file_refs_from(text, registry, root)
}

fn skill_refs_from(text string, registry skills.Registry) []string {
	mut selected := []string{}
	for raw in text.split_any(' \t\r\n') {
		if !raw.starts_with('@') || raw.len < 2 {
			continue
		}
		mut name := raw[1..]
		for name.len > 0 && name[name.len - 1] in [`,`, `.`, `;`, `:`, `!`, `?`, `)`, `]`, `}`] {
			name = name[..name.len - 1]
		}
		if name != '' && registry.find(name) != none && name !in selected {
			selected << name
		}
	}
	return selected
}

fn mention_boundary(r rune) bool {
	return r == ` ` || r == `\t` || r == `\n` || r == `\r`
}

fn trim_file_reference(raw string, root string) string {
	mut candidate := raw
	for candidate != '' {
		if files.resolve(root, candidate) != none {
			return candidate
		}
		last := candidate[candidate.len - 1]
		if last !in [`,`, `.`, `;`, `:`, `!`, `?`, `)`, `]`, `}`] {
			break
		}
		candidate = candidate[..candidate.len - 1]
	}
	return candidate
}

fn file_refs_from(text string, registry skills.Registry, root string) []string {
	runes := text.runes()
	mut selected := []string{}
	mut seen := map[string]bool{}
	mut i := 0
	for i < runes.len {
		if runes[i] != `@` {
			i++
			continue
		}
		if i > 0 && !mention_boundary(runes[i - 1]) {
			i++
			continue
		}
		mut j := i + 1
		if j >= runes.len {
			break
		}
		mut raw := ''
		if runes[j] == `"` {
			j++
			start := j
			for j < runes.len && runes[j] != `"` {
				j++
			}
			if j >= runes.len {
				break
			}
			raw = runes[start..j].string()
			j++
		} else {
			start := j
			for j < runes.len && !mention_boundary(runes[j]) {
				j++
			}
			raw = runes[start..j].string()
		}
		i = j
		raw = trim_file_reference(raw, root)
		if raw == '' || registry.find(raw) != none {
			continue
		}
		path := files.resolve(root, raw) or { continue }
		if seen[path] {
			continue
		}
		seen[path] = true
		selected << path
	}
	return selected
}

fn resolve_explicit_file(root string, reference string) ?string {
	return files.resolve(root, reference)
}
