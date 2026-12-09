module logging

import log
import os
import time

pub const default_log_level = 'info'
const log_level_names = 'off, error, warn, info, debug'
const log_dir_name = 'vale'
const log_file_name = 'vale.log'

// Logger is a thin, nil-safe wrapper around the standard thread-safe logger.
// A zero value does nothing, so callers never need to check whether logging is
// configured. The TUI owns the terminal, so production logging goes to a file.
pub struct Logger {
	inner &log.ThreadSafeLog = unsafe { nil }
pub:
	path string
}

fn parse_log_level(raw string) !log.Level {
	value := raw.trim_space().to_lower()
	if value == '' {
		return .info
	}
	match value {
		'off' {
			return .disabled
		}
		'error' {
			return .error
		}
		'warn' {
			return .warn
		}
		'info' {
			return .info
		}
		'debug' {
			return .debug
		}
		else {
			return error('must be one of ${log_level_names}')
		}
	}
}

pub fn validate_log_level(raw string, origin string) ! {
	parse_log_level(raw) or { return error('${origin} ${err}') }
}

fn log_path_from(xdg_state_home string, local_app_data string, home string, windows bool) string {
	if xdg_state_home != '' {
		return os.join_path(xdg_state_home, log_dir_name, log_file_name)
	}
	if windows && local_app_data != '' {
		return os.join_path(local_app_data, log_dir_name, log_file_name)
	}
	if home != '' {
		return os.join_path(home, '.local', 'state', log_dir_name, log_file_name)
	}
	return os.join_path(os.temp_dir(), log_file_name)
}

fn default_log_path() string {
	return log_path_from(os.getenv('XDG_STATE_HOME'), os.getenv('LOCALAPPDATA'), os.home_dir(),
		os.user_os() == 'windows')
}

// log_preview keeps a log line single-line and bounded. It is used for user
// prompts, tool arguments, and stream payloads at debug level.
pub fn log_preview(text string, limit int) string {
	if limit < 1 {
		return ''
	}
	escaped := text.replace('\r', '\\r').replace('\n', '\\n').replace('\t', '\\t')
	runes := escaped.runes()
	if runes.len <= limit {
		return escaped
	}
	return runes[..limit].string() + '...'
}

pub fn new_logger(level_name string, path string) Logger {
	level := parse_log_level(level_name) or {
		eprintln('vale: logging disabled: ${err}')
		return Logger{}
	}
	if level == .disabled {
		return Logger{}
	}

	mut full_path := os.expand_tilde_to_home(path.trim_space())
	if full_path == '' {
		full_path = default_log_path()
	}
	dir := os.dir(full_path)
	if dir != '' && dir != '.' {
		os.mkdir_all(dir, mode: 0o700) or {
			eprintln('vale: logging disabled: ${err}')
			return Logger{}
		}
		// mkdir_all does not tighten an existing directory.
		os.chmod(dir, 0o700) or {}
	}

	// Create the file with private permissions first. The log module reopens it
	// in append mode, which preserves the mode set here.
	mut probe := os.open_file(full_path, 'a', 0o600) or {
		eprintln('vale: logging disabled: ${err}')
		return Logger{}
	}
	probe.close()
	os.chmod(full_path, 0o600) or {}

	resolved := os.real_path(full_path)
	if resolved != '' {
		full_path = resolved
	}

	mut inner := log.new_thread_safe_log()
	inner.set_output_label(os.file_name(full_path))
	inner.set_output_path(os.dir(full_path))
	inner.set_level(level)
	inner.set_always_flush(true)
	return Logger{
		inner: inner
		path:  full_path
	}
}

// elapsed_ms returns milliseconds since start for log messages. It lives here
// so the provider and the agent can share it without importing each other.
pub fn elapsed_ms(start time.Time) i64 {
	return time.now().unix_milli() - start.unix_milli()
}

pub fn (l Logger) enabled() bool {
	return l.inner != unsafe { nil }
}

pub fn (l Logger) info(message string) {
	if l.inner != unsafe { nil } {
		mut inner := l.inner
		inner.info(message)
	}
}

pub fn (l Logger) debug(message string) {
	if l.inner != unsafe { nil } {
		mut inner := l.inner
		inner.debug(message)
	}
}

pub fn (l Logger) warn(message string) {
	if l.inner != unsafe { nil } {
		mut inner := l.inner
		inner.warn(message)
	}
}

pub fn (l Logger) error(message string) {
	if l.inner != unsafe { nil } {
		mut inner := l.inner
		inner.error(message)
	}
}
