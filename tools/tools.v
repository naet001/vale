module tools

import json2
import os
import provider
import skills

const tool_output_limit = 64 * 1024
const default_bash_timeout = 30

// Read-only commands that plan mode may run. The list is deliberately small and
// audited: every entry is executed directly through os.exec, never through a
// shell. Commands with argument-level write or exec paths are handled by
// plan_command_error below.
const plan_bash_allow = [
	'ls',
	'cat',
	'head',
	'tail',
	'wc',
	'pwd',
	'stat',
	'file',
	'tree',
	'du',
	'df',
	'find',
	'grep',
	'rg',
	'fd',
	'git',
	'jq',
	'sort',
	'cut',
	'tr',
	'column',
	'nl',
	'basename',
	'dirname',
	'realpath',
	'readlink',
	'which',
	'diff',
	'cmp',
	'md5sum',
	'sha1sum',
	'sha256sum',
	'base64',
	'strings',
	'tac',
	'rev',
	'fold',
	'paste',
	'join',
	'comm',
	'pgrep',
	'uname',
	'whoami',
	'id',
	'groups',
	'echo',
	'printf',
	'date',
]

pub struct ToolResult {
pub:
	name    string
	content string
}

// ExecContext carries the per-session execution environment for tools: the
// workspace relative paths resolve against, and optionally a pre-discovered
// skill registry. An empty workspace inherits the process working directory,
// which preserves the pre-daemon single-session behaviour.
pub struct ExecContext {
pub:
	workspace string
	registry  skills.Registry
}

fn resolve_workspace_path(ctx ExecContext, path string) string {
	if path == '' || ctx.workspace == '' || os.is_abs_path(path) {
		return path
	}
	return os.join_path(ctx.workspace, path)
}

// exec_argv runs argv directly (no shell) in the workspace when one is set,
// mirroring os.exec output/exit-code semantics with stderr merged in.
fn exec_argv(args []string, workspace string) (int, string) {
	if workspace == '' {
		res := os.exec(args)
		return res.exit_code, res.output
	}
	filename := os.find_abs_path_of_executable(args[0]) or { args[0] }
	mut proc := os.new_process(filename)
	proc.set_args(args[1..])
	proc.set_work_folder(workspace)
	proc.set_redirect_stdio_merged()
	proc.wait()
	code := proc.code
	output := proc.stdout_slurp()
	proc.close()
	return code, output
}

pub fn truncate_skill_output(content string) string {
	return truncate_output(content)
}

// read_reference reads a file selected through an @ mention. Validation of the
// path belongs to the caller; this only applies the same read and truncation
// policy as the read tool.
pub fn read_reference(path string) ToolResult {
	return tool_read_ctx(ExecContext{}, path)
}

pub fn read_reference_ctx(ctx ExecContext, path string) ToolResult {
	return tool_read_ctx(ctx, path)
}

fn truncate_output(s string) string {
	if s.len <= tool_output_limit {
		return s
	}
	return s[..tool_output_limit] + '\n[output truncated at ${tool_output_limit} bytes]'
}

fn shell_quote(s string) string {
	return "'" + s.replace("'", "'\\''") + "'"
}

fn timeout_prefix(seconds int) string {
	if _ := os.find_abs_path_of_executable('timeout') {
		return 'timeout ${seconds}'
	}
	if _ := os.find_abs_path_of_executable('gtimeout') {
		return 'gtimeout ${seconds}'
	}
	return ''
}

fn tool_read(path string) ToolResult {
	return tool_read_ctx(ExecContext{}, path)
}

fn tool_read_ctx(ctx ExecContext, path string) ToolResult {
	if path == '' {
		return ToolResult{
			name:    'read'
			content: 'error: path is required'
		}
	}
	data := os.read_file(resolve_workspace_path(ctx, path)) or {
		return ToolResult{
			name:    'read'
			content: 'error: ${err}'
		}
	}
	return ToolResult{
		name:    'read'
		content: truncate_output(data)
	}
}

fn tool_write(path string, content string) ToolResult {
	return tool_write_ctx(ExecContext{}, path, content)
}

fn tool_write_ctx(ctx ExecContext, path string, content string) ToolResult {
	if path == '' {
		return ToolResult{
			name:    'write'
			content: 'error: path is required'
		}
	}
	resolved := resolve_workspace_path(ctx, path)
	parent := os.dir(resolved)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent) or {
			return ToolResult{
				name:    'write'
				content: 'error: ${err}'
			}
		}
	}
	os.write_file(resolved, content) or {
		return ToolResult{
			name:    'write'
			content: 'error: ${err}'
		}
	}
	return ToolResult{
		name:    'write'
		content: 'wrote ${content.len} bytes to ${path}'
	}
}

