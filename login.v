module main

import agent
import bobatea
import commands
import config
import logging
import provider

// LoginMode distinguishes the first-run/login flow from the /models picker.
// Both share the provider list/model rendering and key handling.
enum LoginMode {
	login
	models
}

enum LoginStep {
	providers
	form
	fetching
	models
}

enum LoginEntryKind {
	saved
	openai
	custom
}

struct LoginEntry {
	kind           LoginEntryKind
	name           string
	detail         string
	provider_index int
}

struct LoginField {
mut:
	text   []rune
	cursor int
}

fn new_login_field(text string) LoginField {
	runes := text.runes()
	return LoginField{
		text:   runes
		cursor: runes.len
	}
}

fn (f &LoginField) value() string {
	return f.text.string()
}

fn (mut f LoginField) insert(runes []rune) {
	mut next := []rune{cap: f.text.len + runes.len}
	next << f.text[..f.cursor]
	next << runes
	next << f.text[f.cursor..]
	f.text = next
	f.cursor += runes.len
}

fn (mut f LoginField) backspace() {
	if f.cursor > 0 {
		f.text.delete(f.cursor - 1)
		f.cursor--
	}
}

fn (mut f LoginField) delete() {
	if f.cursor < f.text.len {
		f.text.delete(f.cursor)
	}
}

fn (mut f LoginField) move(delta int) {
	next := f.cursor + delta
	if next < 0 {
		f.cursor = 0
	} else if next > f.text.len {
		f.cursor = f.text.len
	} else {
		f.cursor = next
	}
}

struct LoginState {
mut:
	active         bool
	required       bool
	mode           LoginMode
	step           LoginStep
	selection      int
	field          int
	form_name      LoginField
	form_url       LoginField
	form_key       LoginField
	pending        config.ProviderConfig
	models         []config.ProviderModel
	favorites      []string
	model_index    int
	model_filter   LoginField
	searching      bool
	saved_filter   string
	saved_model_id string
	fetch_id       int
	fetching       bool
	error          string
}

// LoginModelsMsg is delivered by the background model-list request.
struct LoginModelsMsg {
	id       int
	provider config.ProviderConfig
	models   []config.ProviderModel
	error    string
}

fn normalize_base_url(raw string) string {
	mut value := raw.trim_space().trim_right('/')
	if value.ends_with('/chat/completions') {
		value = value[..value.len - '/chat/completions'.len].trim_right('/')
	}
	return value
}

fn sort_models_with_favorites(models []config.ProviderModel, favorites []string) []config.ProviderModel {
	mut pinned := []config.ProviderModel{}
	mut rest := []config.ProviderModel{}
	for model in models {
		if model.id in favorites {
			pinned << model
		} else {
			rest << model
		}
	}
	mut out := []config.ProviderModel{cap: models.len}
	out << pinned
	out << rest
	return out
}

// filtered_models returns the models matching query by fuzzy subsequence on
// id, best score first. Ties keep the input order (favorites first). An empty
// query returns the input unchanged. The full list is never mutated, so a
// filtered view cannot overwrite the stored models on choose/pin.
fn filtered_models(models []config.ProviderModel, query string) []config.ProviderModel {
	if query == '' {
		return models
	}
	mut scored := []config.ProviderModel{}
	mut scores := []int{}
	for model in models {
		if score := commands.fuzzy_score(query, model.id) {
			scored << model
			scores << score
		}
	}
	for i in 1 .. scored.len {
		mut j := i
		for j > 0 && scores[j] > scores[j - 1] {
			scored[j - 1], scored[j] = scored[j], scored[j - 1]
			scores[j - 1], scores[j] = scores[j], scores[j - 1]
			j--
		}
	}
	return scored
}

fn (app &App) visible_models() []config.ProviderModel {
	return filtered_models(app.login.models, app.login.model_filter.value())
}

fn model_index_of(models []config.ProviderModel, id string) int {
	for i, model in models {
		if model.id == id {
			return i
		}
	}
	return 0
}

