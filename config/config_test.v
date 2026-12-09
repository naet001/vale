module config

import os
import time

fn clear_config_env() {
	for name in [
		'VALE_API_KEY',
		'OPENAI_API_KEY',
		'VALE_MODEL',
		'VALE_BASE_URL',
		'VALE_MAX_STEPS',
		'VALE_REASONING_EFFORT',
		'VALE_LOG_LEVEL',
		'VALE_LOG_FILE',
		'XDG_CONFIG_HOME',
	] {
		os.unsetenv(name)
	}
}

fn config_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-config-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn write_test_config(dir string, body string) string {
	path := os.join_path(dir, 'config.toml')
	os.write_file(path, body) or { panic(err) }
	return path
}

fn test_config_requires_an_api_key() {
	clear_config_env()
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	load_config_from('') or {
		assert err.msg().contains('VALE_API_KEY')
		return
	}
	assert false, 'expected load_config to fail without an api key'
}

fn test_config_falls_back_to_openai_api_key() {
	clear_config_env()
	os.setenv('OPENAI_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.api_key == 'sk-test'
}

fn test_config_requires_a_model() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	defer {
		clear_config_env()
	}

	load_config_from('') or {
		assert err.msg().contains('VALE_MODEL')
		return
	}
	assert false, 'expected load_config to fail without a model'
}

fn test_config_defaults_reasoning_effort_unknown_without_configured_levels() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.reasoning_effort == ''
	assert cfg.reasoning_effort_levels.len == 0
	assert !cfg.reasoning_effort_levels_configured
}

fn test_config_normalizes_effort_list_and_uses_env_effort() {
	clear_config_env()
	dir := config_temp_dir('effort-normalize')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\napi_key = "file-key"\n' +
		'reasoning_effort_levels = [" low ", "", "medium", "low", "high"]\n' +
		'reasoning_effort = "high"\n')
	os.setenv('VALE_REASONING_EFFORT', ' low ', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.reasoning_effort_levels == ['low', 'medium', 'high']
	assert cfg.reasoning_effort == 'low'
}

fn test_config_saved_effort_override_beats_environment() {
	clear_config_env()
	dir := config_temp_dir('effort-saved')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\n' +
		'reasoning_effort = "high"\nreasoning_effort_override = true\n')
	os.setenv('VALE_REASONING_EFFORT', 'low', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.reasoning_effort == 'high'
}

fn test_config_saved_override_beats_effort_env_and_stale_value_falls_back() {
	clear_config_env()
	dir := config_temp_dir('effort-override')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\napi_key = "file-key"\n' +
		'reasoning_effort_levels = ["custom-a", "custom-b"]\n' +
		'reasoning_effort = "stale"\nreasoning_effort_override = true\n')
	os.setenv('VALE_REASONING_EFFORT', 'high', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.reasoning_effort == 'custom-a'
	assert cfg.reasoning_effort_warning != ''
}

fn test_save_reasoning_effort_preserves_other_config_and_round_trips() {
	dir := config_temp_dir('effort-save')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, '# keep this comment\nmodel = "m"\napi_key = "k"\n')

	save_reasoning_effort(path, 'high') or {
		assert false, err.msg()
		return
	}
	contents := os.read_file(path) or { panic(err) }
	assert contents.contains('# keep this comment')
	assert contents.contains('model = "m"')
	assert contents.contains('reasoning_effort = "high"')
	assert contents.contains('reasoning_effort_override = true')

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.reasoning_effort == 'high'
}

fn test_config_applies_defaults() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.base_url == default_base_url
	assert cfg.max_steps == default_max_steps
	assert cfg.max_steps == 500
	assert cfg.log_level == 'info'
	assert cfg.log_file == ''
}

fn test_config_trims_trailing_slash_from_base_url() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_BASE_URL', 'http://localhost:8080/v1/', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.base_url == 'http://localhost:8080/v1'
}

fn test_config_parses_max_steps() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_MAX_STEPS', '7', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.max_steps == 7
}