fn tool_edit(path string, old_string string, new_string string) ToolResult {
	return tool_edit_ctx(ExecContext{}, path, old_string, new_string)
}

fn tool_edit_ctx(ctx ExecContext, path string, old_string string, new_string string) ToolResult {
	if path == '' {
		return ToolResult{
			name:    'edit'
			content: 'error: path is required'
		}
	}
	if old_string == '' {
		return ToolResult{
			name:    'edit'
			content: 'error: old_string is required'
		}
	}
	if old_string == new_string {
		return ToolResult{
			name:    'edit'
			content: 'error: old_string and new_string are identical'
		}
	}
	resolved := resolve_workspace_path(ctx, path)
	data := os.read_file(resolved) or {
		return ToolResult{
			name:    'edit'
			content: 'error: ${err}'
		}
	}
	occurrences := data.count(old_string)
	if occurrences == 0 {
		return ToolResult{
			name:    'edit'
			content: 'error: old_string not found in ${path}'
		}
	}
	if occurrences > 1 {
		return ToolResult{
			name:    'edit'
			content: 'error: old_string appears ${occurrences} times in ${path}; include more surrounding context to make it unique'
		}
	}
	updated := data.replace_once(old_string, new_string)
	os.write_file(resolved, updated) or {
		return ToolResult{
			name:    'edit'
			content: 'error: ${err}'
		}
	}
	return ToolResult{
		name:    'edit'
		content: 'edited ${path} (${old_string.len} -> ${new_string.len} bytes)'
	}
}

fn tool_bash_with_timeout(command string, seconds int) ToolResult {
	return tool_bash_ctx_with_timeout(ExecContext{}, command, seconds)
}

fn tool_bash_ctx_with_timeout(ctx ExecContext, command string, seconds int) ToolResult {
	if command == '' {
		return ToolResult{
			name:    'bash'
			content: 'error: command is required'
		}
	}
	prefix := timeout_prefix(seconds)
	wrapped := if prefix == '' {
		'sh -c ${shell_quote(command)} 2>&1'
	} else {
		'${prefix} sh -c ${shell_quote(command)} 2>&1'
	}
	exit_code, raw_output := exec_argv(['sh', '-c', wrapped], ctx.workspace)
	out := truncate_output(raw_output)
	if exit_code == 0 {
		return ToolResult{
			name:    'bash'
			content: out
		}
	}
	return ToolResult{
		name:    'bash'
		content: 'exit code ${exit_code}\n${out}'
	}
}

fn tool_bash(command string) ToolResult {
	return tool_bash_with_timeout(command, default_bash_timeout)
}

fn tool_bash_ctx(ctx ExecContext, command string) ToolResult {
	return tool_bash_ctx_with_timeout(ctx, command, default_bash_timeout)
}

fn plan_escapable(c u8) bool {
	return c == ` ` || c == `\t` || c == `\r` || c == `\n` || c == `'` || c == `"`
		|| c == `\\` || c == `|` || c == `&` || c == `;` || c == `<` || c == `>`
}

// tokenize_plan_command splits a command into argv with quote-aware grouping.
// No shell expansion is performed, and unquoted shell operators are rejected so
// the model gets a clear error instead of a confusing argument.
fn tokenize_plan_command(command string) ![]string {
	mut tokens := []string{}
	mut token := ''
	mut in_token := false
	mut quote := u8(0)
	mut i := 0
	for i < command.len {
		c := command[i]
		if quote == `'` {
			if c == `'` {
				quote = 0
			} else {
				token += command[i..i + 1]
			}
			i++
			continue
		}
		if quote == `"` {
			if c == `"` {
				quote = 0
			} else if c == `\\` && i + 1 < command.len {
				next := command[i + 1]
				if next == `"` || next == `\\` {
					token += command[i + 1..i + 2]
					i++
				} else {
					token += command[i..i + 1]
				}
			} else {
				token += command[i..i + 1]
			}
			i++
			continue
		}
		if c == `'` || c == `"` {
			quote = c
			in_token = true
			i++
			continue
		}
		if c == `\\` && i + 1 < command.len && plan_escapable(command[i + 1]) {
			token += command[i + 1..i + 2]
			in_token = true
			i += 2
			continue
		}
		if c == ` ` || c == `\t` || c == `\r` || c == `\n` {
			if in_token {
				tokens << token
				token = ''
				in_token = false
			}
			i++
			continue
		}
		if c == `|` || c == `&` || c == `;` || c == `<` || c == `>` {
			return error('shell operators are not supported in plan mode; run one command without pipes, redirects, or separators')
		}
		token += command[i..i + 1]
		in_token = true
		i++
	}
	if quote != 0 {
		return error('unterminated quote in command')
	}
	if in_token {
		tokens << token
	}
	if tokens.len == 0 {
		return error('command is required')
	}
	return tokens
}

