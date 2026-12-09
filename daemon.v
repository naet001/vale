module main

// `vale daemon …` runs the persistent runtime frontends attach to. The
// daemon loads config once, owns every session/agent, and serves the Client
// API (see docs/api.md). It never touches bobatea: closing every frontend
// leaves it running.

import config
import logging
import net.http
import os
import server
import session
import strconv
import time

fn daemon_state_dir_from(xdg string, local_app_data string, home string, windows bool) string {
	if xdg != '' {
		return os.join_path(xdg, 'vale')
	}
	if windows && local_app_data != '' {
		return os.join_path(local_app_data, 'vale')
	}
	if home == '' {
		return ''
	}
	return os.join_path(home, '.local', 'state', 'vale')
}

fn daemon_state_dir() string {
	return daemon_state_dir_from(os.getenv('XDG_STATE_HOME'), os.getenv('LOCALAPPDATA'), os.home_dir(),
		os.user_os() == 'windows')
}

fn daemon_addr() string {
	addr := os.getenv('VALE_DAEMON_ADDR').trim_space()
	return if addr == '' { server.default_addr } else { addr }
}

fn daemon_token_path(dir string) string {
	return os.join_path(dir, 'token')
}

fn daemon_pid_path(dir string) string {
	return os.join_path(dir, 'daemon.pid')
}

fn daemon_log_path(dir string) string {
	return os.join_path(dir, 'daemon.log')
}

fn write_private_file(path string, content string) ! {
	parent := os.dir(path)
	if parent != '' && parent != '.' {
		os.mkdir_all(parent, mode: 0o700) or {
			return error('cannot create state directory ${parent}: ${err}')
		}
	}
	os.write_file(path, content) or { return error('cannot write ${path}: ${err}') }
	os.chmod(path, 0o600) or { return error('cannot restrict ${path}: ${err}') }
}

