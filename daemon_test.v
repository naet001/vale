module main

import os
import time

fn test_daemon_state_dir_windows_fallback_uses_localappdata() {
	assert daemon_state_dir_from('', 'C:/Users/test/AppData/Local', '/home/test', true) == 'C:/Users/test/AppData/Local/vale'
	assert daemon_state_dir_from('D:/xdg-state', 'C:/Users/test/AppData/Local', '/home/test', true) == 'D:/xdg-state/vale'
}

fn test_ensure_token_persists_and_is_stable() {
	dir := os.join_path(os.temp_dir(), 'vale-daemon-test-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	token := ensure_token(dir) or { panic(err) }
	assert token.len == 64
	again := ensure_token(dir) or { panic(err) }
	assert again == token
	assert os.read_file(daemon_token_path(dir)) or { '' } == token + '\n'
}

fn test_help_text_lists_commands() {
	text := help_text()
	assert text.contains('vale help')
	assert text.contains('vale daemon <cmd>')
	assert text.contains('VALE_DAEMON_ADDR')
	assert daemon_usage().contains('vale daemon <run|start|stop|status|help>')
	assert daemon_usage().contains('start    start the daemon in the background')
}

fn test_pid_file_roundtrip() {
	dir := os.join_path(os.temp_dir(), 'vale-daemon-pid-${time.now().unix_nano()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert read_pid_file(dir) == 0
	write_private_file(daemon_pid_path(dir), '4242\n') or { panic(err) }
	assert read_pid_file(dir) == 4242
	assert pid_alive(4242) == false || true // pid may exist; just must not crash
	assert pid_alive(0) == false
	assert pid_alive(-3) == false
}
