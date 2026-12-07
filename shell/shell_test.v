module shell

fn test_run_captures_output() {
	result := run('printf hello')
	assert result.exit_code == 0
	assert result.output == 'hello'
	assert !result.timed_out
}

fn test_run_merges_stderr_and_reports_exit_code() {
	result := run('printf out; printf err >&2; exit 3')
	assert result.exit_code == 3
	assert result.output.contains('out')
	assert result.output.contains('err')
}

fn test_run_truncates_large_output() {
	result := run('yes a | head -c 70000')
	assert result.exit_code == 0
	assert result.output.len > max_output_bytes
	assert result.output.contains('[output truncated at ${max_output_bytes} bytes]')
}

fn test_run_with_timeout_reports_timeout() {
	result := run_with_timeout('sleep 5', 1)
	assert result.timed_out
	assert result.exit_code == 124
}

fn test_run_ignores_empty_command() {
	result := run('   ')
	assert result.output == ''
	assert result.exit_code == 0
	assert !result.timed_out
}
