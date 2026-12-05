module tools

import os
import provider
import time

fn temp_test_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn test_tool_read_returns_file_contents() {
	dir := temp_test_dir('read')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'hello vale') or { panic(err) }

	result := tool_read(path)
	assert result.name == 'read'
	assert result.content == 'hello vale'
}

fn test_tool_read_missing_file_is_an_error_result() {
	result := tool_read('/definitely/not/here.txt')
	assert result.name == 'read'
	assert result.content.starts_with('error:')
}

fn test_tool_write_creates_parent_directories() {
	dir := temp_test_dir('write')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'nested', 'deep', 'note.txt')

	result := tool_write(path, 'written by vale')
	assert result.content.contains('wrote 15 bytes')
	assert os.read_file(path) or { '' } == 'written by vale'
}

fn test_tool_edit_replaces_one_occurrence() {
	dir := temp_test_dir('edit')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'alpha beta gamma') or { panic(err) }

	result := tool_edit(path, 'beta', 'BETA')
	assert result.name == 'edit'
	assert result.content == 'edited ${path} (4 -> 4 bytes)'
	assert os.read_file(path) or { '' } == 'alpha BETA gamma'
}

fn test_tool_edit_allows_deleting_text() {
	dir := temp_test_dir('edit-delete')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'keep this\nremove me\nkeep that\n') or { panic(err) }

	result := tool_edit(path, 'remove me\n', '')
	assert result.name == 'edit'
	assert result.content.starts_with('edited ')
	assert os.read_file(path) or { '' } == 'keep this\nkeep that\n'
}

fn test_tool_edit_requires_existing_file() {
	result := tool_edit('/definitely/not/here.txt', 'a', 'b')
	assert result.name == 'edit'
	assert result.content.starts_with('error:')
}

fn test_tool_edit_rejects_empty_old_string() {
	result := tool_edit('note.txt', '', 'b')
	assert result.name == 'edit'
	assert result.content == 'error: old_string is required'
}

fn test_tool_edit_rejects_identical_strings() {
	result := tool_edit('note.txt', 'same', 'same')
	assert result.content == 'error: old_string and new_string are identical'
}

fn test_tool_edit_rejects_missing_match() {
	dir := temp_test_dir('edit-missing')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'alpha beta') or { panic(err) }

	result := tool_edit(path, 'gamma', 'delta')
	assert result.content.contains('not found')
	assert os.read_file(path) or { '' } == 'alpha beta'
}

fn test_tool_edit_rejects_ambiguous_match() {
	dir := temp_test_dir('edit-ambiguous')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'same same') or { panic(err) }

	result := tool_edit(path, 'same', 'different')
	assert result.content.contains('appears 2 times')
	assert os.read_file(path) or { '' } == 'same same'
}

fn test_execute_tool_dispatches_edit() {
	dir := temp_test_dir('edit-dispatch')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'edit dispatch works') or { panic(err) }

	result := execute_tool(provider.ToolCall{
		id:       'call_edit'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'edit'
			arguments: '{"path":"${path}","old_string":"edit","new_string":"Edit"}'
		}
	})
	assert result.name == 'edit'
	assert result.content.starts_with('edited ')
	assert os.read_file(path) or { '' } == 'Edit dispatch works'
}

fn test_execute_tool_requires_new_string_for_edit() {
	dir := temp_test_dir('edit-no-new')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'unchanged') or { panic(err) }

	result := execute_tool(provider.ToolCall{
		id:       'call_edit_missing'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'edit'
			arguments: '{"path":"${path}","old_string":"unchanged"}'
		}
	})
	assert result.name == 'edit'
	assert result.content == 'error: new_string is required'
	assert os.read_file(path) or { '' } == 'unchanged'
}

fn test_tool_bash_returns_output() {
	result := tool_bash('echo hi')
	assert result.name == 'bash'
	assert result.content.trim_space() == 'hi'
}

fn test_tool_bash_reports_exit_code() {
	result := tool_bash('exit 3')
	assert result.content.contains('exit code 3')
}

fn test_tool_bash_times_out() {
	result := tool_bash_with_timeout('sleep 5', 1)
	assert result.content.contains('exit code 124')
}

fn test_execute_tool_dispatches_json_arguments() {
	dir := temp_test_dir('dispatch')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'dispatch works') or { panic(err) }

	result := execute_tool(provider.ToolCall{
		id:       'call_1'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'read'
			arguments: '{"path":"${path}"}'
		}
	})
	assert result.name == 'read'
	assert result.content == 'dispatch works'
}

fn test_execute_tool_rejects_invalid_arguments() {
	result := execute_tool(provider.ToolCall{
		id:       'call_2'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'read'
			arguments: 'not json'
		}
	})
	assert result.content.starts_with('error: invalid arguments')
}

fn test_truncate_output_caps_long_output() {
	long := 'x'.repeat(tool_output_limit + 10)
	result := truncate_output(long)
	assert result.len > tool_output_limit
	assert result.contains('output truncated')
}

fn test_all_tool_defs_lists_four_tools() {
	defs := all_tool_defs()
	assert defs.len == 4
	mut names := []string{}
	for def in defs {
		names << def.function.name
	}
	assert names == ['read', 'write', 'edit', 'bash']
}
