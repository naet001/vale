module files

import os
import time

fn temp_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vale-files-${name}-${time.now().unix_nano()}')
	os.mkdir_all(root) or { panic(err) }
	return root
}

fn test_parse_git_files_splits_nul_terminated_output() {
	got := parse_git_files('a.txt\x00dir/b.v\x00')
	assert got == ['a.txt', 'dir/b.v']
	assert parse_git_files('').len == 0
}

fn test_walk_skips_build_and_vcs_directories() {
	root := temp_root('walk')
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(os.join_path(root, 'src')) or { panic(err) }
	os.mkdir_all(os.join_path(root, 'node_modules')) or { panic(err) }
	os.mkdir_all(os.join_path(root, '.git')) or { panic(err) }
	os.write_file(os.join_path(root, 'README.md'), 'readme') or { panic(err) }
	os.write_file(os.join_path(root, 'src', 'main.v'), 'fn main() {}') or { panic(err) }
	os.write_file(os.join_path(root, 'node_modules', 'dep.js'), 'dep') or { panic(err) }
	os.write_file(os.join_path(root, '.git', 'config'), 'config') or { panic(err) }

	mut got := discover_walk(root)
	got.sort()
	assert got == ['README.md', 'src/main.v']
}

fn test_resolve_accepts_relative_files_and_rejects_escapes() {
	root := temp_root('resolve')
	outside := temp_root('resolve-outside')
	defer {
		os.rmdir_all(root) or {}
		os.rmdir_all(outside) or {}
	}
	os.mkdir_all(os.join_path(root, 'sub')) or { panic(err) }
	os.mkdir_all(os.join_path(root, '.git')) or { panic(err) }
	os.write_file(os.join_path(root, 'ok.txt'), 'ok') or { panic(err) }
	os.write_file(os.join_path(root, 'sub', 'nested.txt'), 'nested') or { panic(err) }
	os.write_file(os.join_path(root, '.git', 'config'), 'config') or { panic(err) }
	os.write_file(os.join_path(outside, 'secret.txt'), 'secret') or { panic(err) }

	assert resolve(root, 'ok.txt') or { '' } == 'ok.txt'
	assert resolve(root, './sub/nested.txt') or { '' } == 'sub/nested.txt'
	assert resolve(root, '') == none
	assert resolve(root, '/etc/passwd') == none
	assert resolve(root, '../ok.txt') == none
	assert resolve(root, 'sub/../../ok.txt') == none
	assert resolve(root, '.git/config') == none
	assert resolve(root, 'missing.txt') == none
	assert resolve(root, 'sub') == none

	link := os.join_path(root, 'link.txt')
	os.symlink(os.join_path(outside, 'secret.txt'), link) or { panic(err) }
	assert resolve(root, 'link.txt') == none
}

fn test_discover_returns_sorted_unique_paths() {
	root := temp_root('discover')
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(root, 'b.txt'), 'b') or { panic(err) }
	os.write_file(os.join_path(root, 'a.txt'), 'a') or { panic(err) }

	got := discover(root)
	assert got == ['a.txt', 'b.txt']
}
