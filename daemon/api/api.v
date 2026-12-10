// Module api exposes the daemon over localhost HTTP+JSON with bearer-token
// auth. It is the only surface frontends use; no frontend touches SQLite.
module api

import daemon.agent
import daemon.scheduler
import daemon.store
import json2
import net.http
import strconv
import time

pub const default_addr = '127.0.0.1:8765'

@[heap]
pub struct Server {
pub:
	addr string
mut:
	store   &store.Store
	agent   &agent.Agent
	token   string
	handler &Handler     = unsafe { nil }
	http    &http.Server = unsafe { nil }
}

@[heap]
struct Handler {
mut:
	store  &store.Store = unsafe { nil }
	agent  &agent.Agent = unsafe { nil }
	token  string
	server &http.Server = unsafe { nil }
}

pub fn new_server(st &store.Store, ag &agent.Agent, token string, addr string) &Server {
	mut s := &Server{
		store: st
		agent: ag
		token: token
		addr:  if addr == '' { default_addr } else { addr }
	}
	mut h := &Handler{
		store: st
		agent: ag
		token: token
	}
	mut srv := &http.Server{
		addr:                 s.addr
		handler:              h
		show_startup_message: false
		write_timeout:        60 * time.second
	}
	h.server = srv
	s.handler = h
	s.http = srv
	return s
}

pub fn (mut s Server) listen() {
	s.http.listen_and_serve()
}

pub fn (mut s Server) stop() {
	s.http.stop()
}

fn resp(status int, body string) http.Response {
	mut r := http.Response{
		status_code: status
		body:        body
	}
	r.header.add_custom('Content-Type', 'application/json') or {}
	return r
}

fn err_resp(code string, message string) http.Response {
	status := match code {
		'invalid' { 400 }
		'unauthorized' { 401 }
		'not_found' { 404 }
		'conflict' { 409 }
		else { 500 }
	}
	body := json2.encode(ErrorBody{ error: ErrorDetail{ code: code, message: message } })
	return resp(status, body)
}

fn ok_resp(body string) http.Response {
	return resp(200, body)
}

fn (h &Handler) authorized(req http.Request) bool {
	if h.token == '' {
		return true
	}
	auth := req.header.get_custom('Authorization') or { '' }
	return auth == 'Bearer ${h.token}'
}

fn path_parts(url string) []string {
	path := url.split('?')[0]
	mut out := []string{}
	for seg in path.split('/') {
		if seg.trim_space() != '' {
			out << seg.trim_space()
		}
	}
	return out
}

fn query_param(url string, key string) string {
	parts := url.split('?')
	if parts.len < 2 {
		return ''
	}
	for pair in parts[1].split('&') {
		kv := pair.split('=')
		if kv.len == 2 && kv[0] == key {
			return kv[1]
		}
	}
	return ''
}

fn query_int(url string, key string, fallback int) int {
	raw := query_param(url, key)
	if raw == '' {
		return fallback
	}
	return strconv.atoi(raw) or { fallback }
}

struct CreateConversationReq {
	title string
	cwd   string
}

struct SendMessageReq {
	text string
}

struct CreateRunReq {
	prompt          string
	conversation_id string
	title           string
	cwd             string
}

struct CreateScheduleReq {
	name            string
	cron            string
	prompt          string
	conversation_id string
}

struct FactReq {
	key   string
	value string
}

struct ApproveReq {
	approved bool
}

struct SteerReq {
	text string
}

struct ErrorDetail {
	code    string
	message string
}

struct ErrorBody {
	error ErrorDetail
}

struct RunAccepted {
	ok              bool = true
	run_id          string
	conversation_id string @[omitempty]
}

struct CancelResp {
	ok               bool = true
	cancel_requested bool
	state            string
}

struct ProviderInfo {
	configured bool
	model      string
	base_url   string
	effort     string
}

