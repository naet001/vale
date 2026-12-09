module main

// vale-daemon: the personal-assistant daemon. Layered under daemon/:
// store (SQLite) <- scheduler (cron) <- agent (turn = job) <- queue
// (worker pool) <- api (HTTP). Frontends only speak the API.

import config
import daemon.agent
import daemon.api
import daemon.queue
import daemon.scheduler
import daemon.store
import logging
import os
import time

fn state_dir() string {
	xdg := os.getenv('XDG_STATE_HOME')
	if xdg != '' {
		return os.join_path(xdg, 'vale')
	}
	if os.user_os() == 'windows' {
		appdata := os.getenv('LOCALAPPDATA')
		if appdata != '' {
			return os.join_path(appdata, 'vale')
		}
	}
	home := os.home_dir()
	if home == '' {
		return ''
	}
	return os.join_path(home, '.local', 'state', 'vale')
}

fn write_private_file(path string, content string) ! {
	parent := os.dir(path)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent, mode: 0o700) or { return error('cannot create ${parent}: ${err}') }
	}
	os.write_file(path, content) or { return error('cannot write ${path}: ${err}') }
	os.chmod(path, 0o600) or { return error('cannot restrict ${path}: ${err}') }
}

fn generate_token() string {
	mut state := u64(time.now().unix_nano()) ^ (u64(os.getpid()) * 0x9e3779b97f4a7c15)
	mut out := []u8{}
	for out.len < 64 {
		state ^= state >> 12
		state ^= state << 25
		state ^= state >> 27
		v := state * 0x2545f4914f6cdd1d
		for shift in [0, 8, 16, 24, 32, 40, 48, 56] {
			out << u8((v >> u64(shift)) & 0xff)
		}
	}
	hex := '0123456789abcdef'
	mut token := ''
	for b in out[..32] {
		token += hex[b >> 4].ascii_str()
		token += hex[b & 0x0f].ascii_str()
	}
	return token
}

fn ensure_token(dir string) !string {
	env_token := os.getenv('VALE_DAEMON_TOKEN').trim_space()
	if env_token != '' {
		return env_token
	}
	path := os.join_path(dir, 'token')
	if os.exists(path) {
		existing := os.read_file(path) or { return error('cannot read ${path}: ${err}') }
		if existing.trim_space() != '' {
			return existing.trim_space()
		}
	}
	token := generate_token()
	write_private_file(path, token + '\n')!
	return token
}

// tick_loop fires due schedules and expires stale approvals once a second.
// Missed-run policy: skip — next_after is computed from now, so fire times
// that passed while the host was off are never made up.
fn tick_loop(st &store.Store, log logging.Logger) {
	for {
		now := time.now().unix_milli()
		expired := st.expire_approvals(now) or { []store.Run{} }
		{
			for run in expired {
				st.add_message(run.convo, 'system',
					'a tool call in run ${run.id} was not approved in time and was dropped.',
					'', '') or {}
				st.record_event(run.id, 'approval_timeout', '') or {}
				log.info('approval timeout run=${run.id}')
			}
		}
		// Resolve schedules created without a next fire (agent tool).
		pending := st.pending_schedules() or { []store.Schedule{} }
		{
			for sch in pending {
				next := scheduler.next_fire_ms(sch.cron, now) or {
					log.warn('schedule ${sch.id} has invalid cron `${sch.cron}`: ${err}; disabling')
					st.advance_schedule(sch.id, -1, sch.last_fire) or {}
					continue
				}
				st.advance_schedule(sch.id, next, sch.last_fire) or {}
			}
		}
		due := st.due_schedules(now) or { []store.Schedule{} }
		{
			for sch in due {
				// Resolve/validate first; an invalid expression is
				// disabled by advancing far into the future is wrong, so
				// instead drop the schedule's next_fire to 0 (never due)
				// and log. Valid schedules fire exactly once per tick.
				next := scheduler.next_fire_ms(sch.cron, now) or {
					log.warn('schedule ${sch.id} has invalid cron `${sch.cron}`: ${err}; disabling')
					st.advance_schedule(sch.id, 0, sch.last_fire) or {}
					continue
				}
				st.add_message(sch.convo, 'user', sch.prompt, '', '') or {}
				run := st.create_run(sch.id, sch.convo, 'cron', sch.prompt) or {
					log.warn('schedule ${sch.id} enqueue failed: ${err}')
					continue
				}
				st.record_event(run.id, 'run_queued', sch.prompt) or {}
				st.advance_schedule(sch.id, next, now) or {}
				log.info('schedule fired id=${sch.id} run=${run.id}')
			}
		}
		time.sleep(1 * time.second)
	}
}

fn main() {
	dir := state_dir()
	if dir == '' {
		eprintln('vale-daemon: state directory is unavailable')
		exit(1)
	}
	token := ensure_token(dir) or {
		eprintln('vale-daemon: ${err}')
		exit(1)
	}
	mut cfg := config.load_config_lenient() or {
		eprintln('vale-daemon: config: ${err}')
		exit(1)
	}
	cfg.logger = logging.new_logger(cfg.log_level, cfg.log_file)
	if store_cfg := config.load_provider_store(config.providers_path()) {
		cfg.fill_from_provider(store_cfg)
	}
	log := cfg.logger

	db_path := os.getenv('VALE_DB').trim_space()
	db_file := if db_path != '' { db_path } else { os.join_path(dir, 'vale.db') }
	mut st := store.open_store(db_file) or {
		eprintln('vale-daemon: cannot open store ${db_file}: ${err}')
		exit(1)
	}
	st.recover_interrupted() or {}
	log.info('store opened path=${db_file}')

	ag := agent.new_agent(st, cfg, os.home_dir())
	workers_raw := os.getenv('VALE_WORKERS')
	workers := if workers_raw == '' { 2 } else { workers_raw.int() }
	mut q := queue.new_queue(st, ag, workers)
	q.start()

	spawn tick_loop(st, log)

	addr := os.getenv('VALE_DAEMON_ADDR').trim_space()
	mut srv := api.new_server(st, ag, token, addr)
	log.info('vale-daemon listening addr=${srv.addr} pid=${os.getpid()} workers=${workers}')
	println('vale-daemon listening on ${srv.addr} (pid ${os.getpid()})')
	srv.listen()
	log.info('vale-daemon stopped')
}