fn visible_login_text(text string, cursor int, width int) (string, int) {
	if width < 1 {
		return '', 0
	}
	runes := text.runes()
	mut c := cursor
	if c < 0 {
		c = 0
	}
	if c > runes.len {
		c = runes.len
	}
	mut start := 0
	if c >= width {
		start = c - width + 1
	}
	if start > runes.len {
		start = runes.len
	}
	mut end := start + width
	if end > runes.len {
		end = runes.len
	}
	return runes[start..end].string(), c - start
}

fn login_title_color() bobatea.Color {
	return bobatea.Color{
		r: 226
		g: 228
		b: 230
	}
}

fn login_dim_color() bobatea.Color {
	return bobatea.Color{
		r: 119
		g: 126
		b: 133
	}
}

fn login_accent_color() bobatea.Color {
	return bobatea.Color{
		r: 130
		g: 145
		b: 138
	}
}

fn login_error_color() bobatea.Color {
	return bobatea.Color{
		r: 186
		g: 138
		b: 138
	}
}

fn (app &App) login_entries() []LoginEntry {
	mut entries := []LoginEntry{}
	for i, p in app.provider_store.providers {
		model := if p.model != '' { p.model } else { 'no model' }
		active := if app.provider_store.active == p.name { ' · active' } else { '' }
		entries << LoginEntry{
			kind:           .saved
			name:           p.name
			detail:         '${p.base_url} · ${model}${active}'
			provider_index: i
		}
	}
	if !app.provider_store.has_name('OpenAI') {
		entries << LoginEntry{
			kind:   .openai
			name:   'OpenAI'
			detail: 'preset · ${config.default_base_url}'
		}
	}
	entries << LoginEntry{
		kind:   .custom
		name:   'Custom - Chat Completions'
		detail: 'name, base URL, and API key'
	}
	return entries
}

fn (mut app App) open_login(required bool) {
	app.clear_input()
	mut selection := 0
	for i, p in app.provider_store.providers {
		if p.name == app.provider_store.active {
			selection = i
			break
		}
	}
	app.login = LoginState{
		active:    true
		required:  required
		mode:      .login
		step:      .providers
		selection: selection
	}
	app.follow = true
}

fn (mut app App) close_login() {
	app.login = LoginState{}
}

fn (mut app App) open_models_picker() bobatea.Cmd {
	p := app.provider_store.find(app.provider_store.active) or {
		app.command_info('no provider configured; run /login first')
		return bobatea.no_cmd
	}
	if p.models.len == 0 {
		app.command_info('no models stored for ${p.name}; run /login to refresh')
		return bobatea.no_cmd
	}
	app.clear_input()
	app.login = LoginState{
		active:    true
		mode:      .models
		step:      .models
		pending:   p
		models:    sort_models_with_favorites(p.models, p.favorites)
		favorites: p.favorites.clone()
	}
	app.login.model_index = model_index_of(app.login.models, p.model)
	app.follow = true
	return bobatea.no_cmd
}

fn (mut app App) handle_login_key(msg bobatea.KeyMsg) bobatea.Cmd {
	key_name := msg.string()
	if key_name == 'ctrl+d' {
		return bobatea.quit()
	}
	if key_name == 'ctrl+c' {
		return bobatea.no_cmd
	}
	if app.login.step == .fetching {
		if key_name == 'escape' {
			app.login.fetch_id++
			app.login.fetching = false
			app.login.step = .form
			app.login.error = 'model fetch cancelled'
		}
		return bobatea.no_cmd
	}
	match app.login.step {
		.providers {
			return app.login_providers_key(key_name)
		}
		.form {
			return app.login_form_key(key_name, msg)
		}
		.models {
			return app.login_models_key(key_name, msg)
		}
		.fetching {
			return bobatea.no_cmd
		}
	}
}