struct DoctorResp {
	ok             bool = true
	db_path        string
	schema_version int
	conversations  int
	schedules      int
	facts          int
	runs_queued    int
	runs_running   int
	runs_awaiting  int
	provider       ProviderInfo
}

struct EventsResp {
	events   []store.Event
	head_seq i64
}

struct ListResp {
	conversations []store.Conversation @[omitempty]
	messages      []store.Message      @[omitempty]
	runs          []store.Run          @[omitempty]
	schedules     []store.Schedule     @[omitempty]
	facts         []store.Fact         @[omitempty]
}

fn convo_json(c store.Conversation) string {
	return json2.encode(c)
}

fn (h &Handler) handle(req http.Request) http.Response {
	url := req.url
	if url == '/healthz' || url.starts_with('/healthz?') {
		return ok_resp('{"ok":true}')
	}
	if !h.authorized(req) {
		return err_resp('unauthorized', 'missing or invalid bearer token')
	}
	parts := path_parts(url)
	if parts.len == 0 || parts[0] != 'v1' {
		return err_resp('not_found', 'unknown route `${req.url}`')
	}
	if parts.len >= 2 && parts[1] == 'admin' && parts.len == 3 && parts[2] == 'doctor' {
		if req.method != .get {
			return err_resp('invalid', 'doctor requires GET')
		}
		return h.doctor()
	}
	if parts.len >= 2 && parts[1] == 'admin' && parts.len == 3 && parts[2] == 'shutdown' {
		if req.method != .post {
			return err_resp('invalid', 'shutdown requires POST')
		}
		spawn h.shutdown()
		return ok_resp('{"ok":true}')
	}
	if parts.len >= 2 {
		match parts[1] {
			'conversations' {
				return h.conversations(req, parts)
			}
			'runs' {
				return h.runs(req, parts)
			}
			'schedules' {
				return h.schedules(req, parts)
			}
			'facts' {
				return h.facts(req, parts)
			}
			'events' {
				return h.events(req)
			}
			else {
				return err_resp('not_found', 'unknown route `${req.url}`')
			}
		}
	}
	return err_resp('not_found', 'unknown route `${req.url}`')
}

fn (h &Handler) shutdown() {
	time.sleep(50 * time.millisecond)
	if h.server != unsafe { nil } {
		h.server.stop()
	}
}

fn (mut h Handler) conversations(req http.Request, parts []string) http.Response {
	if parts.len == 2 {
		if req.method == .post {
			body := json2.decode[CreateConversationReq](req.data) or { CreateConversationReq{} }
			c := h.store.create_conversation(body.title, body.cwd) or {
				return err_resp('internal', '${err}')
			}
			return resp(201, convo_json(c))
		}
		if req.method == .get {
			list := h.store.list_conversations() or { return err_resp('internal', '${err}') }
			return ok_resp(json2.encode({
				'conversations': list
			}))
		}
	}
	if parts.len == 3 && req.method == .get {
		msgs := h.store.messages_for(parts[2]) or { return err_resp('internal', '${err}') }
		return ok_resp(json2.encode({
			'messages': msgs
		}))
	}
	if parts.len == 4 && parts[3] == 'messages' && req.method == .post {
		if !h.store.conversation_exists(parts[2]) {
			return err_resp('not_found', 'unknown conversation `${parts[2]}`')
		}
		body := json2.decode[SendMessageReq](req.data) or {
			return err_resp('invalid', 'invalid JSON body: ${err}')
		}
		if body.text.trim_space() == '' {
			return err_resp('invalid', 'text is required')
		}
		h.store.add_message(parts[2], 'user', body.text, '', '') or {
			return err_resp('internal', '${err}')
		}
		run := h.store.create_run('', parts[2], 'chat', body.text) or {
			return err_resp('internal', '${err}')
		}
		h.store.record_event(run.id, 'run_queued', body.text) or {}
		return resp(202, json2.encode(RunAccepted{ run_id: run.id }))
	}
	return err_resp('not_found', 'unknown route `${req.url}`')
}

