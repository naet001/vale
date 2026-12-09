module shell

import os

pub const default_timeout_seconds = 120
pub const max_output_bytes = 64 * 1024

pub struct Result {
pub:
	output    string
	exit_code int
	timed_out bool
}

// run executes command through sh -c with the default timeout.
pub fn run(command string) Result {
	return run_with_timeout(command, default_timeout_seconds)
}

// run_with_timeout executes command through sh -c, merging stdout and stderr.
// stdin is redirected from /dev/null because vale's TUI owns the terminal, so
// interactive commands cannot steal input. Output is capped like tool output.
pub fn run_with_timeout(command string, seconds int) Result {
	return run_in_workspace_timeout(command, seconds, '')
}

// run_in_workspace runs command with workspace as its working directory.
pub fn run_in_workspace(command string, workspace string) Result {
	return run_in_workspace_timeout(command, default_timeout_seconds, workspace)
}

pub fn run_in_workspace_timeout(command string, seconds int, workspace string) Result {
	if command.trim_space() == '' {
		return Result{}
	}
	mut argv := timeout_argv(seconds)
	has_timeout := argv.len > 0
	argv << ['sh', '-c', 'exec 0</dev/null\n' + command]
	mut exit_code := 0
	mut output := ''
	if workspace == '' {
		res := os.exec(argv)
		exit_code = res.exit_code
		output = res.output
	} else {
		filename := os.find_abs_path_of_executable(argv[0]) or { argv[0] }
		mut proc := os.new_process(filename)
		proc.set_args(argv[1..])
		proc.set_work_folder(workspace)
		proc.set_redirect_stdio_merged()
		proc.wait()
		exit_code = proc.code
		output = proc.stdout_slurp()
		proc.close()
	}
	return Result{
		output:    truncate_output(output)
		exit_code: exit_code
		timed_out: has_timeout && exit_code == 124
	}
}

fn timeout_argv(seconds int) []string {
	if _ := os.find_abs_path_of_executable('timeout') {
		return ['timeout', '${seconds}']
	}
	if _ := os.find_abs_path_of_executable('gtimeout') {
		return ['gtimeout', '${seconds}']
	}
	return []
}

fn truncate_output(s string) string {
	if s.len <= max_output_bytes {
		return s
	}
	return s[..max_output_bytes] + '\n[output truncated at ${max_output_bytes} bytes]'
}