fn test_config_rejects_invalid_max_steps() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_MAX_STEPS', 'many', true)
	defer {
		clear_config_env()
	}

	load_config_from('') or {
		assert err.msg().contains('VALE_MAX_STEPS')
		return
	}
	assert false, 'expected load_config to fail with a non-numeric step limit'
}

fn test_config_path_uses_xdg_config_home() {
	clear_config_env()
	dir := config_temp_dir('xdg-path')
	os.setenv('XDG_CONFIG_HOME', dir, true)
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}

	assert config_path() == os.join_path(dir, 'vale', 'config.toml')
}

fn test_config_path_windows_fallback_uses_appdata() {
	path := config_path_from('', 'C:/Users/test/AppData/Roaming', '/home/test', true)
	assert path == 'C:/Users/test/AppData/Roaming/vale/config.toml'
	assert config_path_from('', '', '/home/test', false) == os.join_path('/home/test', '.config', 'vale', 'config.toml')
}

fn test_config_path_xdg_precedes_windows_appdata() {
	path := config_path_from('D:/xdg', 'C:/Users/test/AppData/Roaming', '/home/test', true)
	assert path == 'D:/xdg/vale/config.toml'
}

fn test_config_path_windows_without_appdata_is_unavailable() {
	assert config_path_from('', '', '/home/test', true) == ''
}

fn test_config_loads_xdg_file() {
	clear_config_env()
	dir := config_temp_dir('xdg-load')
	os.setenv('XDG_CONFIG_HOME', dir, true)
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'vale', 'config.toml')
	os.mkdir_all(os.dir(path)) or { panic(err) }
	os.write_file(path, 'model = "xdg-model"\napi_key = "xdg-key"\n') or { panic(err) }

	cfg := load_config() or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'xdg-model'
	assert cfg.api_key == 'xdg-key'
	assert cfg.base_url == default_base_url
	assert cfg.max_steps == 500
}

fn test_config_loads_file_values() {
	clear_config_env()
	dir := config_temp_dir('file')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\n' +
		'base_url = "http://localhost:9000/v1/"\n' + 'api_key = "file-key"\n' + 'max_steps = 12\n')

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'file-model'
	assert cfg.base_url == 'http://localhost:9000/v1'
	assert cfg.api_key == 'file-key'
	assert cfg.max_steps == 12
}

fn test_config_env_overrides_file_values() {
	clear_config_env()
	dir := config_temp_dir('override')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\n' + 'base_url = "http://file/v1"\n' +
		'api_key = "file-key"\n' + 'max_steps = 12\n')
	os.setenv('VALE_MODEL', 'env-model', true)
	os.setenv('VALE_BASE_URL', 'http://env/v1', true)
	os.setenv('VALE_API_KEY', 'env-key', true)
	os.setenv('VALE_MAX_STEPS', '7', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'env-model'
	assert cfg.base_url == 'http://env/v1'
	assert cfg.api_key == 'env-key'
	assert cfg.max_steps == 7
}

fn test_config_merges_file_and_env() {
	clear_config_env()
	dir := config_temp_dir('merge')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\napi_key = "file-key"\n')
	os.setenv('VALE_BASE_URL', 'http://env/v1', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'file-model'
	assert cfg.api_key == 'file-key'
	assert cfg.base_url == 'http://env/v1'
	assert cfg.max_steps == 500
}

fn test_config_missing_file_uses_env() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('/definitely/not/here/config.toml') or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'test-model'
	assert cfg.api_key == 'sk-test'
}

fn test_config_rejects_unknown_key() {
	clear_config_env()
	dir := config_temp_dir('unknown')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\nmodle = "typo"\n')

	load_config_from(path) or {
		assert err.msg().contains('unknown config key')
		assert err.msg().contains('modle')
		return
	}
	assert false, 'expected an unknown key to fail'
}

fn test_config_rejects_malformed_file() {
	clear_config_env()
	dir := config_temp_dir('malformed')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = \n')

	load_config_from(path) or {
		assert err.msg().contains('invalid config')
		assert err.msg().contains(path)
		assert !err.msg().contains('\n')
		return
	}
	assert false, 'expected a malformed config to fail'
}