fn run_json(r store.Run) string {
	return json2.encode(r)
}

fn (mut h Handler) runs(req http.Request, parts []string) http.Response {
	if parts.len == 2 {
		if req.method == .post {
			body := json2.decode[CreateRunReq](req.data) or { CreateRunReq{} }
			if body.prompt.trim_space() == '' {
				return err_resp('invalid', 'prompt is required')
			}
			mut convo_id := body.conversation_id
			if convo_id == '' {
				c := h.store.create_conversation(body.title, body.cwd) or {
					return err_resp('internal', '${err}')
				}
				convo_id = c.id
			} else if !h.store.conversation_exists(convo_id) {
				return err_resp('not_found', 'unknown conversation `${convo_id}`')
			}
			h.store.add_message(convo_id, 'user', body.prompt, '', '') or {
				return err_resp('internal', '${err}')
			}
			run := h.store.create_run('', convo_id, 'chat', body.prompt) or {
				return err_resp('internal', '${err}')
			}
			h.store.record_event(run.id, 'run_queued', body.prompt) or {}
			return resp(202, json2.encode(RunAccepted{ run_id: run.id, conversation_id: convo_id }))
		}
		if req.method == .get {
			list := h.store.list_runs(50) or { return err_resp('internal', '${err}') }
			return ok_resp(json2.encode(ListResp{ runs: list }))
		}
	}
	if parts.len == 3 && req.method == .get {
		run := h.store.get_run(parts[2]) or { return err_resp('not_found', '${err.msg()}') }
		return ok_resp(run_json(run))
	}
	if parts.len == 4 && parts[3] == 'approve' && req.method == .post {
		body := json2.decode[ApproveReq](req.data) or { ApproveReq{ approved: true } }
		run := h.store.get_run(parts[2]) or { return err_resp('not_found', '${err.msg()}') }
		if run.state != 'awaiting_approval' {
			return err_resp('conflict', 'run `${parts[2]}` is not awaiting approval (state ${run.state})')
		}
		// Resume off the HTTP handler: continuing the turn can take as long
		// as a full model round-trip. Clients poll /v1/runs/:id or /v1/events.
		spawn h.agent.resume(parts[2], body.approved)
		return resp(202, json2.encode(RunAccepted{ run_id: run.id }))
	}
	if parts.len == 4 && parts[3] == 'steer' && req.method == .post {
		body := json2.decode[SteerReq](req.data) or { SteerReq{} }
		if body.text.trim_space() == '' {
			return err_resp('invalid', 'text is required')
		}
		run := h.store.get_run(parts[2]) or { return err_resp('not_found', '${err.msg()}') }
		if run.state != 'running' {
			return err_resp('conflict', 'run `${parts[2]}` is not running (state ${run.state}); start a new run instead')
		}
		if !h.agent.steer(parts[2], body.text) {
			return err_resp('conflict', 'run `${parts[2]}` is no longer steerable')
		}
		return resp(202, json2.encode(RunAccepted{ run_id: run.id }))
	}
	if parts.len == 4 && parts[3] == 'cancel' && req.method == .post {
		changed := h.store.request_cancel(parts[2]) or {
			return err_resp('internal', '${err}')
		}
		run := h.store.get_run(parts[2]) or { return err_resp('not_found', '${err.msg()}') }
		return ok_resp(json2.encode(CancelResp{ cancel_requested: changed, state: run.state }))
	}
	return err_resp('not_found', 'unknown route `${req.url}`')
}

