module config

import os
import toml

const providers_file_name = 'providers.toml'

// ProviderModel is one entry fetched from an OpenAI-compatible /models
// endpoint. The fields are a subset of the common response shape; unknown
// fields are ignored by the decoder.
pub struct ProviderModel {
pub:
	id       string
	created  i64
	owned_by string
}

// ProviderConfig is one saved provider. kind distinguishes the login flow that
// created it; all current providers use chat completions.
pub struct ProviderConfig {
pub mut:
	name      string
	kind      string
	base_url  string
	api_key   string
	model     string
	models    []ProviderModel
	favorites []string
}

// ProviderStore is the app-managed providers.toml document.
pub struct ProviderStore {
pub mut:
	active    string
	providers []ProviderConfig
}

pub fn providers_path() string {
	xdg := os.getenv('XDG_CONFIG_HOME')
	if xdg != '' {
		return os.join_path(xdg, config_dir_name, providers_file_name)
	}
	home := os.home_dir()
	if home == '' {
		return ''
	}
	return os.join_path(home, '.config', config_dir_name, providers_file_name)
}

fn normalize_provider_models(models []ProviderModel) []ProviderModel {
	mut out := []ProviderModel{}
	mut seen := map[string]bool{}
	for model in models {
		id := model.id.trim_space()
		if id == '' || seen[id] {
			continue
		}
		seen[id] = true
		out << ProviderModel{
			id:       id
			created:  model.created
			owned_by: model.owned_by.trim_space()
		}
	}
	return out
}

fn normalize_provider(mut provider ProviderConfig) {
	provider.name = provider.name.trim_space()
	provider.kind = provider.kind.trim_space()
	if provider.kind == '' {
		provider.kind = 'chat_completions'
	}
	provider.base_url = provider.base_url.trim_space().trim_right('/')
	provider.api_key = provider.api_key.trim_space()
	provider.model = provider.model.trim_space()
	provider.models = normalize_provider_models(provider.models)
	mut favorites := []string{}
	for favorite in provider.favorites {
		value := favorite.trim_space()
		if value != '' && value !in favorites {
			favorites << value
		}
	}
	provider.favorites = favorites
}

fn normalize_provider_store(mut store ProviderStore) {
	store.active = store.active.trim_space()
	mut seen := map[string]bool{}
	mut providers := []ProviderConfig{}
	for raw in store.providers {
		mut provider := raw
		normalize_provider(mut provider)
		if provider.name == '' || seen[provider.name] {
			continue
		}
		seen[provider.name] = true
		providers << provider
	}
	store.providers = providers
}

// load_provider_store reads providers.toml. A missing file is normal and
// returns an empty store.
pub fn load_provider_store(path string) !ProviderStore {
	if path == '' || !os.exists(path) {
		return ProviderStore{}
	}
	doc := toml.parse_file(path) or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid provider store ${path}: ${msg}')
	}
	mut store := doc.decode[ProviderStore]() or {
		msg := err.msg().replace('\n', ' ').replace('\r', ' ')
		return error('invalid provider store ${path}: ${msg}')
	}
	normalize_provider_store(mut store)
	return store
}

// save_provider_store writes the store atomically with private permissions.
// The file contains API keys, so it is never created world-readable.
pub fn save_provider_store(path string, store ProviderStore) ! {
	content := toml.encode(store) + '\n'
	write_private_config(path, content)!
}

pub fn (store &ProviderStore) find(name string) ?ProviderConfig {
	for provider in store.providers {
		if provider.name == name {
			return provider
		}
	}
	return none
}

pub fn (store &ProviderStore) has_name(name string) bool {
	for provider in store.providers {
		if provider.name == name {
			return true
		}
	}
	return false
}

pub fn (mut store ProviderStore) upsert(provider ProviderConfig) {
	for i, existing in store.providers {
		if existing.name == provider.name {
			store.providers[i] = provider
			return
		}
	}
	store.providers << provider
}

// fill_from_provider supplies missing credentials from the active provider.
// Explicit environment and config values win because they are already present
// when this runs.
pub fn (mut cfg Config) fill_from_provider(store ProviderStore) {
	if cfg.has_credentials() {
		return
	}
	provider := store.find(store.active) or { return }
	if cfg.api_key == '' {
		cfg.api_key = provider.api_key.trim_space()
	}
	if cfg.model == '' {
		cfg.model = provider.model.trim_space()
	}
	if cfg.base_url == default_base_url && provider.base_url != '' {
		cfg.base_url = provider.base_url.trim_space().trim_right('/')
	}
}
