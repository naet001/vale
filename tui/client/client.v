// Module client is the daemon's HTTP client for the TUI: discovery, token
// auth, typed calls, and the long-poll event loop. It has no bobatea
// dependency, so it is unit-testable without a terminal.
module client

import json2
import net.http
import os
import time

pub struct Conversation {
pub:
	id         string
	title      string
	cwd        string
	created_at i64
}

pub struct Message {
pub:
	id           i64
	conversation string
	role         string
	content      string
	tool_calls   string
	tool_call_id string
	ts           i64
}

pub struct Fact {
pub:
	id    i64
	key   string
	value string
	ts    i64
}

pub struct Schedule {
pub:
	id        string
	name      string
	cron      string
	prompt    string
	convo     string
	enabled   bool
	next_fire i64
	last_fire i64
	created   i64
}

pub struct Run {
pub:
	id                string
	schedule          string
	convo             string
	kind              string
	prompt            string
	state             string
	result            string
	error             string
	pending           string
	approval_deadline i64
	cancel_requested  bool
	created           i64
	started           i64
	finished          i64
}

pub struct Event {
pub:
	seq   i64
	run   string
	convo string
	kind  string
	text  string
	ts    i64
}

struct ConversationsResp {
	conversations []Conversation
}

struct MessagesResp {
	messages []Message
}

struct SchedulesResp {
	schedules []Schedule
}

struct FactsResp {
	facts []Fact
}

struct RunsResp {
	runs []Run
}

struct EventsResp {
	events   []Event
	head_seq i64
}

struct RunAcceptedResp {
	ok              bool
	run_id          string
	conversation_id string
}

pub struct ProviderInfo {
pub:
	configured bool
	model      string
	base_url   string
	effort     string
}

