module main

import os
import strconv
import toml

const default_base_url = 'https://api.openai.com/v1'
const default_max_steps = 500
const config_dir_name = 'vale'
const config_file_name = 'config.toml'

struct Config {
	api_key   string
	base_url  string
	model     string
	max_steps int
}

struct FileConfig {
	model     string
	base_url  string
	api_key   string
	max_steps int = -1
}

fn config_path() string {
	xdg := os.getenv('XDG_CONFIG_HOME')
	if xdg != '' {
		return os.join_path(xdg, config_dir_name, config_file_name)
	}
	home := os.home_dir()
	if home == '' {
		return ''
	}
	return os.join_path(home, '.config', config_dir_name, config_file_name)
}

fn load_file_config(path string) !FileConfig {
	doc := toml.parse_file(path) or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid config ${path}: ${msg}')
	}
	allowed := ['api_key', 'base_url', 'max_steps', 'model']
	raw := doc.to_any().as_map()
	for key in raw.keys() {
		if key !in allowed {
			return error('unknown config key `${key}` in ${path} (allowed: ${allowed.join(', ')})')
		}
	}
	return doc.decode[FileConfig]() or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid config ${path}: ${msg}')
	}
}

fn load_config() !Config {
	return load_config_from(config_path())
}

fn load_config_from(path string) !Config {
	mut file := FileConfig{}
	if path != '' && os.exists(path) {
		file = load_file_config(path)!
	}

	mut api_key := os.getenv('VALE_API_KEY')
	if api_key == '' {
		api_key = os.getenv('OPENAI_API_KEY')
	}
	if api_key == '' {
		api_key = file.api_key
	}
	if api_key == '' {
		if path == '' {
			return error('set VALE_API_KEY or OPENAI_API_KEY')
		}
		return error('set VALE_API_KEY or OPENAI_API_KEY, or add api_key to ${path}')
	}

	mut model := os.getenv('VALE_MODEL')
	if model == '' {
		model = file.model
	}
	if model == '' {
		if path == '' {
			return error('set VALE_MODEL')
		}
		return error('set VALE_MODEL or add model to ${path}')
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

	return Config{
		api_key:   api_key
		base_url:  base_url
		model:     model
		max_steps: max_steps
	}
}