fn (mut app App) login_providers_key(key_name string) bobatea.Cmd {
	entries := app.login_entries()
	if entries.len == 0 {
		return bobatea.no_cmd
	}
	if app.login.selection < 0 {
		app.login.selection = 0
	}
	if app.login.selection >= entries.len {
		app.login.selection = entries.len - 1
	}
	match key_name {
		'up' {
			if app.login.selection > 0 {
				app.login.selection--
			}
		}
		'down' {
			if app.login.selection < entries.len - 1 {
				app.login.selection++
			}
		}
		'escape' {
			if app.login.required {
				app.login.error = 'login is required before chatting'
			} else {
				app.close_login()
			}
		}
		'enter' {
			entry := entries[app.login.selection]
			match entry.kind {
				.saved {
					return app.login_activate_saved(entry.provider_index)
				}
				.openai {
					app.login_start_form('OpenAI', config.default_base_url)
				}
				.custom {
					app.login_start_form('', '')
				}
			}
		}
		else {}
	}
	return bobatea.no_cmd
}

fn (mut app App) login_activate_saved(index int) bobatea.Cmd {
	if index < 0 || index >= app.provider_store.providers.len {
		return bobatea.no_cmd
	}
	p := app.provider_store.providers[index]
	if p.model == '' || p.models.len == 0 {
		app.login.pending = p
		app.login.favorites = p.favorites.clone()
		app.login.error = ''
		app.login.fetch_id++
		app.login.fetching = true
		app.login.step = .fetching
		return app.login_fetch_models(p, app.login.fetch_id)
	}
	app.activate_provider(p)
	app.close_login()
	app.command_info('active provider: ${p.name} · model ${p.model}')
	return bobatea.no_cmd
}

fn (mut app App) login_start_form(name string, base_url string) {
	app.login.step = .form
	app.login.field = 0
	app.login.error = ''
	app.login.form_name = new_login_field(name)
	app.login.form_url = new_login_field(base_url)
	app.login.form_key = new_login_field('')
	app.login.selection = 0
}

fn (mut app App) login_form_key(key_name string, msg bobatea.KeyMsg) bobatea.Cmd {
	match key_name {
		'up' {
			app.login.field = (app.login.field + 2) % 3
		}
		'down', 'tab' {
			app.login.field = (app.login.field + 1) % 3
		}
		'left' {
			app.login_move_cursor(-1)
		}
		'right' {
			app.login_move_cursor(1)
		}
		'home' {
			app.login_set_cursor(0)
		}
		'end' {
			app.login_set_cursor(app.login_field_len())
		}
		'backspace' {
			app.login_backspace()
		}
		'delete' {
			app.login_delete()
		}
		'escape' {
			app.login.step = .providers
			app.login.error = ''
		}
		'enter' {
			return app.login_submit_form()
		}
		else {
			if msg.k_type == .runes {
				app.login_insert(msg.runes)
			}
		}
	}
	return bobatea.no_cmd
}

fn (mut app App) login_insert(runes []rune) {
	match app.login.field {
		0 {
			app.login.form_name.insert(runes)
		}
		1 {
			app.login.form_url.insert(runes)
		}
		else {
			app.login.form_key.insert(runes)
		}
	}
}

fn (mut app App) login_backspace() {
	match app.login.field {
		0 {
			app.login.form_name.backspace()
		}
		1 {
			app.login.form_url.backspace()
		}
		else {
			app.login.form_key.backspace()
		}
	}
}

fn (mut app App) login_delete() {
	match app.login.field {
		0 {
			app.login.form_name.delete()
		}
		1 {
			app.login.form_url.delete()
		}
		else {
			app.login.form_key.delete()
		}
	}
}

fn (mut app App) login_move_cursor(delta int) {
	match app.login.field {
		0 {
			app.login.form_name.move(delta)
		}
		1 {
			app.login.form_url.move(delta)
		}
		else {
			app.login.form_key.move(delta)
		}
	}
}

fn (mut app App) login_set_cursor(position int) {
	match app.login.field {
		0 {
			app.login.form_name.cursor = position
		}
		1 {
			app.login.form_url.cursor = position
		}
		else {
			app.login.form_key.cursor = position
		}
	}
}

