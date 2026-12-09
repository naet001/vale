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

fn test_read_reference_uses_the_read_tool_policy() {
	dir := temp_test_dir('read-ref')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'reference contents') or { panic(err) }

	result := read_reference(path)
	assert result.name == 'read'
	assert result.content == 'reference contents'
	assert read_reference(os.join_path(dir, 'missing.txt')).content.starts_with('error:')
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

fn test_all_tool_defs_lists_skill_reader_and_project_tools() {
	defs := all_tool_defs()
	assert defs.len == 5
	assert defs[1].function.name == 'read_skill'
	mut names := []string{}
	for def in defs {
		names << def.function.name
	}
	assert names == ['read', 'read_skill', 'write', 'edit', 'bash']
}

fn test_plan_tool_defs_offers_read_skill_and_bash() {
	defs := plan_tool_defs()
	assert defs.len == 3
	assert defs[0].function.name == 'read'
	assert defs[1].function.name == 'read_skill'
	assert defs[2].function.name == 'bash'
}

fn plan_tokens(command string) []string {
	return tokenize_plan_command(command) or { panic(err) }
}

fn plan_token_error(command string) string {
	tokenize_plan_command(command) or { return err.msg() }
	return ''
}

fn plan_problem(argv []string) string {
	problem := plan_command_error(argv) or { return '' }
	return problem
}

fn test_tokenize_plan_command_handles_quotes_and_escapes() {
	assert plan_tokens('grep "a b" \'c d\' plain') == ['grep', 'a b', 'c d', 'plain']
	assert plan_tokens('rg "a;b"') == ['rg', 'a;b']
	assert plan_tokens('grep a\\|b') == ['grep', 'a|b']
}

fn test_tokenize_plan_command_rejects_unquoted_operators() {
	assert plan_token_error('ls | head').contains('shell operators')
	assert plan_token_error('echo hi > out').contains('shell operators')
	assert plan_token_error('ls; rm x').contains('shell operators')
	assert plan_token_error('a && b').contains('shell operators')
	assert plan_token_error('"unterminated').contains('unterminated')
	assert plan_token_error('   ').contains('command is required')
}

fn test_plan_allowlist_accepts_read_only_commands() {
	assert plan_problem(['ls', '-la']) == ''
	assert plan_problem(['git', 'status']) == ''
	assert plan_problem(['git', 'log', '--oneline']) == ''
	assert plan_problem(['git', 'branch', '--list']) == ''
	assert plan_problem(['find', '.', '-name', '*.v']) == ''
	assert plan_problem(['rg', '--no-config', 'plan']) == ''
}

fn test_plan_allowlist_rejects_destructive_commands() {
	assert plan_problem(['rm', '-rf', 'x']).contains('not allowed')
	assert plan_problem(['bash', '-c', 'x']).contains('not allowed')
	assert plan_problem(['/bin/ls']).contains('bare name')
	assert plan_problem(['find', '.', '-delete']).contains('find option')
	assert plan_problem(['find', '.', '-exec', 'rm', '{}', ';']).contains('find option')
	assert plan_problem(['git', 'checkout', 'main']).contains('not allowed')
	assert plan_problem(['git', 'branch', 'new-branch']).contains('not allowed')
	assert plan_problem(['git', 'remote', 'show', 'origin']).contains('not allowed')
	assert plan_problem(['git', 'diff', '--output=out']).contains('git option')
	assert plan_problem(['git', 'diff', '--ext-diff']).contains('git option')
	assert plan_problem(['git', 'grep', '-O', 'less', 'x']).contains('git option')
	assert plan_problem(['xxd', 'in', 'out']).contains('not allowed')
	assert plan_problem(['ps', 'e']).contains('not allowed')
	assert plan_problem(['sort', '-o', 'out', 'in']).contains('sort option')
	assert plan_problem(['tree', '-o', 'out']).contains('tree option')
	assert plan_problem(['rg', '--pre', 'rm', 'x']).contains('rg option')
	assert plan_problem(['fd', '-x', 'rm']).contains('fd option')
	assert plan_problem(['date', '-s', '2020-01-01']).contains('date option')
}

