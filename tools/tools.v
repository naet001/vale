module tools

import json2
import os
import provider

const tool_output_limit = 64 * 1024
const default_bash_timeout = 30

pub struct ToolResult {
pub:
	name    string
	content string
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
	if path == '' {
		return ToolResult{
			name:    'read'
			content: 'error: path is required'
		}
	}
	data := os.read_file(path) or {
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
	if path == '' {
		return ToolResult{
			name:    'write'
			content: 'error: path is required'
		}
	}
	parent := os.dir(path)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent) or {
			return ToolResult{
				name:    'write'
				content: 'error: ${err}'
			}
		}
	}
	os.write_file(path, content) or {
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

fn tool_bash_with_timeout(command string, seconds int) ToolResult {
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
	res := os.exec(['sh', '-c', wrapped])
	out := truncate_output(res.output)
	if res.exit_code == 0 {
		return ToolResult{
			name:    'bash'
			content: out
		}
	}
	return ToolResult{
		name:    'bash'
		content: 'exit code ${res.exit_code}\n${out}'
	}
}

fn tool_bash(command string) ToolResult {
	return tool_bash_with_timeout(command, default_bash_timeout)
}

pub fn execute_tool(call provider.ToolCall) ToolResult {
	args := json2.decode[map[string]string](call.function.arguments) or {
		return ToolResult{
			name:    call.function.name
			content: 'error: invalid arguments: ${err}'
		}
	}
	match call.function.name {
		'read' {
			return tool_read(args['path'] or { '' })
		}
		'write' {
			return tool_write(args['path'] or { '' }, args['content'] or { '' })
		}
		'bash' {
			return tool_bash(args['command'] or { '' })
		}
		else {
			return ToolResult{
				name:    call.function.name
				content: 'error: unknown tool ${call.function.name}'
			}
		}
	}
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

pub fn all_tool_defs() []provider.ToolDef {
	return [read_tool_def(), write_tool_def(), bash_tool_def()]
}
