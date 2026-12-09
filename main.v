module main

import agent
import bobatea
import config
import logging
import os

fn main() {
	mut cfg := config.load_config_lenient() or {
		eprintln('vale: ${err}')
		exit(1)
	}
	cfg.logger = logging.new_logger(cfg.log_level, cfg.log_file)
	logger := cfg.logger
	providers_path := config.providers_path()
	mut store := config.load_provider_store(providers_path) or {
		logger.error('provider store failed: ${err}')
		eprintln('vale: ${err}')
		exit(1)
	}
	cfg.fill_from_provider(store)
	logger.info('vale start pid=${os.getpid()} model=${cfg.model} base_url=${cfg.base_url} max_steps=${cfg.max_steps} reasoning_effort=${cfg.reasoning_effort} api_key_chars=${cfg.api_key.len} providers=${store.providers.len}')
	if cfg.reasoning_effort_warning != '' {
		logger.warn(cfg.reasoning_effort_warning)
	}
	logger.debug('config path=${config.config_path()} exists=${os.exists(config.config_path())} provider_store=${providers_path}')

	mut app := App{
		cfg:            cfg
		provider_store: store
		providers_path: providers_path
	}
	if cfg.has_credentials() {
		app.state = &AgentState{
			agent: agent.new_agent(cfg)
		}
		app.transcript << Line{
			kind: .info
			text: 'vale — coding agent. Type / for commands, ! for shell; Tab switches plan/build; /effort selects a supported reasoning effort.'
		}
	} else {
		app.transcript << Line{
			kind: .info
			text: 'Welcome to vale — log in to configure a provider before chatting.'
		}
		app.open_login(true)
	}
	if cfg.reasoning_effort_warning != '' {
		app.transcript << Line{
			kind: .info
			text: 'warning: ${cfg.reasoning_effort_warning}'
		}
	}
	if logger.enabled() {
		logger.info('log level=${cfg.log_level} path=${logger.path}')
		app.transcript << Line{
			kind: .info
			text: 'log: ${logger.path} (${cfg.log_level})'
		}
	}
	mut program := bobatea.new_program(mut app, mouse: true)
	program.run() or {
		logger.error('tui failed: ${err}')
		panic(err)
	}
}