fn git_branch_error(args []string) ?string {
	mut list_mode := false
	mut i := 0
	for i < args.len {
		arg := args[i]
		if arg == '-l' || arg == '--list' {
			list_mode = true
			i++
			continue
		}
		if arg in ['-a', '--all', '-r', '--remotes', '-v', '-vv', '--verbose', '--show-current',
			'--column', '--no-column', '--omit-empty'] {
			i++
			continue
		}
		if arg.starts_with('--sort=') || arg.starts_with('--format=') || arg.starts_with('--contains')
			|| arg.starts_with('--no-contains') || arg.starts_with('--merged')
			|| arg.starts_with('--no-merged') || arg.starts_with('--points-at') {
			i++
			continue
		}
		if list_mode && !arg.starts_with('-') {
			i++
			continue
		}
		return 'git branch argument `${arg}` is not allowed in plan mode'
	}
	return none
}

fn git_tag_error(args []string) ?string {
	mut list_mode := false
	mut i := 0
	for i < args.len {
		arg := args[i]
		if arg == '-l' || arg == '--list' {
			list_mode = true
			i++
			continue
		}
		if arg == '-n' || (arg.starts_with('-n') && arg.len > 2)
			|| arg in ['--column', '--no-column', '--omit-empty']
			|| arg.starts_with('--sort=') || arg.starts_with('--format=')
			|| arg.starts_with('--contains') || arg.starts_with('--no-contains')
			|| arg.starts_with('--merged') || arg.starts_with('--no-merged')
			|| arg.starts_with('--points-at') {
			i++
			continue
		}
		if list_mode && !arg.starts_with('-') {
			i++
			continue
		}
		return 'git tag argument `${arg}` is not allowed in plan mode'
	}
	return none
}

fn git_remote_error(args []string) ?string {
	if args.len == 0 {
		return none
	}
	if args.len == 1 && (args[0] == '-v' || args[0] == '--verbose') {
		return none
	}
	if args.len == 2 && args[0] == 'get-url' && !args[1].starts_with('-') {
		return none
	}
	return 'git remote arguments are not allowed in plan mode'
}

fn git_plan_error(args []string) ?string {
	if args.len == 0 {
		return 'git needs a read-only subcommand in plan mode'
	}
	for arg in args {
		if arg == '--output' || arg.starts_with('--output=') || arg.starts_with('--ext-diff')
			|| arg.starts_with('--textconv') {
			return 'git option `${arg}` is not allowed in plan mode'
		}
	}
	sub := args[0]
	rest := args[1..]
	if sub == 'grep' {
		for arg in rest {
			if arg == '-O' || (arg.starts_with('-O') && arg.len > 2) || arg == '--open-files-in-pager'
				|| arg.starts_with('--open-files-in-pager=') {
				return 'git option `${arg}` is not allowed in plan mode'
			}
		}
	}
	if sub in ['status', 'log', 'diff', 'show', 'blame', 'grep', 'rev-parse', 'ls-files', 'describe',
		'shortlog'] {
		return none
	}
	if sub == 'branch' {
		return git_branch_error(rest)
	}
	if sub == 'tag' {
		return git_tag_error(rest)
	}
	if sub == 'remote' {
		return git_remote_error(rest)
	}
	if sub == 'stash' {
		if rest.len > 0 && rest[0] == 'list' {
			return none
		}
		return 'git stash without `list` is not allowed in plan mode'
	}
	return 'git subcommand `${sub}` is not allowed in plan mode'
}