// ensure_token returns the daemon bearer token: VALE_DAEMON_TOKEN when set,
// otherwise a generated token persisted at <state>/token with 0600 perms.
fn ensure_token(dir string) !string {
	env_token := os.getenv('VALE_DAEMON_TOKEN').trim_space()
	if env_token != '' {
		return env_token
	}
	path := daemon_token_path(dir)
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

fn generate_token() string {
	mut state := u64(time.now().unix_nano()) ^ (u64(os.getpid()) * 0x9e3779b97f4a7c15)
	mut out := []u8{}
	for out.len < 64 {
		// xorshift64*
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

fn pid_alive(pid int) bool {
	if pid <= 0 {
		return false
	}
	res := os.exec(['kill', '-0', '${pid}'])
	return res.exit_code == 0
}

fn read_pid_file(dir string) int {
	path := daemon_pid_path(dir)
	if !os.exists(path) {
		return 0
	}
	contents := os.read_file(path) or { return 0 }
	return strconv.atoi(contents.trim_space()) or { 0 }
}

fn daemon_health_url() string {
	return 'http://${daemon_addr()}/healthz'
}

fn daemon_is_up() bool {
	res := http.get(daemon_health_url()) or { return false }
	return res.status_code == 200
}

fn daemon_request(method http.Method, path string, token string, body string) !http.Response {
	mut req := http.new_request(method, 'http://${daemon_addr()}${path}', body)
	if token != '' {
		req.header.add_custom('Authorization', 'Bearer ${token}')!
	}
	if body != '' {
		req.header.add_custom('Content-Type', 'application/json')!
	}
	return req.do()!
}

fn daemon_usage() string {
	return 'usage: vale daemon <run|start|stop|status|help>

  run      run the daemon in the foreground
  start    start the daemon in the background
  stop     stop the running daemon
  status   show whether the daemon is running
  help     show this help

The daemon serves the Client API (docs/api.md) on VALE_DAEMON_ADDR
(default 127.0.0.1:8765) with bearer-token auth.'
}

fn daemon_main(args []string) {
	if args.len == 0 {
		eprintln(daemon_usage())
		exit(1)
	}
	if args[0] == 'help' || args[0] == '--help' || args[0] == '-h' {
		println(daemon_usage())
		return
	}
	match args[0] {
		'run' {
			daemon_run() or {
				eprintln('vale daemon: ${err}')
				exit(1)
			}
		}
		'start' {
			daemon_start() or {
				eprintln('vale daemon: ${err}')
				exit(1)
			}
		}
		'stop' {
			daemon_stop() or {
				eprintln('vale daemon: ${err}')
				exit(1)
			}
		}
		'status' {
			daemon_status()
		}
		else {
			eprintln(daemon_usage())
			exit(1)
		}
	}
}

fn daemon_load_manager() !(session.Manager, string) {
	dir := daemon_state_dir()
	if dir == '' {
		return error('state directory is unavailable')
	}
	token := ensure_token(dir)!
	mut cfg := config.load_config_lenient() or {
		return error('${err}')
	}
	cfg.logger = logging.new_logger(cfg.log_level, cfg.log_file)
	store := config.load_provider_store(config.providers_path()) or {
		return error('provider store failed: ${err}')
	}
	cfg.fill_from_provider(store)
	if !cfg.has_credentials() {
		return error('no provider configured; run `vale` once to log in, or set VALE_API_KEY/VALE_MODEL')
	}
	return session.new_manager(cfg), token
}

fn daemon_run() ! {
	dir := daemon_state_dir()
	if dir == '' {
		return error('state directory is unavailable')
	}
	existing_pid := read_pid_file(dir)
	if pid_alive(existing_pid) {
		return error('daemon already running (pid ${existing_pid}); use `vale daemon status`')
	}
	manager, token := daemon_load_manager()!
	write_private_file(daemon_pid_path(dir), '${os.getpid()}\n')!
	defer {
		os.rm(daemon_pid_path(dir)) or {}
	}
	mut srv := server.new_server(manager, token, daemon_addr())
	println('vale daemon listening on ${daemon_addr()} (pid ${os.getpid()})')
	srv.listen()
	println('vale daemon stopped')
}

fn shell_single_quote(s string) string {
	return "'" + s.replace("'", "'\\''") + "'"
}

fn daemon_start() ! {
	dir := daemon_state_dir()
	if dir == '' {
		return error('state directory is unavailable')
	}
	existing_pid := read_pid_file(dir)
	if pid_alive(existing_pid) {
		println('vale daemon already running (pid ${existing_pid})')
		return
	}
	os.mkdir_all(dir, mode: 0o700) or { return error('cannot create ${dir}: ${err}') }
	exe := os.executable()
	log_path := daemon_log_path(dir)
	cmd := 'nohup ${shell_single_quote(exe)} daemon run >>${shell_single_quote(log_path)} 2>&1 </dev/null &'
	res := os.exec(['sh', '-c', cmd])
	if res.exit_code != 0 {
		return error('failed to spawn daemon: ${res.output.trim_space()}')
	}
	deadline := time.now().unix_milli() + 10000
	for time.now().unix_milli() < deadline {
		if daemon_is_up() {
			pid := read_pid_file(dir)
			println('vale daemon started (pid ${pid}, ${daemon_addr()})')
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('daemon did not come up; see ${log_path}')
}

fn daemon_stop() ! {
	dir := daemon_state_dir()
	if dir == '' {
		return error('state directory is unavailable')
	}
	token := ensure_token(dir)!
	if daemon_is_up() {
		res := daemon_request(.post, '/v1/admin/shutdown', token, '') or {
			return error('shutdown request failed: ${err}')
		}
		if res.status_code == 200 {
			println('vale daemon stopping')
			return
		}
		return error('shutdown failed with status ${res.status_code}')
	}
	pid := read_pid_file(dir)
	if pid_alive(pid) {
		os.exec(['kill', '${pid}'])
		println('vale daemon stopped (pid ${pid})')
		return
	}
	println('vale daemon is not running')
}

fn daemon_status() {
	dir := daemon_state_dir()
	pid := if dir == '' { 0 } else { read_pid_file(dir) }
	up := daemon_is_up()
	if up {
		println('vale daemon running (pid ${pid}, ${daemon_addr()})')
	} else if pid_alive(pid) {
		println('vale daemon pid ${pid} exists but ${daemon_addr()} is not responding')
	} else {
		println('vale daemon not running')
	}
}
