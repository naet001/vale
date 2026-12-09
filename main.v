module main

import agent
import bobatea
import config
import logging
import os

fn print_help() {
	println(help_text())
}

fn help_text() string {
	return 'vale — coding agent

usage:
  vale                 start the terminal UI
  vale help            show this help
  vale daemon <cmd>    manage the daemon (run | start | stop | status)

daemon commands:
  run                  run the daemon in the foreground
  start                start the daemon in the background
  stop                 stop the running daemon
  status               show whether the daemon is running

environment:
  VALE_API_KEY, VALE_MODEL, VALE_BASE_URL   provider settings (see config)
  VALE_DAEMON_ADDR       daemon listen address (default 127.0.0.1:8765)
  VALE_DAEMON_TOKEN      daemon API token (default: generated token file)

The TUI currently runs its agent in-process; the daemon serves the same
runtime over HTTP for other frontends (see docs/api.md).'
}

fn main() {
	if os.args.len > 1 && os.args[1] == 'daemon' {
		daemon_main(os.args[2..])
		return
	}
	if os.args.len > 1 && (os.args[1] == 'help' || os.args[1] == '--help' || os.args[1] == '-h') {
		print_help()
		return
	}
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