fn plan_command_error(argv []string) ?string {
	if argv.len == 0 {
		return 'command is required'
	}
	cmd := argv[0]
	if cmd.contains('/') {
		return 'command `${cmd}` must be a bare name resolved through PATH'
	}
	if cmd !in plan_bash_allow {
		return 'command `${cmd}` is not allowed in plan mode'
	}
	args := argv[1..]
	match cmd {
		'find' {
			for arg in args {
				if arg == '-exec' || arg == '-execdir' || arg == '-ok' || arg == '-okdir'
					|| arg == '-delete' || arg == '-fls' || arg == '-fprint'
					|| arg == '-fprint0' || arg == '-fprintf' {
					return 'find option `${arg}` is not allowed in plan mode'
				}
			}
		}
		'git' {
			if problem := git_plan_error(args) {
				return problem
			}
		}
		'rg' {
			for arg in args {
				if arg == '--pre' || arg.starts_with('--pre=') || arg == '--pre-glob'
					|| arg.starts_with('--pre-glob=') {
					return 'rg option `${arg}` is not allowed in plan mode'
				}
			}
		}
		'fd' {
			for arg in args {
				if arg == '-x' || arg == '-X' || arg == '--exec' || arg.starts_with('--exec=')
					|| arg == '--exec-batch' || arg.starts_with('--exec-batch=') {
					return 'fd option `${arg}` is not allowed in plan mode'
				}
			}
		}
		'sort' {
			for arg in args {
				if arg == '-o' || (arg.starts_with('-o') && arg.len > 2) || arg == '--output'
					|| arg.starts_with('--output=') {
					return 'sort option `${arg}` is not allowed in plan mode'
				}
			}
		}
		'tree' {
			for arg in args {
				if arg == '-o' || (arg.starts_with('-o') && arg.len > 2) || arg == '--output'
					|| arg.starts_with('--output=') {
					return 'tree option `${arg}` is not allowed in plan mode'
				}
			}
		}
		'date' {
			for arg in args {
				if arg == '-s' || arg.starts_with('--set') {
					return 'date option `${arg}` is not allowed in plan mode'
				}
			}
		}
		else {}
	}
	return none
}

// plan_adjust_argv hardens argv for the few commands that read config or write
// optional lock/index data. It never changes which command runs.
fn plan_adjust_argv(argv []string) []string {
	mut run := argv.clone()
	if run[0] == 'rg' {
		run.insert(1, '--no-config')
	}
	if run[0] == 'git' {
		mut git_args := ['git', '--no-pager']
		for arg in run[1..] {
			git_args << arg
		}
		if run.len > 1 {
			sub := run[1]
			if sub in ['diff', 'show', 'log'] {
				git_args.insert(3, '--no-ext-diff')
				git_args.insert(4, '--no-textconv')
			} else if sub == 'blame' {
				git_args.insert(3, '--no-textconv')
			}
		}
		run = ['env', 'GIT_OPTIONAL_LOCKS=0', 'GIT_PAGER=cat']
		for arg in git_args {
			run << arg
		}
	}
	return run
}

fn timeout_argv(seconds int) []string {
	if path := os.find_abs_path_of_executable('timeout') {
		return [path, '${seconds}']
	}
	if path := os.find_abs_path_of_executable('gtimeout') {
		return [path, '${seconds}']
	}
	return []
}

fn tool_bash_plan_with_timeout(command string, seconds int) ToolResult {
	return tool_bash_plan_ctx_with_timeout(ExecContext{}, command, seconds)
}

fn tool_bash_plan_ctx_with_timeout(ctx ExecContext, command string, seconds int) ToolResult {
	argv := tokenize_plan_command(command) or {
		return ToolResult{
			name:    'bash'
			content: 'error: ${err.msg()}'
		}
	}
	if problem := plan_command_error(argv) {
		return ToolResult{
			name:    'bash'
			content: 'error: ${problem}'
		}
	}
	mut run := plan_adjust_argv(argv)
	prefix := timeout_argv(seconds)
	for j in 0 .. prefix.len {
		run.insert(0, prefix[prefix.len - 1 - j])
	}
	exit_code, raw_output := exec_argv(run, ctx.workspace)
	out := truncate_output(raw_output)
	if exit_code == 0 {
		return ToolResult{
			name:    'bash'
			content: out
		}
	}
	return ToolResult{
		name:    'bash'
		content: 'exit code ${exit_code}\n${out}'
	}
}

fn tool_bash_plan(command string) ToolResult {
	return tool_bash_plan_with_timeout(command, default_bash_timeout)
}

fn tool_bash_plan_ctx(ctx ExecContext, command string) ToolResult {
	return tool_bash_plan_ctx_with_timeout(ctx, command, default_bash_timeout)
}

pub fn execute_tool(call provider.ToolCall) ToolResult {
	return execute_tool_ctx(ExecContext{}, call)
}