fn (app &App) login_field_len() int {
	return match app.login.field {
		0 { app.login.form_name.text.len }
		1 { app.login.form_url.text.len }
		else { app.login.form_key.text.len }
	}
}

fn (app &App) login_field_value(index int) string {
	return match index {
		0 { app.login.form_name.value() }
		1 { app.login.form_url.value() }
		else { app.login.form_key.value() }
	}
}

fn (app &App) login_field_cursor(index int) int {
	return match index {
		0 { app.login.form_name.cursor }
		1 { app.login.form_url.cursor }
		else { app.login.form_key.cursor }
	}
}

fn (mut app App) login_submit_form() bobatea.Cmd {
	name := app.login.form_name.value().trim_space()
	base_url := normalize_base_url(app.login.form_url.value())
	api_key := app.login.form_key.value().trim_space()
	if name == '' {
		app.login.field = 0
		app.login.error = 'provider name is required'
		return bobatea.no_cmd
	}
	if base_url == '' {
		app.login.field = 1
		app.login.error = 'base URL is required'
		return bobatea.no_cmd
	}
	if !base_url.starts_with('http://') && !base_url.starts_with('https://') {
		app.login.field = 1
		app.login.error = 'base URL must start with http:// or https://'
		return bobatea.no_cmd
	}
	if api_key == '' {
		app.login.field = 2
		app.login.error = 'API key is required'
		return bobatea.no_cmd
	}
	mut favorites := []string{}
	mut existing_models := []config.ProviderModel{}
	mut existing_model := ''
	if existing := app.provider_store.find(name) {
		favorites = existing.favorites.clone()
		existing_models = existing.models.clone()
		existing_model = existing.model
	}
	p := config.ProviderConfig{
		name:      name
		kind:      'chat_completions'
		base_url:  base_url
		api_key:   api_key
		model:     existing_model
		models:    existing_models
		favorites: favorites
	}
	app.login.pending = p
	app.login.favorites = favorites
	app.login.error = ''
	app.login.fetch_id++
	app.login.fetching = true
	app.login.step = .fetching
	return app.login_fetch_models(p, app.login.fetch_id)
}

fn (mut app App) login_fetch_models(provider_config config.ProviderConfig, id int) bobatea.Cmd {
	logger := app.cfg.logger
	cmd := bobatea.cmd_fn(fn [provider_config, id, logger] () bobatea.Msg {
		models := provider.list_models(provider_config.base_url, provider_config.api_key, logger) or {
			return LoginModelsMsg{
				id:       id
				provider: provider_config
				error:    err.msg()
			}
		}
		return LoginModelsMsg{
			id:       id
			provider: provider_config
			models:   models
		}
	})
	return bobatea.batch(cmd, tick_cmd())
}

fn (mut app App) handle_login_models(msg LoginModelsMsg) bobatea.Cmd {
	if !app.login.active || app.login.step != .fetching || msg.id != app.login.fetch_id {
		return bobatea.no_cmd
	}
	app.login.fetching = false
	if msg.error != '' {
		app.login.step = .form
		app.login.error = 'could not fetch models: ${msg.error}'
		app.cfg.logger.warn('login model fetch failed error=${logging.log_preview(msg.error, 200)}')
		return bobatea.no_cmd
	}
	app.login.pending = msg.provider
	app.login.models = sort_models_with_favorites(msg.models, app.login.favorites)
	app.login.model_index = model_index_of(app.login.models, app.login.pending.model)
	app.login.step = .models
	app.login.error = ''
	return bobatea.no_cmd
}

