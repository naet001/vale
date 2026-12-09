module main

import bobatea
import config
import os
import time

fn login_rune_key(text string) bobatea.KeyMsg {
	return bobatea.KeyMsg{
		runes:  text.runes()
		k_type: .runes
	}
}

fn login_key(name string) bobatea.KeyMsg {
	return bobatea.KeyMsg{
		runes:  name.runes()
		k_type: .special
	}
}

fn login_app() App {
	return App{
		cfg:        config.Config{}
		win_width:  80
		win_height: 24
	}
}

fn login_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-login-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn login_provider() config.ProviderConfig {
	return config.ProviderConfig{
		name:      'work'
		kind:      'chat_completions'
		base_url:  'https://api.example/v1'
		api_key:   'sk-test'
		model:     'model-b'
		models:    [
			config.ProviderModel{
				id:       'model-a'
				owned_by: 'example'
			},
			config.ProviderModel{
				id:       'model-b'
				owned_by: 'example'
			},
		]
		favorites: ['model-b']
	}
}

fn test_first_run_opens_required_login() {
	mut app := login_app()
	app.open_login(true)
	assert app.login.active
	assert app.login.required
	assert app.login.step == .providers
	entries := app.login_entries()
	assert entries.len == 2
	assert entries[0].kind == .openai
	assert entries[0].name == 'OpenAI'
	assert entries[1].kind == .custom
	assert entries[1].name == 'Custom - Chat Completions'
}

fn test_login_lists_saved_provider_and_hides_openai_preset() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.upsert(config.ProviderConfig{
		name: 'OpenAI'
	})
	app.open_login(false)
	entries := app.login_entries()
	assert entries[0].kind == .saved
	assert entries[0].name == 'work'
	assert entries[1].name == 'OpenAI'
	assert entries[1].kind == .saved
	assert entries[2].kind == .custom
}

fn test_required_login_cannot_be_escaped() {
	mut app := login_app()
	app.open_login(true)
	app.handle_key(login_key('escape'))
	assert app.login.active
	assert app.login.error.contains('required')
}

fn test_login_form_validates_required_fields() {
	mut app := login_app()
	app.open_login(true)
	app.login_start_form('', '')
	app.login_submit_form()
	assert app.login.error == 'provider name is required'
	app.login.form_name = new_login_field('work')
	app.login_submit_form()
	assert app.login.error == 'base URL is required'
	app.login.form_url = new_login_field('api.example')
	app.login_submit_form()
	assert app.login.error.contains('http://')
	app.login.form_url = new_login_field('https://api.example/v1/')
	app.login_submit_form()
	assert app.login.error == 'API key is required'
}

fn test_login_fetches_models_and_sorts_favorites() {
	mut app := login_app()
	app.open_login(true)
	app.login_start_form('work', 'https://api.example/v1')
	app.login.form_key = new_login_field('sk-test')
	app.login.pending = login_provider()
	app.login.favorites = ['model-b']
	app.login.step = .fetching
	app.login.fetching = true
	app.login.fetch_id = 7
	app.handle_login_models(LoginModelsMsg{
		id:       7
		provider: login_provider()
		models:   [
			config.ProviderModel{
				id: 'model-a'
			},
			config.ProviderModel{
				id: 'model-b'
			},
		]
	})
	assert !app.login.fetching
	assert app.login.step == .models
	assert app.login.models[0].id == 'model-b'
	assert app.login.models[1].id == 'model-a'
}

fn test_login_model_fetch_error_returns_to_form() {
	mut app := login_app()
	app.open_login(true)
	app.login_start_form('work', 'https://api.example/v1')
	app.login.form_key = new_login_field('sk-test')
	app.login.step = .fetching
	app.login.fetching = true
	app.login.fetch_id = 3
	app.handle_login_models(LoginModelsMsg{
		id:       3
		provider: login_provider()
		error:    'models request failed: status 404'
	})
	assert !app.login.fetching
	assert app.login.step == .form
	assert app.login.error.contains('could not fetch models')
}

fn test_models_picker_requires_a_provider() {
	mut app := login_app()
	app.open_models_picker()
	assert !app.login.active
	assert app.transcript.len == 1
	assert app.transcript[0].text.contains('/login')
}

fn test_models_picker_sorts_pinned_models_first() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	assert app.login.active
	assert app.login.mode == .models
	assert app.login.step == .models
	assert app.login.models[0].id == 'model-b'
	assert app.login.model_index == 0
}

fn test_ctrl_p_toggles_favorite_without_changing_the_active_model() {
	mut app := login_app()
	mut p := login_provider()
	p.favorites = []
	app.provider_store.upsert(p)
	app.provider_store.active = 'work'
	app.open_models_picker()
	assert app.login.models[0].id == 'model-a'
	assert app.login.model_index == 1 // model-b is active
	app.login.model_index = 0 // model-a
	app.login_models_key('ctrl+p', login_rune_key(''))
	assert 'model-a' in app.login.favorites
	assert app.login.models[0].id == 'model-a'
	assert app.login.pending.model == 'model-b'
	assert app.login.model_index == 0
}

