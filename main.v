module main

import agent
import bobatea
import config
import logging
import os

fn main() {
	mut cfg := config.load_config() or {
		eprintln('vale: ${err}')
		exit(1)
	}
	cfg.logger = logging.new_logger(cfg.log_level, cfg.log_file)
	logger := cfg.logger
	logger.info('vale start pid=${os.getpid()} model=${cfg.model} base_url=${cfg.base_url} max_steps=${cfg.max_steps} reasoning_effort=${cfg.reasoning_effort} api_key_chars=${cfg.api_key.len}')
	if cfg.reasoning_effort_warning != '' {
		logger.warn(cfg.reasoning_effort_warning)
	}
	logger.debug('config path=${config.config_path()} exists=${os.exists(config.config_path())}')
	if logger.enabled() {
		logger.info('log level=${cfg.log_level} path=${logger.path}')
	}

	mut state := &AgentState{
		agent: agent.new_agent(cfg)
	}
	mut app := App{
		cfg:        cfg
		state:      state
		transcript: [
			Line{
				kind: .info
				text: 'vale — coding agent. Type / for commands, ! for shell; Tab switches plan/build; Alt+Tab cycles reasoning effort.'
			},
		]
	}
	if cfg.reasoning_effort_warning != '' {
		app.transcript << Line{
			kind: .info
			text: 'warning: ${cfg.reasoning_effort_warning}'
		}
	}
	if logger.enabled() {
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
