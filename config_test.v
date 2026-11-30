module main

import os

fn clear_config_env() {
	for name in ['VALE_API_KEY', 'OPENAI_API_KEY', 'VALE_MODEL', 'VALE_BASE_URL', 'VALE_MAX_STEPS'] {
		os.unsetenv(name)
	}
}

fn test_config_requires_an_api_key() {
	clear_config_env()
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	load_config() or {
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

	cfg := load_config() or {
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

	load_config() or {
		assert err.msg().contains('VALE_MODEL')
		return
	}
	assert false, 'expected load_config to fail without a model'
}

fn test_config_applies_defaults() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	defer {
		clear_config_env()
	}

	cfg := load_config() or {
		assert false, err.msg()
		return
	}
	assert cfg.base_url == default_base_url
	assert cfg.max_steps == default_max_steps
}

fn test_config_trims_trailing_slash_from_base_url() {
	clear_config_env()
	os.setenv('VALE_API_KEY', 'sk-test', true)
	os.setenv('VALE_MODEL', 'test-model', true)
	os.setenv('VALE_BASE_URL', 'http://localhost:8080/v1/', true)
	defer {
		clear_config_env()
	}

	cfg := load_config() or {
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

	cfg := load_config() or {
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

	load_config() or {
		assert err.msg().contains('VALE_MAX_STEPS')
		return
	}
	assert false, 'expected load_config to fail with a non-numeric step limit'
}
