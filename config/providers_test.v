module config

import os
import time

fn provider_test_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-providers-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn clear_provider_env() {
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

fn sample_store() ProviderStore {
	return ProviderStore{
		active:    'work'
		providers: [
			ProviderConfig{
				name:      'work'
				kind:      'chat_completions'
				base_url:  'https://api.openai.com/v1/'
				api_key:   'sk-test'
				model:     'gpt-4o-mini'
				models:    [
					ProviderModel{
						id:       'gpt-4o-mini'
						created:  123
						owned_by: 'openai'
					},
					ProviderModel{
						id:       'gpt-4o'
						created:  456
						owned_by: 'openai'
					},
				]
				favorites: [
					'gpt-4o',
					'gpt-4o',
				]
			},
		]
	}
}

fn test_provider_store_round_trips_and_normalizes() {
	dir := provider_test_dir('roundtrip')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'providers.toml')
	save_provider_store(path, sample_store()) or {
		assert false, err.msg()
		return
	}
	store := load_provider_store(path) or {
		assert false, err.msg()
		return
	}
	assert store.active == 'work'
	assert store.providers.len == 1
	p := store.providers[0]
	assert p.name == 'work'
	assert p.base_url == 'https://api.openai.com/v1'
	assert p.kind == 'chat_completions'
	assert p.model == 'gpt-4o-mini'
	assert p.models.len == 2
	assert p.favorites == ['gpt-4o']
}

fn test_provider_store_missing_file_is_empty() {
	dir := provider_test_dir('missing')
	defer {
		os.rmdir_all(dir) or {}
	}
	store := load_provider_store(os.join_path(dir, 'providers.toml')) or {
		assert false, err.msg()
		return
	}
	assert store.providers.len == 0
	assert store.active == ''
}

fn test_provider_store_upsert_updates_by_name() {
	mut store := ProviderStore{}
	store.upsert(ProviderConfig{
		name: 'one'
	})
	store.upsert(ProviderConfig{
		name: 'two'
	})
	store.upsert(ProviderConfig{
		name:     'one'
		base_url: 'https://one.example/v1'
	})
	assert store.providers.len == 2
	assert store.providers[0].base_url == 'https://one.example/v1'
	assert store.find('two') != none
	assert store.find('missing') == none
	assert store.has_name('one')
	assert !store.has_name('missing')
}

fn test_lenient_config_does_not_require_credentials() {
	clear_provider_env()
	dir := provider_test_dir('lenient')
	defer {
		clear_provider_env()
		os.rmdir_all(dir) or {}
	}
	cfg := load_config_lenient_from(os.join_path(dir, 'config.toml')) or {
		assert false, err.msg()
		return
	}
	assert cfg.api_key == ''
	assert cfg.model == ''
	assert cfg.base_url == default_base_url
	assert cfg.max_steps == default_max_steps
	assert !cfg.has_credentials()
}

fn test_fill_from_provider_supplies_missing_credentials() {
	clear_provider_env()
	dir := provider_test_dir('fallback')
	defer {
		clear_provider_env()
		os.rmdir_all(dir) or {}
	}
	mut cfg := load_config_lenient_from(os.join_path(dir, 'config.toml')) or {
		assert false, err.msg()
		return
	}
	cfg.fill_from_provider(sample_store())
	assert cfg.api_key == 'sk-test'
	assert cfg.model == 'gpt-4o-mini'
	assert cfg.base_url == 'https://api.openai.com/v1'
	assert cfg.has_credentials()
}

fn test_save_active_connection_preserves_other_keys() {
	dir := provider_test_dir('connection')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'config.toml')
	os.write_file(path, '# keep this comment\nmax_steps = 12\nreasoning_effort = "high"\n') or {
		panic(err)
	}
	save_active_connection(path, 'https://api.example/v1', 'sk-new', 'model-new') or {
		assert false, err.msg()
		return
	}
	contents := os.read_file(path) or {
		assert false, err.msg()
		return
	}
	assert contents.contains('# keep this comment')
	assert contents.contains('max_steps = 12')
	assert contents.contains('reasoning_effort = "high"')
	assert contents.contains('base_url = "https://api.example/v1"')
	assert contents.contains('api_key = "sk-new"')
	assert contents.contains('model = "model-new"')
}

fn test_providers_path_uses_xdg_config_home() {
	clear_provider_env()
	dir := provider_test_dir('path')
	os.setenv('XDG_CONFIG_HOME', dir, true)
	defer {
		clear_provider_env()
		os.rmdir_all(dir) or {}
	}
	assert providers_path() == os.join_path(dir, 'vale', 'providers.toml')
}

fn test_providers_path_windows_fallback_uses_appdata() {
	path := providers_path_from('', 'C:/Users/test/AppData/Roaming', '/home/test', true)
	assert path == 'C:/Users/test/AppData/Roaming/vale/providers.toml'
	assert providers_path_from('', '', '/home/test', true) == ''
	assert providers_path_from('', '', '/home/test', false) == os.join_path('/home/test', '.config', 'vale', 'providers.toml')
}