fn test_plan_adjust_argv_hardens_git_and_rg() {
	git := plan_adjust_argv(['git', 'status'])
	assert git[0] == 'env'
	assert 'GIT_OPTIONAL_LOCKS=0' in git
	assert '--no-pager' in git
	blame := plan_adjust_argv(['git', 'blame', 'file.v'])
	assert '--no-textconv' in blame
	rg := plan_adjust_argv(['rg', 'foo'])
	assert rg == ['rg', '--no-config', 'foo']
}

fn test_tool_bash_plan_runs_allowed_command_without_shell() {
	result := tool_bash_plan('echo plan-safe')
	assert result.name == 'bash'
	assert result.content.trim_space() == 'plan-safe'
}

fn test_tool_bash_plan_refuses_shell_redirection() {
	dir := temp_test_dir('plan-bash-redirect')
	defer {
		os.rmdir_all(dir) or {}
	}
	out := os.join_path(dir, 'out.txt')
	result := tool_bash_plan('echo hi > ${out}')
	assert result.content.starts_with('error:')
	assert result.content.contains('shell operators')
	assert !os.exists(out)
}

fn test_tool_bash_plan_refuses_unsafe_command() {
	result := tool_bash_plan('rm -rf /tmp/vale-plan-should-not-exist')
	assert result.content.starts_with('error:')
	assert result.content.contains('not allowed')
}

fn test_execute_tool_ctx_resolves_relative_paths_in_workspace() {
	dir := temp_test_dir('ctx-relative')
	defer {
		os.rmdir_all(dir) or {}
	}
	ctx := ExecContext{
		workspace: dir
	}
	written := execute_tool_ctx(ctx, provider.ToolCall{
		id:       'call_ctx_write'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'write'
			arguments: '{"path":"nested/note.txt","content":"ctx contents"}'
		}
	})
	assert written.content.starts_with('wrote ')
	assert os.read_file(os.join_path(dir, 'nested', 'note.txt')) or { '' } == 'ctx contents'

	read := execute_tool_ctx(ctx, provider.ToolCall{
		id:       'call_ctx_read'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'read'
			arguments: '{"path":"nested/note.txt"}'
		}
	})
	assert read.content == 'ctx contents'
}

fn test_execute_tool_ctx_bash_runs_in_workspace() {
	dir := temp_test_dir('ctx-bash')
	defer {
		os.rmdir_all(dir) or {}
	}
	ctx := ExecContext{
		workspace: dir
	}
	result := execute_tool_ctx(ctx, provider.ToolCall{
		id:       'call_ctx_bash'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'bash'
			arguments: '{"command":"pwd"}'
		}
	})
	assert result.content.trim_space() == os.real_path(dir)
}

fn test_execute_plan_tool_ctx_runs_in_workspace_without_shell() {
	dir := temp_test_dir('ctx-plan-bash')
	defer {
		os.rmdir_all(dir) or {}
	}
	ctx := ExecContext{
		workspace: dir
	}
	result := execute_plan_tool_ctx(ctx, provider.ToolCall{
		id:       'call_ctx_plan'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'bash'
			arguments: '{"command":"pwd"}'
		}
	})
	assert result.content.trim_space() == os.real_path(dir)
}

fn test_execute_plan_tool_gates_tools() {
	blocked := execute_plan_tool(provider.ToolCall{
		id:       'call_plan_write'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'write'
			arguments: '{"path":"x","content":"y"}'
		}
	})
	assert blocked.content.contains('not available in plan mode')

	allowed := execute_plan_tool(provider.ToolCall{
		id:       'call_plan_bash'
		typ:      'function'
		function: provider.FunctionCall{
			name:      'bash'
			arguments: '{"command":"echo plan-dispatch"}'
		}
	})
	assert allowed.content.trim_space() == 'plan-dispatch'
}
