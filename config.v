module main

import os
import strconv

const default_base_url = 'https://api.openai.com/v1'
const default_max_steps = 20

struct Config {
	api_key   string
	base_url  string
	model     string
	max_steps int
}

fn load_config() !Config {
	mut api_key := os.getenv('VALE_API_KEY')
	if api_key == '' {
		api_key = os.getenv('OPENAI_API_KEY')
	}
	if api_key == '' {
		return error('set VALE_API_KEY or OPENAI_API_KEY')
	}

	model := os.getenv('VALE_MODEL')
	if model == '' {
		return error('set VALE_MODEL')
	}

	mut base_url := os.getenv('VALE_BASE_URL')
	if base_url == '' {
		base_url = default_base_url
	}
	base_url = base_url.trim_right('/')

	raw_steps := os.getenv('VALE_MAX_STEPS')
	max_steps := if raw_steps == '' {
		default_max_steps
	} else {
		strconv.atoi(raw_steps) or { return error('VALE_MAX_STEPS must be a number') }
	}
	if max_steps < 1 {
		return error('VALE_MAX_STEPS must be at least 1')
	}

	return Config{
		api_key:   api_key
		base_url:  base_url
		model:     model
		max_steps: max_steps
	}
}