fn (mut app App) login_models_key(key_name string, msg bobatea.KeyMsg) bobatea.Cmd {
	visible := app.visible_models()
	if app.login.model_index < 0 {
		app.login.model_index = 0
	}
	if visible.len == 0 {
		app.login.model_index = 0
	} else if app.login.model_index >= visible.len {
		app.login.model_index = visible.len - 1
	}
	if app.login.searching {
		match key_name {
			'up' {
				if app.login.model_index > 0 {
					app.login.model_index--
				}
			}
			'down' {
				if visible.len > 0 && app.login.model_index < visible.len - 1 {
					app.login.model_index++
				}
			}
			'left' {
				app.login.model_filter.move(-1)
			}
			'right' {
				app.login.model_filter.move(1)
			}
			'home' {
				app.login.model_filter.cursor = 0
			}
			'end' {
				app.login.model_filter.cursor = app.login.model_filter.text.len
			}
			'backspace' {
				app.login.model_filter.backspace()
				app.login.model_index = 0
			}
			'delete' {
				app.login.model_filter.delete()
				app.login.model_index = 0
			}
			'enter' {
				app.login.searching = false
			}
			'escape' {
				app.login.searching = false
				app.login.model_filter = new_login_field(app.login.saved_filter)
				app.login.model_index = model_index_of(app.visible_models(), app.login.saved_model_id)
			}
			else {
				if msg.k_type == .runes {
					app.login.model_filter.insert(msg.runes)
					app.login.model_index = 0
				}
			}
		}
		return bobatea.no_cmd
	}
	match key_name {
		'/' {
			app.login.saved_filter = app.login.model_filter.value()
			if visible.len > 0 {
				app.login.saved_model_id = visible[app.login.model_index].id
			} else {
				app.login.saved_model_id = ''
			}
			app.login.searching = true
			app.login.model_filter.cursor = app.login.model_filter.text.len
		}
		'up' {
			if app.login.model_index > 0 {
				app.login.model_index--
			}
		}
		'down' {
			if visible.len > 0 && app.login.model_index < visible.len - 1 {
				app.login.model_index++
			}
		}
		'ctrl+p' {
			if visible.len > 0 {
				app.login_toggle_favorite()
			}
		}
		'enter' {
			if visible.len > 0 {
				return app.login_choose_model()
			}
		}
		'escape' {
			if app.login.model_filter.text.len > 0 {
				app.login.model_filter = LoginField{}
				app.login.model_index = model_index_of(app.login.models, app.login.pending.model)
			} else if app.login.mode == .models {
				app.close_login()
			} else {
				app.login.step = .providers
				app.login.error = ''
				app.login.pending = config.ProviderConfig{}
				app.login.models = []config.ProviderModel{}
				app.login.favorites = []string{}
				app.login.model_index = 0
				app.login.model_filter = LoginField{}
				app.login.searching = false
				app.login.saved_filter = ''
				app.login.saved_model_id = ''
			}
		}
		else {}
	}
	return bobatea.no_cmd
}

fn (mut app App) login_toggle_favorite() {
	visible := app.visible_models()
	if visible.len == 0 {
		return
	}
	if app.login.model_index < 0 || app.login.model_index >= visible.len {
		return
	}
	id := visible[app.login.model_index].id
	if id in app.login.favorites {
		mut next := []string{}
		for favorite in app.login.favorites {
			if favorite != id {
				next << favorite
			}
		}
		app.login.favorites = next
	} else {
		app.login.favorites << id
	}
	app.login.models = sort_models_with_favorites(app.login.models, app.login.favorites)
	app.login.model_index = model_index_of(app.visible_models(), id)
	if app.login.mode == .models {
		mut p := app.login.pending
		p.models = app.login.models
		p.favorites = app.login.favorites
		app.login.pending = p
		app.save_provider_record(p)
	}
}

fn (mut app App) login_choose_model() bobatea.Cmd {
	visible := app.visible_models()
	if visible.len == 0 {
		return bobatea.no_cmd
	}
	if app.login.model_index < 0 || app.login.model_index >= visible.len {
		app.login.model_index = 0
	}
	chosen := visible[app.login.model_index]
	mut p := app.login.pending
	p.model = chosen.id
	p.models = app.login.models
	p.favorites = app.login.favorites
	mode := app.login.mode
	app.activate_provider(p)
	app.close_login()
	if mode == .models {
		app.command_info('model changed to ${chosen.id} · provider ${p.name}')
	} else {
		app.command_info('logged in to ${p.name} · model ${chosen.id}')
	}
	return bobatea.no_cmd
}