fn test_selecting_a_model_activates_the_provider() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	app.login.models = [
		config.ProviderModel{
			id: 'model-c'
		},
	]
	app.login.model_index = 0
	app.login_choose_model()
	assert !app.login.active
	assert app.cfg.model == 'model-c'
	assert app.cfg.api_key == 'sk-test'
	assert app.cfg.base_url == 'https://api.example/v1'
	assert app.provider_store.active == 'work'
	assert app.provider_store.find('work') or { panic('missing') }.model == 'model-c'
	assert app.state != unsafe { nil }
}

fn test_login_persists_provider_store_and_config() {
	dir := login_temp_dir('persist')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut app := login_app()
	app.providers_path = os.join_path(dir, 'providers.toml')
	app.cfg.config_path = os.join_path(dir, 'config.toml')
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	app.login.models = [
		config.ProviderModel{
			id: 'model-c'
		},
	]
	app.login.model_index = 0
	app.login_choose_model()
	assert os.exists(app.providers_path)
	assert os.exists(app.cfg.config_path)
	store := config.load_provider_store(app.providers_path) or {
		assert false, err.msg()
		return
	}
	assert store.active == 'work'
	assert store.find('work') or { panic('missing') }.model == 'model-c'
	cfg_text := os.read_file(app.cfg.config_path) or { '' }
	assert cfg_text.contains('model = "model-c"')
	assert cfg_text.contains('api_key = "sk-test"')
}

fn test_login_escape_returns_to_provider_list() {
	mut app := login_app()
	app.open_login(false)
	app.login_start_form('work', 'https://api.example/v1')
	app.handle_key(login_key('escape'))
	assert app.login.active
	assert app.login.step == .providers
}

fn test_filtered_models_fuzzy_and_empty() {
	models := [
		config.ProviderModel{ id: 'gpt-4o' },
		config.ProviderModel{ id: 'gpt-4o-mini' },
		config.ProviderModel{ id: 'claude-sonnet' },
	]
	assert filtered_models(models, '').len == 3
	gpt := filtered_models(models, 'GPT4')
	assert gpt.len == 2
	assert gpt[0].id == 'gpt-4o'
	assert filtered_models(models, 'zzz').len == 0
}

fn test_models_picker_slash_search_filters_and_esc_clears() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	assert app.login.model_index == 0 // favorites first: model-b
	app.login_models_key('/', login_rune_key('/'))
	assert app.login.searching
	app.login_models_key('model-a', login_rune_key('model-a'))
	visible := app.visible_models()
	assert visible.len == 1 && visible[0].id == 'model-a'
	assert app.login.model_index == 0
	// Enter confirms search, keeps filter.
	app.login_models_key('enter', login_key('enter'))
	assert !app.login.searching
	assert app.login.model_filter.value() == 'model-a'
	// Esc with filter clears it without closing, selection back to active model.
	app.login_models_key('escape', login_key('escape'))
	assert app.login.active
	assert app.login.model_filter.value() == ''
	assert app.visible_models().len == 2
}

fn test_models_picker_search_esc_cancels_to_saved_filter() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	app.login_models_key('/', login_rune_key('/'))
	app.login_models_key('model-a', login_rune_key('model-a'))
	app.login_models_key('enter', login_key('enter'))
	// Re-enter search and change filter, then cancel.
	app.login_models_key('/', login_rune_key('/'))
	app.login_models_key('backspace', login_key('backspace'))
	assert app.login.model_filter.value() == 'model-'
	app.login_models_key('escape', login_key('escape'))
	assert !app.login.searching
	assert app.login.model_filter.value() == 'model-a'
	assert app.visible_models()[app.login.model_index].id == 'model-a'
}

fn test_models_picker_no_match_disables_choose_and_pin() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	app.login_models_key('/', login_rune_key('/'))
	app.login_models_key('zzz', login_rune_key('zzz'))
	assert app.visible_models().len == 0
	app.login_models_key('enter', login_key('enter'))
	assert app.login.active // confirming search does not choose
	app.login_models_key('enter', login_key('enter'))
	assert app.login.active // no match: choose is a no-op
	app.login_choose_model()
	assert app.login.active
	app.login_toggle_favorite()
	assert app.login.models.len == 2 // full list untouched
}

fn test_models_picker_filtered_choose_preserves_full_list() {
	mut app := login_app()
	app.provider_store.upsert(login_provider())
	app.provider_store.active = 'work'
	app.open_models_picker()
	app.login_models_key('/', login_rune_key('/'))
	app.login_models_key('model-a', login_rune_key('model-a'))
	app.login_models_key('enter', login_key('enter'))
	app.login_models_key('enter', login_key('enter'))
	assert !app.login.active
	assert app.cfg.model == 'model-a'
	store := app.provider_store.find('work') or { panic('missing') }
	assert store.models.len == 2
}
