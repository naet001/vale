module config

import os
import toml

const providers_file_name = 'providers.toml'

// ProviderModel is one entry fetched from an OpenAI-compatible /models
// endpoint. Optional reasoning metadata is provider-specific; empty metadata
// means the API did not report capabilities.
pub struct ProviderReasoningMetadata {
pub:
	supported_efforts []string
	default_effort    string
	default_enabled   bool
	mandatory         bool
}

// ProviderModel preserves optional provider-specific capability fields when
// present. Empty reasoning metadata means capability support is unknown.
pub struct ProviderModel {
pub:
	id                   string
	created              i64
	owned_by             string
	supported_parameters []string
	reasoning            ProviderReasoningMetadata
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

fn providers_path_from(xdg string, appdata string, home string, windows bool) string {
	if xdg != '' {
		return os.join_path(xdg, config_dir_name, providers_file_name)
	}
	if windows && appdata != '' {
		return os.join_path(appdata, config_dir_name, providers_file_name)
	}
	if windows {
		return ''
	}
	if home == '' {
		return ''
	}
	return os.join_path(home, '.config', config_dir_name, providers_file_name)
}

pub fn providers_path() string {
	return providers_path_from(os.getenv('XDG_CONFIG_HOME'), os.getenv('APPDATA'), os.home_dir(),
		os.user_os() == 'windows')
}

pub fn normalize_reasoning_metadata(metadata ProviderReasoningMetadata) ProviderReasoningMetadata {
	mut efforts := []string{}
	for effort in metadata.supported_efforts {
		value := effort.trim_space()
		if value != '' && value !in efforts {
			efforts << value
		}
	}
	return ProviderReasoningMetadata{
		supported_efforts: efforts
		default_effort:    metadata.default_effort.trim_space()
		default_enabled:   metadata.default_enabled
		mandatory:         metadata.mandatory
	}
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
			id:                   id
			created:              model.created
			owned_by:             model.owned_by.trim_space()
			supported_parameters: model.supported_parameters.clone()
			reasoning:            normalize_reasoning_metadata(model.reasoning)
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
	if !cfg.has_credentials() {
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
	if provider := store.find(store.active) {
		if model := provider_model(provider, cfg.model) {
			cfg.apply_model_reasoning_metadata(model)
		} else {
			cfg.reasoning_metadata_known = false
			cfg.reasoning_supported = false
			cfg.reasoning_default_effort = ''
			cfg.reasoning_default_enabled = false
			cfg.reasoning_mandatory = false
			if cfg.reasoning_effort_levels_configured {
				cfg.reasoning_effort_levels = cfg.configured_reasoning_effort_levels.clone()
			} else if cfg.reasoning_effort_explicit && cfg.reasoning_effort != '' {
				cfg.reasoning_effort_levels = [cfg.reasoning_effort]
			} else {
				cfg.reasoning_effort_levels = []string{}
				cfg.reasoning_effort = ''
				if cfg.effort != unsafe { nil } {
					cfg.effort.set('')
				}
			}
		}
	}
}

pub fn provider_model(provider ProviderConfig, model_id string) ?ProviderModel {
	for model in provider.models {
		if model.id == model_id {
			return model
		}
	}
	return none
}

// apply_model_reasoning_metadata uses provider-reported capabilities when
// available and explicitly configured levels otherwise. It never invents a
// generic effort list for an unknown model.
pub fn (mut cfg Config) apply_model_reasoning_metadata(model ProviderModel) {
	metadata := model.reasoning
	cfg.reasoning_supported = 'reasoning' in model.supported_parameters || metadata.supported_efforts.len > 0
		|| metadata.default_effort != '' || metadata.default_enabled || metadata.mandatory
	cfg.reasoning_metadata_known = model.supported_parameters.len > 0 || metadata.supported_efforts.len > 0
		|| metadata.default_effort != '' || metadata.default_enabled || metadata.mandatory
	cfg.reasoning_default_effort = metadata.default_effort.trim_space()
	cfg.reasoning_default_enabled = metadata.default_enabled
	cfg.reasoning_mandatory = metadata.mandatory

	if cfg.reasoning_metadata_known && !cfg.reasoning_supported {
		cfg.reasoning_effort_levels = []string{}
	} else if metadata.supported_efforts.len > 0 {
		cfg.reasoning_effort_levels = normalize_reasoning_metadata(metadata).supported_efforts
	} else if cfg.reasoning_effort_levels_configured {
		cfg.reasoning_effort_levels = cfg.configured_reasoning_effort_levels.clone()
	} else if cfg.reasoning_supported && cfg.reasoning_default_effort != '' {
		cfg.reasoning_effort_levels = [cfg.reasoning_default_effort]
	} else if cfg.reasoning_effort_explicit && cfg.reasoning_effort != '' {
		cfg.reasoning_effort_levels = [cfg.reasoning_effort]
	} else {
		cfg.reasoning_effort_levels = []string{}
	}

	current := if cfg.effort == unsafe { nil } { cfg.reasoning_effort } else { cfg.effort.get() }
	mut selected := ''
	if cfg.reasoning_effort_explicit && current in cfg.reasoning_effort_levels {
		selected = current
	} else if cfg.reasoning_default_enabled && cfg.reasoning_supported {
		if cfg.reasoning_default_effort in cfg.reasoning_effort_levels {
			selected = cfg.reasoning_default_effort
		} else if cfg.reasoning_effort_levels.len > 0 {
			selected = cfg.reasoning_effort_levels[0]
		}
	}
	cfg.reasoning_effort = selected
	if cfg.effort == unsafe { nil } {
		cfg.effort = new_effort_selection(selected)
	} else {
		cfg.effort.set(selected)
	}
}