fn (mut app App) save_provider_record(p config.ProviderConfig) {
	app.provider_store.upsert(p)
	if app.providers_path == '' {
		return
	}
	config.save_provider_store(app.providers_path, app.provider_store) or {
		warning := 'could not save providers: ${err.msg()}'
		app.cfg.logger.warn(warning)
		app.login.error = warning
	}
}

fn (mut app App) activate_provider(p config.ProviderConfig) {
	changed := app.provider_store.active != p.name
	app.provider_store.upsert(p)
	app.provider_store.active = p.name
	if app.providers_path != '' {
		config.save_provider_store(app.providers_path, app.provider_store) or {
			warning := 'could not save providers: ${err.msg()}'
			app.cfg.logger.warn(warning)
			app.transcript << Line{
				kind: .info
				text: 'warning: ${warning}'
			}
		}
	}
	app.cfg.base_url = p.base_url
	app.cfg.api_key = p.api_key
	app.cfg.model = p.model
	if model := config.provider_model(p, p.model) {
		app.cfg.apply_model_reasoning_metadata(model)
	} else {
		app.cfg.reasoning_metadata_known = false
		app.cfg.reasoning_supported = false
		app.cfg.reasoning_default_effort = ''
		app.cfg.reasoning_default_enabled = false
		app.cfg.reasoning_mandatory = false
		app.cfg.reasoning_effort_levels = app.cfg.configured_reasoning_effort_levels.clone()
		if !app.cfg.reasoning_effort_levels_configured && !app.cfg.reasoning_effort_explicit {
			app.cfg.reasoning_effort_levels = []string{}
			app.cfg.reasoning_effort = ''
			if app.cfg.effort != unsafe { nil } {
				app.cfg.effort.set('')
			}
		}
	}
	if app.cfg.config_path != '' {
		config.save_active_connection(app.cfg.config_path, p.base_url, p.api_key, p.model) or {
			warning := 'could not save config: ${err.msg()}'
			app.cfg.logger.warn(warning)
			app.transcript << Line{
				kind: .info
				text: 'warning: ${warning}'
			}
		}
	}
	if app.state == unsafe { nil } {
		app.state = &AgentState{
			agent: agent.new_agent(app.cfg)
		}
	} else {
		app.state.agent.reconfigure(app.cfg)
		if changed {
			app.state.agent.clear_history()
			app.transcript << Line{
				kind: .info
				text: 'provider changed to ${p.name}; model context cleared'
			}
		}
	}
}

fn (app &App) login_status() string {
	if app.login.error != '' {
		return '${app.login.error} · esc back'
	}
	return match app.login.step {
		.providers {
			if app.login.required {
				'login · ↑/↓ select · enter choose · esc required'
			} else if app.login.mode == .models {
				'models · ↑/↓ select · ctrl+p pin · enter choose · esc close'
			} else {
				'login · ↑/↓ select · enter choose · esc cancel'
			}
		}
		.form {
			'login · tab/↑↓ field · enter continue · esc back'
		}
		.fetching {
			'login · fetching models… · esc cancel'
		}
		.models {
			if app.login.searching {
				'search · type to filter · ↑/↓ select · enter confirm · esc cancel'
			} else if app.login.model_filter.text.len > 0 {
				prefix := if app.login.mode == .models { 'models' } else { 'login' }
				suffix := if app.login.mode == .models { 'esc clear' } else { 'esc clear filter' }
				'${prefix} · /${app.login.model_filter.value()} · ↑/↓ select · ctrl+p pin · enter choose · ${suffix}'
			} else if app.login.mode == .models {
				'models · / filter · ↑/↓ select · ctrl+p pin · enter choose · esc close'
			} else {
				'login · / filter · ↑/↓ select · ctrl+p pin · enter choose · esc back'
			}
		}
	}
}

