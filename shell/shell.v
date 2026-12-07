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
	if command.trim_space() == '' {
		return Result{}
	}
	mut argv := timeout_argv(seconds)
	has_timeout := argv.len > 0
	argv << ['sh', '-c', 'exec 0</dev/null\n' + command]
	res := os.exec(argv)
	return Result{
		output:    truncate_output(res.output)
		exit_code: res.exit_code
		timed_out: has_timeout && res.exit_code == 124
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