fn (mut h Handler) schedules(req http.Request, parts []string) http.Response {
	if parts.len == 2 {
		if req.method == .post {
			body := json2.decode[CreateScheduleReq](req.data) or {
				return err_resp('invalid', 'invalid JSON body: ${err}')
			}
			if body.name.trim_space() == '' || body.cron.trim_space() == '' || body.prompt.trim_space() == '' {
				return err_resp('invalid', 'name, cron, and prompt are required')
			}
			next := scheduler.next_fire_ms(body.cron, time.now().unix_milli()) or {
				return err_resp('invalid', '${err.msg()}')
			}
			mut convo_id := body.conversation_id
			if convo_id == '' {
				c := h.store.create_conversation(body.name, '') or {
					return err_resp('internal', '${err}')
				}
				convo_id = c.id
			} else if !h.store.conversation_exists(convo_id) {
				return err_resp('not_found', 'unknown conversation `${convo_id}`')
			}
			sch := h.store.create_schedule(body.name, body.cron, body.prompt, convo_id, next) or {
				return err_resp('internal', '${err}')
			}
			return resp(201, json2.encode(sch))
		}
		if req.method == .get {
			list := h.store.list_schedules() or { return err_resp('internal', '${err}') }
			return ok_resp(json2.encode({
				'schedules': list
			}))
		}
	}
	if parts.len == 3 && req.method == .delete {
		h.store.delete_schedule(parts[2]) or { return err_resp('internal', '${err}') }
		return ok_resp('{"ok":true}')
	}
	return err_resp('not_found', 'unknown route `${req.url}`')
}

fn (mut h Handler) facts(req http.Request, parts []string) http.Response {
	if parts.len == 2 {
		if req.method == .post {
			body := json2.decode[FactReq](req.data) or { FactReq{} }
			if body.key.trim_space() == '' {
				return err_resp('invalid', 'key is required')
			}
			h.store.upsert_fact(body.key, body.value) or { return err_resp('internal', '${err}') }
			return ok_resp('{"ok":true}')
		}
		if req.method == .get {
			list := h.store.list_facts() or { return err_resp('internal', '${err}') }
			return ok_resp(json2.encode({
				'facts': list
			}))
		}
	}
	if parts.len == 3 && req.method == .delete {
		// parts[2] is a fact key; keys with slashes are not supported in v1.
		h.store.delete_fact(parts[2]) or { return err_resp('internal', '${err}') }
		return ok_resp('{"ok":true}')
	}
	return err_resp('not_found', 'unknown route `${req.url}`')
}

fn (mut h Handler) events(req http.Request) http.Response {
	after := i64(query_int(req.url, 'after', 0))
	limit := query_int(req.url, 'limit', 200)
	mut wait_ms := query_int(req.url, 'wait_ms', 0)
	if wait_ms < 0 {
		wait_ms = 0
	}
	if wait_ms > 30000 {
		wait_ms = 30000
	}
	// Long-poll: with wait_ms > 0, hold the request until events appear or
	// the wait elapses. The stdlib server cannot flush a stream, so this is
	// the live-update mechanism for frontends (identical replay semantics).
	deadline := time.now().unix_milli() + i64(wait_ms)
	for {
		events, head := h.store.events_after(after, limit) or {
			return err_resp('internal', '${err}')
		}
		if events.len > 0 || wait_ms == 0 || time.now().unix_milli() >= deadline {
			return ok_resp(json2.encode(EventsResp{ events: events, head_seq: head }))
		}
		time.sleep(100 * time.millisecond)
	}
}

fn (mut h Handler) doctor() http.Response {
	stats := h.store.doctor_stats() or { return err_resp('internal', '${err}') }
	configured, model, base_url, effort := h.agent.provider_info()
	return ok_resp(json2.encode(DoctorResp{
		db_path:        h.store.path
		schema_version: stats.schema_version
		conversations:  stats.conversations
		schedules:      stats.schedules
		facts:          stats.facts
		runs_queued:    stats.runs_queued
		runs_running:   stats.runs_running
		runs_awaiting:  stats.runs_awaiting
		provider:       ProviderInfo{
			configured: configured
			model:      model
			base_url:   base_url
			effort:     effort
		}
	}))
}