fn (mut app App) draw_login_provider_row(mut ctx bobatea.Context, y int, text string, width int, selected bool) {
	if selected {
		bobatea.paint_text_on_background(mut ctx, 1, y, bobatea.Color{
			r: 52
			g: 56
			b: 61
		}, bobatea.Color{
			r: 226
			g: 228
			b: 230
		}, pad_right(text, width))
		ctx.reset_bg_color()
		ctx.reset_color()
	} else {
		ctx.set_color(login_dim_color())
		ctx.draw_text(1, y, clip_to_width(text, width))
		ctx.reset_color()
	}
}

fn (mut app App) draw_login_providers(mut ctx bobatea.Context, width int, bottom int) {
	entries := app.login_entries()
	body_width := if width - 2 < 10 { 10 } else { width - 2 }
	ctx.set_color(login_title_color())
	ctx.draw_text(1, 2, 'Login')
	ctx.reset_color()
	ctx.set_color(login_dim_color())
	ctx.draw_text(1, 3, clip_to_width('Select a provider', body_width))
	ctx.reset_color()
	top := 5
	rows := bottom - top - 1
	if rows < 1 {
		return
	}
	if app.login.selection < 0 {
		app.login.selection = 0
	}
	if app.login.selection >= entries.len {
		app.login.selection = entries.len - 1
	}
	mut start := 0
	if entries.len > rows && app.login.selection >= rows {
		start = app.login.selection - rows + 1
	}
	for i in 0 .. rows {
		idx := start + i
		if idx >= entries.len {
			break
		}
		entry := entries[idx]
		text := '${entry.name}   ${entry.detail}'
		app.draw_login_provider_row(mut ctx, top + i, text, body_width, idx == app.login.selection)
	}
	if app.login.error != '' {
		ctx.set_color(login_error_color())
		ctx.draw_text(1, bottom - 1, clip_to_width(app.login.error, body_width))
		ctx.reset_color()
	}
}

fn (mut app App) draw_login_form(mut ctx bobatea.Context, width int, bottom int) (int, int, bool) {
	body_width := if width - 2 < 10 { 10 } else { width - 2 }
	ctx.set_color(login_title_color())
	ctx.draw_text(1, 2, 'Add provider')
	ctx.reset_color()
	ctx.set_color(login_dim_color())
	ctx.draw_text(1, 3, clip_to_width('Chat Completions · enter name, base URL, and API key', body_width))
	ctx.reset_color()

	labels := ['Name', 'Base URL', 'API key']
	label_width := 11
	value_x := 1 + label_width
	mut field_width := width - value_x - 1
	if field_width < 8 {
		field_width = 8
	}
	top := 5
	mut cursor_x := value_x
	mut cursor_y := top
	mut has_cursor := false
	for i in 0 .. 3 {
		y := top + i
		if y >= bottom - 1 {
			break
		}
		active := app.login.field == i
		label := pad_right(labels[i], label_width)
		if active {
			ctx.set_color(login_accent_color())
		} else {
			ctx.set_color(login_dim_color())
		}
		ctx.draw_text(1, y, label)
		ctx.reset_color()

		value := app.login_field_value(i)
		display := if i == 2 { '•'.repeat(value.runes().len) } else { value }
		cursor := app.login_field_cursor(i)
		visible, visible_cursor := visible_login_text(display, cursor, field_width)
		if active {
			ctx.set_color(login_title_color())
			ctx.draw_text(value_x, y, pad_right(visible, field_width))
			ctx.reset_color()
			cursor_x = value_x + visible_cursor
			cursor_y = y
			has_cursor = true
		} else {
			ctx.set_color(login_dim_color())
			ctx.draw_text(value_x, y, clip_to_width(visible, field_width))
			ctx.reset_color()
		}
	}
	if app.login.error != '' {
		ctx.set_color(login_error_color())
		ctx.draw_text(1, bottom - 1, clip_to_width(app.login.error, body_width))
		ctx.reset_color()
	}
	return cursor_x, cursor_y, has_cursor
}

