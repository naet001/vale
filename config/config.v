module config

import json2
import logging
import os
import strconv
import sync
import toml

pub const default_base_url = 'https://api.openai.com/v1'
const default_max_steps = 500
const config_dir_name = 'vale'
const config_file_name = 'config.toml'

pub struct Config {
pub mut:
	api_key                            string
	base_url                           string
	model                              string
	max_steps                          int
	log_level                          string
	log_file                           string
	logger                             logging.Logger
	reasoning_effort                   string
	reasoning_effort_levels            []string
	configured_reasoning_effort_levels []string
	reasoning_effort_warning           string
	reasoning_effort_levels_configured bool
	reasoning_default_effort           string
	reasoning_default_enabled          bool
	reasoning_supported                bool
	reasoning_mandatory                bool
	reasoning_metadata_known           bool
	reasoning_effort_explicit          bool
	config_path                        string
	effort                             &EffortSelection = unsafe { nil }
}

@[heap]
pub struct EffortSelection {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	current string
}

// has_credentials reports whether vale can start a model turn. The provider
// store may still fill missing values after a lenient load.
pub fn (cfg &Config) has_credentials() bool {
	return cfg.api_key != '' && cfg.model != ''
}

pub fn new_effort_selection(current string) &EffortSelection {
	return &EffortSelection{
		current: current
	}
}

pub fn (e &EffortSelection) get() string {
	if e == unsafe { nil } {
		return ''
	}
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	return e.current
}

pub fn (mut e EffortSelection) set(value string) {
	e.mu.lock()
	e.current = value
	e.mu.unlock()
}

struct FileConfig {
mut:
	model                              string
	base_url                           string
	api_key                            string
	max_steps                          int = -1
	log_level                          string
	log_file                           string
	reasoning_effort                   string
	reasoning_effort_levels            []string
	reasoning_effort_override          bool
	reasoning_effort_levels_configured bool
}

fn config_path_from(xdg string, appdata string, home string, windows bool) string {
	if xdg != '' {
		return os.join_path(xdg, config_dir_name, config_file_name)
	}
	if windows && appdata != '' {
		return os.join_path(appdata, config_dir_name, config_file_name)
	}
	if windows {
		return ''
	}
	if home == '' {
		return ''
	}
	return os.join_path(home, '.config', config_dir_name, config_file_name)
}

pub fn config_path() string {
	return config_path_from(os.getenv('XDG_CONFIG_HOME'), os.getenv('APPDATA'), os.home_dir(),
		os.user_os() == 'windows')
}

fn load_file_config(path string) !FileConfig {
	doc := toml.parse_file(path) or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid config ${path}: ${msg}')
	}
	allowed := ['api_key', 'base_url', 'log_file', 'log_level', 'max_steps', 'model', 'reasoning_effort',
		'reasoning_effort_levels', 'reasoning_effort_override']
	raw := doc.to_any().as_map()
	for key in raw.keys() {
		if key !in allowed {
			return error('unknown config key `${key}` in ${path} (allowed: ${allowed.join(', ')})')
		}
	}
	mut file := doc.decode[FileConfig]() or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid config ${path}: ${msg}')
	}
	file.reasoning_effort_levels_configured = 'reasoning_effort_levels' in raw.keys()
	return file
}

fn normalize_effort_levels(levels []string) []string {
	mut normalized := []string{}
	for level in levels {
		value := level.trim_space()
		if value != '' && value !in normalized {
			normalized << value
		}
	}
	return normalized
}

fn set_toml_value_line(lines []string, key string, value string) []string {
	mut updated := lines.clone()
	line := '${key} = ${value}'
	for i, existing in updated {
		trimmed := existing.trim_space()
		if trimmed.starts_with('${key} =') {
			updated[i] = line
			return updated
		}
	}
	updated << line
	return updated
}

fn set_toml_string_line(lines []string, key string, value string) []string {
	return set_toml_value_line(lines, key, json2.encode(value))
}

// write_private_config writes the file through a temporary sibling with private
// permissions. The config directory and file may both contain an API key.
fn write_private_config(path string, content string) ! {
	if path == '' {
		return error('config path is unavailable')
	}
	parent := os.dir(path)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent, mode: 0o700) or {
			return error('cannot create config directory ${parent}: ${err}')
		}
		os.chmod(parent, 0o700) or {}
	}
	temp_path := '${path}.tmp-${os.getpid()}'
	os.write_file(temp_path, content) or { return error('cannot write config ${temp_path}: ${err}') }
	os.chmod(temp_path, 0o600) or {
		os.rm(temp_path) or {}
		return error('cannot restrict config permissions ${temp_path}: ${err}')
	}
	os.rename(temp_path, path) or {
		os.rm(temp_path) or {}
		return error('cannot replace config ${path}: ${err}')
	}
	os.chmod(path, 0o600) or { return error('cannot restrict config permissions ${path}: ${err}') }
}

fn read_config_lines(path string) ![]string {
	if path == '' || !os.exists(path) {
		return []string{}
	}
	contents := os.read_file(path) or { return error('cannot read config ${path}: ${err}') }
	return contents.split_into_lines()
}