fn test_file_api_key_overrides_openai_api_key() {
	clear_config_env()
	dir := config_temp_dir('openai')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\napi_key = "file-key"\n')
	os.setenv('OPENAI_API_KEY', 'env-key', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.api_key == 'file-key'
}

fn test_config_falls_back_to_openai_api_key_when_file_has_none() {
	clear_config_env()
	dir := config_temp_dir('openai-fallback')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\n')
	os.setenv('OPENAI_API_KEY', 'env-key', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.api_key == 'env-key'
}

fn test_config_rejects_zero_max_steps_in_file() {
	clear_config_env()
	dir := config_temp_dir('zero-steps')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\nmax_steps = 0\n')

	load_config_from(path) or {
		assert err.msg().contains('max_steps')
		assert err.msg().contains(path)
		return
	}
	assert false, 'expected zero max_steps to fail'
}

fn test_config_file_default_max_steps_is_500() {
	clear_config_env()
	dir := config_temp_dir('default-steps')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\n')

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.max_steps == 500
}

fn test_config_empty_file_values_fall_back_to_env() {
	clear_config_env()
	dir := config_temp_dir('empty-values')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = ""\napi_key = ""\nbase_url = ""\n')
	os.setenv('VALE_API_KEY', 'env-key', true)
	os.setenv('VALE_MODEL', 'env-model', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.api_key == 'env-key'
	assert cfg.model == 'env-model'
	assert cfg.base_url == default_base_url
}

fn test_config_empty_env_falls_back_to_file() {
	clear_config_env()
	dir := config_temp_dir('empty-env')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "file-model"\napi_key = "file-key"\n')
	os.setenv('VALE_MODEL', '', true)
	os.setenv('VALE_API_KEY', '', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.model == 'file-model'
	assert cfg.api_key == 'file-key'
}

fn test_config_loads_log_settings_from_file() {
	clear_config_env()
	dir := config_temp_dir('log-file')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	log_file := os.join_path(dir, 'custom.log')
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\n' +
		'log_level = "debug"\nlog_file = "${log_file}"\n')

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.log_level == 'debug'
	assert cfg.log_file == log_file
}

fn test_config_env_overrides_log_settings() {
	clear_config_env()
	dir := config_temp_dir('log-override')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\n' +
		'log_level = "debug"\nlog_file = "/tmp/from-file.log"\n')
	os.setenv('VALE_LOG_LEVEL', 'WARN', true)
	os.setenv('VALE_LOG_FILE', '/tmp/from-env.log', true)

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.log_level == 'warn'
	assert cfg.log_file == '/tmp/from-env.log'
}

fn test_config_empty_log_settings_fall_back_to_defaults() {
	clear_config_env()
	dir := config_temp_dir('log-empty')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\n' +
		'log_level = ""\nlog_file = ""\n')

	cfg := load_config_from(path) or {
		assert false, err.msg()
		return
	}
	assert cfg.log_level == 'info'
	assert cfg.log_file == ''
}

fn test_config_ignores_whitespace_log_env() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_LOG_LEVEL', '   ', true)
	os.setenv('VALE_LOG_FILE', '   ', true)
	defer {
		clear_config_env()
	}

	cfg := load_config_from('') or {
		assert false, err.msg()
		return
	}
	assert cfg.log_level == 'info'
	assert cfg.log_file == ''
}

fn test_config_rejects_invalid_log_level_from_env() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_LOG_LEVEL', 'verbose', true)
	defer {
		clear_config_env()
	}

	load_config_from('') or {
		assert err.msg().contains('VALE_LOG_LEVEL')
		assert err.msg().contains('debug')
		return
	}
	assert false, 'expected an invalid log level to fail'
}

fn test_config_rejects_invalid_log_level_from_file() {
	clear_config_env()
	dir := config_temp_dir('log-invalid')
	defer {
		clear_config_env()
		os.rmdir_all(dir) or {}
	}
	path := write_test_config(dir, 'model = "m"\napi_key = "k"\nlog_level = "verbose"\n')

	load_config_from(path) or {
		assert err.msg().contains('log_level')
		assert err.msg().contains(path)
		return
	}
	assert false, 'expected an invalid log level to fail'
}