fn (mut app App) draw_login_fetching(mut ctx bobatea.Context, width int, bottom int) {
	body_width := if width - 2 < 10 { 10 } else { width - 2 }
	ctx.set_color(login_title_color())
	ctx.draw_text(1, 2, 'Login')
	ctx.reset_color()
	ctx.set_color(login_dim_color())
	ctx.draw_text(1, 4, clip_to_width('Fetching models from ${app.login.pending.base_url}', body_width))
	ctx.draw_text(1, 5, clip_to_width('This may take a moment. Esc cancels.', body_width))
	ctx.reset_color()
	if app.login.error != '' {
		ctx.set_color(login_error_color())
		ctx.draw_text(1, bottom - 1, clip_to_width(app.login.error, body_width))
		ctx.reset_color()
	}
}

fn (mut app App) draw_login_models(mut ctx bobatea.Context, width int, bottom int) (int, int, bool) {
	body_width := if width - 2 < 10 { 10 } else { width - 2 }
	title := if app.login.mode == .models { 'Models' } else { 'Choose a model' }
	ctx.set_color(login_title_color())
	ctx.draw_text(1, 2, title)
	ctx.reset_color()
	ctx.set_color(login_dim_color())
	mut header := 'Provider: ${app.login.pending.name}'
	if app.login.searching || app.login.model_filter.text.len > 0 {
		header = '${header} · /${app.login.model_filter.value()}'
	}
	ctx.draw_text(1, 3, clip_to_width(header, body_width))
	ctx.reset_color()
	visible := app.visible_models()
	mut cursor_x := 0
	mut has_cursor := false
	if app.login.searching {
		prefix_len := 1 + 'Provider: ${app.login.pending.name} · /'.runes().len
		mut max_len := body_width - prefix_len
		if max_len < 0 {
			max_len = 0
		}
		_, rel := visible_login_text(app.login.model_filter.value(), app.login.model_filter.cursor, max_len)
		cursor_x = prefix_len + rel
		has_cursor = true
	}
	if visible.len == 0 {
		ctx.set_color(login_error_color())
		msg := if app.login.models.len == 0 {
			'no models returned'
		} else {
			'no models match /${app.login.model_filter.value()}'
		}
		ctx.draw_text(1, 5, clip_to_width(msg, body_width))
		ctx.reset_color()
		return cursor_x, 3, has_cursor
	}
	if app.login.model_index < 0 {
		app.login.model_index = 0
	}
	if app.login.model_index >= visible.len {
		app.login.model_index = visible.len - 1
	}
	top := 5
	rows := bottom - top - 1
	if rows < 1 {
		return cursor_x, 3, has_cursor
	}
	mut start := 0
	if visible.len > rows && app.login.model_index >= rows {
		start = app.login.model_index - rows + 1
	}
	for i in 0 .. rows {
		idx := start + i
		if idx >= visible.len {
			break
		}
		model := visible[idx]
		star := if model.id in app.login.favorites { '★ ' } else { '  ' }
		active := if model.id == app.login.pending.model { ' · active' } else { '' }
		owner := if model.owned_by != '' { '   ${model.owned_by}' } else { '' }
		text := '${star}${model.id}${owner}${active}'
		app.draw_login_provider_row(mut ctx, top + i, text, body_width, idx == app.login.model_index)
	}
	if app.login.error != '' {
		ctx.set_color(login_error_color())
		ctx.draw_text(1, bottom - 1, clip_to_width(app.login.error, body_width))
		ctx.reset_color()
	}
	return cursor_x, 3, has_cursor
}

fn (mut app App) draw_login(mut ctx bobatea.Context, width int, height int) (int, int, bool) {
	bottom := height - 2
	match app.login.step {
		.providers {
			app.draw_login_providers(mut ctx, width, bottom)
			return 0, 0, false
		}
		.form {
			return app.draw_login_form(mut ctx, width, bottom)
		}
		.fetching {
			app.draw_login_fetching(mut ctx, width, bottom)
			return 0, 0, false
		}
		.models {
			return app.draw_login_models(mut ctx, width, bottom)
		}
	}
}
