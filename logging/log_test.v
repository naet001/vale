module logging

import os
import time

fn log_temp_path(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-log-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return os.join_path(dir, 'vale.log')
}

fn read_log(path string) string {
	return os.read_file(path) or {
		assert false, err.msg()
		return ''
	}
}

fn test_parse_log_level() {
	level := parse_log_level('DEBUG') or {
		assert false, err.msg()
		return
	}
	assert level == .debug

	empty := parse_log_level('') or {
		assert false, err.msg()
		return
	}
	assert empty == .info

	off := parse_log_level('off') or {
		assert false, err.msg()
		return
	}
	assert off == .disabled

	parse_log_level('verbose') or {
		assert err.msg().contains('off, error, warn, info, debug')
		return
	}
	assert false, 'expected an invalid level to fail'
}

fn test_log_path_resolution() {
	assert log_path_from('/tmp/state', '', '/home/user', false) == os.join_path('/tmp/state', 'vale',
		'vale.log')
	assert log_path_from('', '', '/home/user', false) == os.join_path('/home/user', '.local', 'state', 'vale',
		'vale.log')
	assert log_path_from('', '', '', false) == os.join_path(os.temp_dir(), 'vale.log')
	assert log_path_from('', 'C:/Users/test/AppData/Local', '/home/user', true) == 'C:/Users/test/AppData/Local/vale/vale.log'
	assert log_path_from('/xdg/state', 'C:/Users/test/AppData/Local', '/home/user', true) == '/xdg/state/vale/vale.log'
	assert log_path_from('', '', '/home/user', true) == os.join_path('/home/user', '.local', 'state', 'vale', 'vale.log')
}

fn test_log_preview_escapes_and_truncates() {
	assert log_preview('one\ntwo', 20) == 'one\\ntwo'
	assert log_preview('a\rb\tc', 20) == 'a\\rb\\tc'
	assert log_preview('abcdef', 3) == 'abc...'
	assert log_preview('abcdef', 20) == 'abcdef'
	assert log_preview('', 20) == ''
}

fn test_logger_writes_levels_to_a_file() {
	path := log_temp_path('write')
	defer {
		os.rmdir_all(os.dir(path)) or {}
	}

	logger := new_logger('debug', path)
	assert logger.enabled()
	assert logger.path == os.real_path(path)
	logger.info('hello info')
	logger.debug('hello debug')
	logger.warn('hello warn')
	logger.error('hello error')

	body := read_log(path)
	assert body.contains('[INFO ] hello info')
	assert body.contains('[DEBUG] hello debug')
	assert body.contains('[WARN ] hello warn')
	assert body.contains('[ERROR] hello error')
}

fn test_logger_filters_messages_below_its_level() {
	path := log_temp_path('filter')
	defer {
		os.rmdir_all(os.dir(path)) or {}
	}

	logger := new_logger('warn', path)
	logger.info('hidden info')
	logger.debug('hidden debug')
	logger.warn('shown warn')

	body := read_log(path)
	assert !body.contains('hidden info')
	assert !body.contains('hidden debug')
	assert body.contains('shown warn')
}

fn test_logger_off_writes_nothing() {
	path := log_temp_path('off')
	defer {
		os.rmdir_all(os.dir(path)) or {}
	}

	logger := new_logger('off', path)
	assert !logger.enabled()
	assert !os.exists(path)
}

fn test_logger_invalid_level_disables_logging() {
	path := log_temp_path('invalid')
	defer {
		os.rmdir_all(os.dir(path)) or {}
	}

	logger := new_logger('verbose', path)
	assert !logger.enabled()
	assert !os.exists(path)
}

fn test_logger_creates_private_file() {
	$if !windows {
		path := log_temp_path('mode')
		defer {
			os.rmdir_all(os.dir(path)) or {}
		}

		_ := new_logger('info', path)
		info := os.stat(path) or {
			assert false, err.msg()
			return
		}
		assert info.mode & 0o777 == 0o600
	}
}

fn test_logger_tightens_existing_file_permissions() {
	$if !windows {
		path := log_temp_path('existing-mode')
		defer {
			os.rmdir_all(os.dir(path)) or {}
		}
		os.write_file(path, 'old line\n') or { panic(err) }
		os.chmod(path, 0o644) or { panic(err) }

		_ := new_logger('info', path)
		info := os.stat(path) or {
			assert false, err.msg()
			return
		}
		assert info.mode & 0o777 == 0o600
	}
}