pub fn save_reasoning_effort(path string, effort string) ! {
	mut lines := read_config_lines(path)!
	lines = set_toml_string_line(lines, 'reasoning_effort', effort)
	lines = set_toml_value_line(lines, 'reasoning_effort_override', 'true')
	write_private_config(path, lines.join('\n') + '\n')!
}

// save_active_connection mirrors the selected provider into the legacy config
// fields so a config-only setup keeps working after a login or model change.
pub fn save_active_connection(path string, base_url string, api_key string, model string) ! {
	mut lines := read_config_lines(path)!
	lines = set_toml_string_line(lines, 'base_url', base_url)
	lines = set_toml_string_line(lines, 'api_key', api_key)
	lines = set_toml_string_line(lines, 'model', model)
	write_private_config(path, lines.join('\n') + '\n')!
}

pub fn load_config() !Config {
	return load_config_from(config_path())
}

// load_config_lenient loads the same settings but does not require an API key or
// model. The UI uses it so a first run can open the login flow instead of exiting.
pub fn load_config_lenient() !Config {
	return load_config_lenient_from(config_path())
}

pub fn load_config_lenient_from(path string) !Config {
	return load_base_config(path)
}

fn load_config_from(path string) !Config {
	cfg := load_base_config(path)!
	if cfg.api_key == '' {
		if path == '' {
			return error('set VALE_API_KEY or OPENAI_API_KEY')
		}
		return error('set VALE_API_KEY, add api_key to ${path}, or set OPENAI_API_KEY')
	}
	if cfg.model == '' {
		if path == '' {
			return error('set VALE_MODEL')
		}
		return error('set VALE_MODEL or add model to ${path}')
	}
	return cfg
}

fn load_base_config(path string) !Config {
	mut file := FileConfig{}
	if path != '' && os.exists(path) {
		file = load_file_config(path)!
	}

	mut api_key := os.getenv('VALE_API_KEY')
	if api_key == '' {
		api_key = file.api_key
	}
	if api_key == '' {
		api_key = os.getenv('OPENAI_API_KEY')
	}

	mut model := os.getenv('VALE_MODEL')
	if model == '' {
		model = file.model
	}

	mut base_url := os.getenv('VALE_BASE_URL')
	if base_url == '' {
		base_url = file.base_url
	}
	if base_url == '' {
		base_url = default_base_url
	}
	base_url = base_url.trim_right('/')

	raw_steps := os.getenv('VALE_MAX_STEPS')
	mut max_steps := default_max_steps
	if raw_steps != '' {
		max_steps = strconv.atoi(raw_steps) or { return error('VALE_MAX_STEPS must be a number') }
	} else if file.max_steps != -1 {
		max_steps = file.max_steps
	}
	if max_steps < 1 {
		if raw_steps != '' {
			return error('VALE_MAX_STEPS must be at least 1')
		}
		return error('max_steps in ${path} must be a positive integer')
	}

	mut log_level := os.getenv('VALE_LOG_LEVEL').trim_space().to_lower()
	mut log_level_origin := 'VALE_LOG_LEVEL'
	if log_level == '' {
		log_level = file.log_level.trim_space().to_lower()
		log_level_origin = 'log_level in ${path}'
	}
	if log_level == '' {
		log_level = logging.default_log_level
	}
	logging.validate_log_level(log_level, log_level_origin) or { return error(err.msg()) }

	mut log_file := os.getenv('VALE_LOG_FILE').trim_space()
	if log_file == '' {
		log_file = file.log_file.trim_space()
	}

	levels := normalize_effort_levels(file.reasoning_effort_levels)
	if file.reasoning_effort_levels_configured && levels.len == 0 {
		return error('reasoning_effort_levels in ${path} must contain at least one non-empty value')
	}
	mut effort := os.getenv('VALE_REASONING_EFFORT').trim_space()
	if file.reasoning_effort_override && file.reasoning_effort.trim_space() != '' {
		effort = file.reasoning_effort.trim_space()
	} else if effort == '' && file.reasoning_effort.trim_space() != '' {
		effort = file.reasoning_effort.trim_space()
	}
	mut effort_explicit := effort != ''
	mut effort_warning := ''
	if levels.len > 0 && effort != '' && effort !in levels {
		effort_warning = 'reasoning effort `${effort}` is not in configured levels; using `${levels[0]}`'
		effort = levels[0]
		effort_explicit = false
	} else if effort == '' && levels.len > 0 {
		effort = levels[0]
	}

	return Config{
		api_key:                            api_key
		base_url:                           base_url
		model:                              model
		max_steps:                          max_steps
		log_level:                          log_level
		log_file:                           log_file
		reasoning_effort:                   effort
		reasoning_effort_levels:            levels
		configured_reasoning_effort_levels: levels.clone()
		reasoning_effort_warning:           effort_warning
		reasoning_effort_levels_configured: file.reasoning_effort_levels_configured
		reasoning_effort_explicit:          effort_explicit
		config_path:                        path
		effort:                             new_effort_selection(effort)
	}
}
