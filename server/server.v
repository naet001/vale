// Module server exposes the session manager over HTTP+JSON: the one Client
// API every vale frontend uses. Long-polling on the events endpoint stands
// in for SSE (the stdlib server handler returns whole responses and cannot
// flush a stream), over the same seq-based replay semantics.
module server

import json2
import net.http
import session
import strconv
import time
import wire

pub const default_addr = '127.0.0.1:8765'

// Server owns the HTTP server and the session manager behind it.
pub struct Server {
mut:
	manager session.Manager
	handler &ValeHandler = unsafe { nil }
	http    &http.Server = unsafe { nil }
	token   string
	addr    string
}

struct ValeHandler {
mut:
	manager &session.Manager = unsafe { nil }
	token   string
	server  &http.Server = unsafe { nil }
}

pub fn new_server(manager session.Manager, token string, addr string) &Server {
	mut s := &Server{
		manager: manager
		token:   token
		addr:    if addr == '' { default_addr } else { addr }
	}
	mut handler := &ValeHandler{
		manager: &s.manager
		token:   token
	}
	mut srv := &http.Server{
		addr:                 s.addr
		handler:              handler
		show_startup_message: false
		write_timeout:        60 * time.second
	}
	handler.server = srv
	s.handler = handler
	s.http = srv
	return s
}

// listen serves until stop is called (or the admin shutdown endpoint fires).
pub fn (mut s Server) listen() {
	s.http.listen_and_serve()
}

pub fn (mut s Server) stop() {
	s.http.stop()
}

fn json_response(status int, body string) http.Response {
	mut resp := http.Response{
		status_code: status
		body:        body
	}
	resp.header.add_custom('Content-Type', 'application/json') or {}
	return resp
}

fn error_response(code string, message string) http.Response {
	return json_response(status_for(code), json2.encode(wire.error_body(code, message)))
}

fn status_for(code string) int {
	return match code {
		'not_found' { 404 }
		'conflict' { 409 }
		'resync_required' { 409 }
		'invalid' { 400 }
		'unauthorized' { 401 }
		else { 500 }
	}
}

// session_error_response maps a session package error ('<code>: <msg>')
// onto an HTTP error body.
fn session_error_response(err IError) http.Response {
	msg := err.msg()
	mut code := 'internal'
	mut message := msg
	idx := msg.index(':') or { -1 }
	if idx > 0 {
		code = msg[..idx]
		message = msg[idx + 1..].trim_space()
	}
	return error_response(code, message)
}

fn (h &ValeHandler) authorized(req http.Request) bool {
	if h.token == '' {
		return true
	}
	auth := req.header.get_custom('Authorization') or { '' }
	return auth == 'Bearer ${h.token}'
}

fn query_int(url string, key string, fallback int) int {
	raw := query_param(url, key)
	if raw == '' {
		return fallback
	}
	return strconv.atoi(raw) or { fallback }
}

fn query_param(url string, key string) string {
	parts := url.split('?')
	if parts.len < 2 {
		return ''
	}
	for pair in parts[1..].join('?').split('&') {
		kv := pair.split('=')
		if kv.len == 2 && kv[0] == key {
			return kv[1]
		}
	}
	return ''
}

fn (mut h ValeHandler) shutdown_deferred() {
	time.sleep(50 * time.millisecond)
	if h.server != unsafe { nil } {
		h.server.stop()
	}
}

fn (mut h ValeHandler) handle(req http.Request) http.Response {
	url := req.url
	path := url.split('?')[0]
	segments := path.split('/').filter(it != '')

	if path == '/healthz' && req.method == .get {
		return json_response(200, json2.encode(wire.OkResponse{
			ok: true
		}))
	}
	if !h.authorized(req) {
		return error_response('unauthorized', 'missing or invalid bearer token')
	}

	// /v1/admin/shutdown
	if segments.len == 3 && segments[0] == 'v1' && segments[1] == 'admin'
		&& segments[2] == 'shutdown' && req.method == .post {
		spawn h.shutdown_deferred()
		return json_response(200, json2.encode(wire.OkResponse{
			ok: true
		}))
	}

	if segments.len < 2 || segments[0] != 'v1' || segments[1] != 'sessions' {
		return error_response('not_found', 'unknown route `${path}`')
	}

	if segments.len == 2 {
		if req.method == .post {
			mut create_req := wire.CreateSessionRequest{}
			if req.data.trim_space() != '' {
				create_req = json2.decode[wire.CreateSessionRequest](req.data) or {
					return error_response('invalid', 'invalid JSON body: ${err.msg()}')
				}
			}
			info := h.manager.create(create_req) or {
				return session_error_response(err)
			}
			return json_response(201, json2.encode(info))
		}
		if req.method == .get {
			return json_response(200, json2.encode(wire.SessionsResponse{
				sessions: h.manager.list()
			}))
		}
		return error_response('not_found', 'unknown route `${path}`')
	}

	id := segments[2]
	if segments.len == 3 {
		if req.method == .get {
			info := h.manager.get(id) or { return session_error_response(err) }
			return json_response(200, json2.encode(info))
		}
		if req.method == .delete {
			h.manager.close_session(id) or { return session_error_response(err) }
			return json_response(200, json2.encode(wire.OkResponse{
				ok: true
			}))
		}
		return error_response('not_found', 'unknown route `${path}`')
	}

	action := segments[3]
	match action {
		'turns' {
			if req.method != .post {
				return error_response('not_found', 'unknown route `${path}`')
			}
			mut turn_req := wire.TurnRequest{}
			if req.data.trim_space() != '' {
				turn_req = json2.decode[wire.TurnRequest](req.data) or {
					return error_response('invalid', 'invalid JSON body: ${err.msg()}')
				}
			}
			accepted := h.manager.start_turn(id, turn_req) or {
				return session_error_response(err)
			}
			return json_response(202, json2.encode(accepted))
		}
		'steer' {
			mut steer_req := wire.SteerRequest{}
			if req.data.trim_space() != '' {
				steer_req = json2.decode[wire.SteerRequest](req.data) or {
					return error_response('invalid', 'invalid JSON body: ${err.msg()}')
				}
			}
			accepted := h.manager.steer(id, steer_req.text) or {
				return session_error_response(err)
			}
			return json_response(202, json2.encode(accepted))
		}
		'cancel' {
			accepted := h.manager.cancel(id) or { return session_error_response(err) }
			return json_response(202, json2.encode(accepted))
		}
		'shell' {
			mut shell_req := wire.ShellRequest{}
			if req.data.trim_space() != '' {
				shell_req = json2.decode[wire.ShellRequest](req.data) or {
					return error_response('invalid', 'invalid JSON body: ${err.msg()}')
				}
			}
			accepted := h.manager.start_shell(id, shell_req) or {
				return session_error_response(err)
			}
			return json_response(202, json2.encode(accepted))
		}
		'clear' {
			ok := h.manager.clear(id) or { return session_error_response(err) }
			return json_response(200, json2.encode(ok))
		}
		'events' {
			after := i64(query_int(url, 'after', 0))
			limit := query_int(url, 'limit', 500)
			mut wait_ms := query_int(url, 'wait_ms', 0)
			if wait_ms > 30000 {
				wait_ms = 30000
			}
			if wait_ms > 0 {
				resp := h.manager.wait_events(id, after, limit, wait_ms) or {
					return session_error_response(err)
				}
				return json_response(200, json2.encode(resp))
			}
			resp := h.manager.events_after(id, after, limit) or {
				return session_error_response(err)
			}
			return json_response(200, json2.encode(resp))
		}
		else {
			return error_response('not_found', 'unknown route `${path}`')
		}
	}
}