pub fn execute_tool_ctx(ctx ExecContext, call provider.ToolCall) ToolResult {
	args := json2.decode[map[string]string](call.function.arguments) or {
		return ToolResult{
			name:    call.function.name
			content: 'error: invalid arguments: ${err}'
		}
	}
	match call.function.name {
		'read_skill' {
			registry := if ctx.registry.root != '' { ctx.registry } else { skills.discover() }
			name := args['name'] or { '' }
			path := args['path'] or { '' }
			content := registry.read(name, path) or {
				return ToolResult{
					name:    'read_skill'
					content: 'error: ${err.msg()}'
				}
			}
			return ToolResult{
				name:    'read_skill'
				content: truncate_output(content)
			}
		}
		'read' {
			return tool_read_ctx(ctx, args['path'] or { '' })
		}
		'write' {
			return tool_write_ctx(ctx, args['path'] or { '' }, args['content'] or { '' })
		}
		'edit' {
			if 'new_string' !in args {
				return ToolResult{
					name:    'edit'
					content: 'error: new_string is required'
				}
			}
			path := args['path'] or { '' }
			old_string := args['old_string'] or { '' }
			new_string := args['new_string'] or { '' }
			return tool_edit_ctx(ctx, path, old_string, new_string)
		}
		'bash' {
			return tool_bash_ctx(ctx, args['command'] or { '' })
		}
		else {
			return ToolResult{
				name:    call.function.name
				content: 'error: unknown tool ${call.function.name}'
			}
		}
	}
}

// execute_plan_tool is the second layer of plan-mode enforcement: it rejects
// every tool except read and bash, and bash only runs read-only commands.
pub fn execute_plan_tool(call provider.ToolCall) ToolResult {
	return execute_plan_tool_ctx(ExecContext{}, call)
}

pub fn execute_plan_tool_ctx(ctx ExecContext, call provider.ToolCall) ToolResult {
	if call.function.name == 'read_skill' {
		return execute_tool_ctx(ctx, call)
	}
	if call.function.name != 'read' && call.function.name != 'bash' {
		return ToolResult{
			name:    call.function.name
			content: 'error: tool ${call.function.name} is not available in plan mode'
		}
	}
	args := json2.decode[map[string]string](call.function.arguments) or {
		return ToolResult{
			name:    call.function.name
			content: 'error: invalid arguments: ${err}'
		}
	}
	if call.function.name == 'read' {
		return tool_read_ctx(ctx, args['path'] or { '' })
	}
	return tool_bash_plan_ctx(ctx, args['command'] or { '' })
}

pub fn read_tool_def() provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        'read'
			description: 'Read a file from disk. Returns the file contents.'
			parameters:  provider.Schema{
				properties: {
					'path': provider.Property{
						typ:         'string'
						description: 'Path of the file to read.'
					}
				}
				required:   ['path']
			}
		}
	}
}

fn write_tool_def() provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        'write'
			description: 'Write a file to disk, creating parent directories and overwriting existing files.'
			parameters:  provider.Schema{
				properties: {
					'path':    provider.Property{
						typ:         'string'
						description: 'Path of the file to write.'
					}
					'content': provider.Property{
						typ:         'string'
						description: 'Full contents to write to the file.'
					}
				}
				required:   ['path', 'content']
			}
		}
	}
}

fn edit_tool_def() provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        'edit'
			description: 'Replace one exact occurrence of old_string in an existing file. old_string must appear exactly once; include enough surrounding context to make it unique. Use read before editing.'
			parameters:  provider.Schema{
				properties: {
					'path':       provider.Property{
						typ:         'string'
						description: 'Path of the file to edit.'
					}
					'old_string': provider.Property{
						typ:         'string'
						description: 'Exact text to replace. Must appear exactly once in the file.'
					}
					'new_string': provider.Property{
						typ:         'string'
						description: 'Replacement text. May be empty to delete the matched text.'
					}
				}
				required:   ['path', 'old_string', 'new_string']
			}
		}
	}
}

fn bash_tool_def() provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        'bash'
			description: 'Run a shell command and return its output. Commands time out after ${default_bash_timeout} seconds.'
			parameters:  provider.Schema{
				properties: {
					'command': provider.Property{
						typ:         'string'
						description: 'Shell command to run.'
					}
				}
				required:   ['command']
			}
		}
	}
}

pub fn read_skill_tool_def() provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        'read_skill'
			description: 'Read a skill instruction file or supporting file from ~/.agents/skills. Use SKILL.md by leaving path empty; supporting paths must be relative to the named skill directory.'
			parameters:  provider.Schema{
				properties: {
					'name': provider.Property{
						typ:         'string'
						description: 'Discovered skill name.'
					}
					'path': provider.Property{
						typ:         'string'
						description: 'Optional relative file path inside the skill directory, such as references/guide.md.'
					}
				}
				required:   ['name']
			}
		}
	}
}

pub fn all_tool_defs() []provider.ToolDef {
	return [read_tool_def(), read_skill_tool_def(), write_tool_def(), edit_tool_def(), bash_tool_def()]
}

pub fn plan_tool_defs() []provider.ToolDef {
	return [read_tool_def(), read_skill_tool_def(), bash_tool_def()]
}
