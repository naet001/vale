module files

import os

// Upper bound on the size of the palette index. The cap keeps memory and fuzzy
// matching predictable in very large repositories; git output is sorted before
// truncation, so the first entries stay stable.
const max_index_files = 20000

// Directory names the fallback walk never descends into. Tracked files in these
// trees are still offered when git is available, because git controls that list.
const skipped_dirs = [
	'.git',
	'.hg',
	'.svn',
	'.build',
	'.cache',
	'.idea',
	'.vscode',
	'node_modules',
	'target',
	'dist',
	'build',
]

struct Walker {
mut:
	root  string
	files []string
}

fn (mut w Walker) visit(path string, entry os.WalkDirEntry) os.WalkDirAction {
	if _ := entry.err {
		return .proceed
	}
	if entry.is_dir {
		if entry.name in skipped_dirs {
			return .skip_dir
		}
		return .proceed
	}
	if entry.typ != .regular {
		return .proceed
	}
	if w.files.len >= max_index_files {
		return .stop
	}
	if rel := relative_to(w.root, path) {
		w.files << rel
	}
	return .proceed
}

fn with_separator(path string) string {
	if path.ends_with(os.path_separator) {
		return path
	}
	return path + os.path_separator
}

fn relative_to(root string, path string) ?string {
	prefix := with_separator(root)
	if path.len <= prefix.len {
		return none
	}
	if !path.starts_with(prefix) {
		return none
	}
	rel := path[prefix.len..]
	if rel == '' {
		return none
	}
	return rel
}

// discover returns project files relative to root. It asks git for tracked and
// untracked-but-not-ignored files, then falls back to a bounded walk when root
// is not a git work tree (or git is unavailable). Results are sorted and
// deduplicated.
pub fn discover(root string) []string {
	if root == '' {
		return []string{}
	}
	real_root := os.real_path(root)
	mut found := discover_git(real_root) or { discover_walk(real_root) }
	found.sort()
	mut unique := []string{cap: found.len}
	for path in found {
		if path == '' || (unique.len > 0 && unique[unique.len - 1] == path) {
			continue
		}
		unique << path
	}
	if unique.len > max_index_files {
		return unique[..max_index_files]
	}
	return unique
}

fn discover_git(root string) ?[]string {
	result := os.exec(['git', '-C', root, 'ls-files', '-z', '--cached', '--others', '--exclude-standard'])
	if result.exit_code != 0 {
		return none
	}
	return parse_git_files(result.output)
}

fn parse_git_files(output string) []string {
	mut found := []string{}
	for entry in output.split('\x00') {
		if entry != '' {
			found << entry
		}
	}
	return found
}

fn discover_walk(root string) []string {
	mut walker := Walker{
		root: root
	}
	os.walk_dir(root, walker.visit) or { return []string{} }
	return walker.files
}

// resolve returns a cleaned path relative to root when reference names a regular
// file that stays inside root. Absolute paths, parent traversal, and symlink
// escapes are rejected, as is the .git directory.
pub fn resolve(root string, reference string) ?string {
	if reference == '' || os.is_abs_path(reference) || reference.contains('\\') {
		return none
	}
	mut parts := []string{}
	for part in reference.split('/') {
		if part == '' || part == '.' {
			continue
		}
		if part == '..' || part == '.git' {
			return none
		}
		parts << part
	}
	if parts.len == 0 {
		return none
	}
	cleaned := parts.join('/')
	real_root := os.real_path(root)
	target := os.join_path(real_root, cleaned)
	if !os.is_file(target) {
		return none
	}
	canonical := os.real_path(target)
	if canonical != real_root && !canonical.starts_with(with_separator(real_root)) {
		return none
	}
	return cleaned
}