pub struct DoctorResp {
pub:
	ok             bool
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

@[heap]
pub struct Client {
pub:
	cwd string
mut:
	base  string
	token string
}

pub fn state_dir_from(xdg string, local_app_data string, home string, windows bool) string {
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

pub fn discover_state_dir() string {
	return state_dir_from(os.getenv('XDG_STATE_HOME'), os.getenv('LOCALAPPDATA'), os.home_dir(),
		os.user_os() == 'windows')
}

pub fn discover_addr() string {
	addr := os.getenv('VALE_DAEMON_ADDR').trim_space()
	return if addr == '' { '127.0.0.1:8765' } else { addr }
}

pub fn discover_token(dir string) string {
	env_token := os.getenv('VALE_DAEMON_TOKEN').trim_space()
	if env_token != '' {
		return env_token
	}
	if dir == '' {
		return ''
	}
	path := os.join_path(dir, 'token')
	if !os.exists(path) {
		return ''
	}
	content := os.read_file(path) or { return '' }
	return content.trim_space()
}

// new_client builds a client from environment discovery (VALE_DAEMON_ADDR,
// VALE_DAEMON_TOKEN, token file under the state directory).
pub fn new_client() &Client {
	dir := discover_state_dir()
	return &Client{
		base:  'http://${discover_addr()}'
		token: discover_token(dir)
		cwd:   os.getwd()
	}
}

pub fn new_client_at(addr string, token string) &Client {
	return &Client{
		base:  'http://${addr}'
		token: token
		cwd:   os.getwd()
	}
}

pub fn (c &Client) addr() string {
	return c.base
}

fn (c &Client) request(method http.Method, path string, body string, read_timeout time.Duration) !http.Response {
	mut req := http.new_request(method, '${c.base}${path}', body)
	if c.token != '' {
		req.header.add_custom('Authorization', 'Bearer ${c.token}')!
	}
	if body != '' {
		req.header.add_custom('Content-Type', 'application/json')!
	}
	req.enable_http2 = false
	req.disable_connection_reuse = true
	if read_timeout > 0 {
		req.read_timeout = read_timeout
	}
	return req.do()!
}

fn check_status(resp http.Response, what string) ! {
	if resp.status_code == 200 || resp.status_code == 201 || resp.status_code == 202 {
		return
	}
	return error('${what} failed: status ${resp.status_code} ${resp.body}')
}

pub fn (c &Client) health() bool {
	resp := http.get('${c.base}/healthz') or { return false }
	return resp.status_code == 200
}

pub fn (c &Client) doctor() !DoctorResp {
	resp := c.request(.get, '/v1/admin/doctor', '', 10 * time.second)!
	check_status(resp, 'doctor')!
	return json2.decode[DoctorResp](resp.body) or {
		return error('invalid doctor response: ${err}')
	}
}

pub fn (c &Client) list_conversations() ![]Conversation {
	resp := c.request(.get, '/v1/conversations', '', 10 * time.second)!
	check_status(resp, 'list conversations')!
	decoded := json2.decode[ConversationsResp](resp.body) or {
		return error('invalid conversations response: ${err}')
	}
	return decoded.conversations
}

pub fn (c &Client) create_conversation(title string) !Conversation {
	body := json2.encode({
		'title': title
		'cwd':   c.cwd
	})
	resp := c.request(.post, '/v1/conversations', body, 10 * time.second)!
	check_status(resp, 'create conversation')!
	return json2.decode[Conversation](resp.body) or {
		return error('invalid conversation response: ${err}')
	}
}

pub fn (c &Client) messages(conv string) ![]Message {
	// The API serves a conversation's messages at GET /v1/conversations/:id.
	resp := c.request(.get, '/v1/conversations/${conv}', '', 10 * time.second)!
	check_status(resp, 'list messages')!
	decoded := json2.decode[MessagesResp](resp.body) or {
		return error('invalid messages response: ${err}')
	}
	return decoded.messages
}

// send_message posts text to an existing conversation; returns the run id.
pub fn (c &Client) send_message(conv string, text string) !string {
	body := json2.encode({
		'text': text
	})
	resp := c.request(.post, '/v1/conversations/${conv}/messages', body, 10 * time.second)!
	check_status(resp, 'send message')!
	decoded := json2.decode[RunAcceptedResp](resp.body) or {
		return error('invalid send response: ${err}')
	}
	return decoded.run_id
}

// create_run starts a run in a new conversation (or an existing one when
// conv is non-empty); returns (conversation_id, run_id).
pub fn (c &Client) create_run(prompt string, conv string, title string) !(string, string) {
	mut payload := map[string]string{
		'prompt': prompt
	}
	if conv != '' {
		payload['conversation_id'] = conv
	}
	if title != '' {
		payload['title'] = title
	}
	if conv == '' && c.cwd != '' {
		payload['cwd'] = c.cwd
	}
	resp := c.request(.post, '/v1/runs', json2.encode(payload), 10 * time.second)!
	check_status(resp, 'create run')!
	decoded := json2.decode[RunAcceptedResp](resp.body) or {
		return error('invalid run response: ${err}')
	}
	return decoded.conversation_id, decoded.run_id
}

pub fn (c &Client) list_runs() ![]Run {
	resp := c.request(.get, '/v1/runs', '', 10 * time.second)!
	check_status(resp, 'list runs')!
	decoded := json2.decode[RunsResp](resp.body) or {
		return error('invalid runs response: ${err}')
	}
	return decoded.runs
}

pub fn (c &Client) approve(run string, approved bool) ! {
	body := json2.encode({
		'approved': approved
	})
	resp := c.request(.post, '/v1/runs/${run}/approve', body, 10 * time.second)!
	check_status(resp, 'approve run')!
}

// steer queues text into a running run (typed while it streams); the
// daemon folds it into the conversation before its next model request.
// Errors when the run is not running (HTTP 409).
pub fn (c &Client) steer(run string, text string) ! {
	body := json2.encode({
		'text': text
	})
	resp := c.request(.post, '/v1/runs/${run}/steer', body, 10 * time.second)!
	check_status(resp, 'steer run')!
}

pub fn (c &Client) cancel(run string) ! {
	resp := c.request(.post, '/v1/runs/${run}/cancel', '', 10 * time.second)!
	check_status(resp, 'cancel run')!
}

pub fn (c &Client) list_schedules() ![]Schedule {
	resp := c.request(.get, '/v1/schedules', '', 10 * time.second)!
	check_status(resp, 'list schedules')!
	decoded := json2.decode[SchedulesResp](resp.body) or {
		return error('invalid schedules response: ${err}')
	}
	return decoded.schedules
}

pub fn (c &Client) list_facts() ![]Fact {
	resp := c.request(.get, '/v1/facts', '', 10 * time.second)!
	check_status(resp, 'list facts')!
	decoded := json2.decode[FactsResp](resp.body) or {
		return error('invalid facts response: ${err}')
	}
	return decoded.facts
}

// events long-polls: with wait_ms > 0 the request blocks server-side until
// events appear or the wait elapses. The read timeout is wait + slack.
pub fn (c &Client) events(after i64, limit int, wait_ms int) !([]Event, i64) {
	timeout := if wait_ms > 0 { (wait_ms + 10000) * time.millisecond } else { 10 * time.second }
	resp := c.request(.get, '/v1/events?after=${after}&limit=${limit}&wait_ms=${wait_ms}', '',
		timeout)!
	check_status(resp, 'events')!
	decoded := json2.decode[EventsResp](resp.body) or {
		return error('invalid events response: ${err}')
	}
	return decoded.events, decoded.head_seq
}
