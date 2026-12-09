// Module session owns daemon runtime state: a manager of independent
// sessions, each with its own agent, workspace and configuration. Frontends
// never touch this package directly; the server package exposes it over HTTP.
//
// Session ownership rules mirror the old TUI guards: one active turn per
// session, steering/cancelling only while running, clear only while idle,
// one user shell command in flight. Every state change is appended to the
// session's sequenced event log so any client can replay what it missed.
module session

import agent
import config
import os
import shell
import skills
import sync
import time
import turn
import wire

pub const max_log_events = 10000

const drain_poll_ms = 5

// AgentFactory builds the agent for a new session. Tests inject a fake
// chatter through it; production uses the real provider-backed agent.
pub type AgentFactory = fn (config.Config, string) agent.Agent

pub struct Manager {
mut:
	cfg      config.Config
	factory  AgentFactory = unsafe { nil }
	registry skills.Registry
	mu       &sync.Mutex = sync.new_mutex()
	sessions map[string]&Session
	counter  int
}

@[heap]
pub struct Session {
mut:
	id        string
	workspace string
	model     string
	mode      agent.Mode = .build
	agent     agent.Agent
	mu        &sync.Mutex = sync.new_mutex()
	state     string      = 'idle' // idle | running
	turn_id   string
	seq       i64
	log       []wire.Event
	shell_run bool
	closed    bool
	created   i64
}

pub fn new_manager(cfg config.Config) Manager {
	return new_manager_with_factory(cfg, fn (c config.Config, ws string) agent.Agent {
		return agent.new_agent_in_workspace(c, ws)
	})
}

pub fn new_manager_with_factory(cfg config.Config, factory AgentFactory) Manager {
	return Manager{
		cfg:      cfg
		factory:  factory
		registry: skills.discover()
		sessions: {}
	}
}

pub fn (mut m Manager) create(req wire.CreateSessionRequest) !wire.SessionInfo {
	workspace := if req.workspace == '' { os.getwd() } else { req.workspace }
	if !os.is_dir(workspace) {
		return error('invalid: ' + 'workspace `${workspace}` is not a directory')
	}
	ws := os.real_path(workspace)
	mut mode := agent.Mode.build
	if req.mode == 'plan' {
		mode = agent.Mode.plan
	} else if req.mode != '' && req.mode != 'build' {
		return error('invalid: ' + 'unknown mode `${req.mode}`')
	}
	mut cfg := m.cfg
	if req.model != '' {
		cfg.model = req.model
	}
	m.mu.lock()
	m.counter++
	id := 'ses_${time.now().unix_nano()}_${m.counter}'
	m.mu.unlock()

	mut s := &Session{
		id:        id
		workspace: ws
		model:     cfg.model
		mode:      mode
		agent:     m.factory(cfg, ws)
		created:   time.now().unix_milli()
	}
	m.mu.lock()
	m.sessions[id] = s
	m.mu.unlock()
	s.append_wire(wire.Event{
		kind: 'session_created'
		text: ws
	})
	spawn s.drain_loop()
	return s.info()
}

pub fn (mut m Manager) list() []wire.SessionInfo {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	mut out := []wire.SessionInfo{}
	for s in m.sessions.values() {
		out << s.info()
	}
	out.sort(a.id < b.id)
	return out
}

pub fn (mut m Manager) get(id string) !wire.SessionInfo {
	return m.lookup(id)!.info()
}

pub fn (mut m Manager) close_session(id string) ! {
	mut s := m.lookup(id)!
	s.mu.lock()
	if s.state == 'running' {
		s.mu.unlock()
		return error('conflict: ' + 'session ${id} has a running turn')
	}
	s.closed = true
	s.mu.unlock()
	m.mu.lock()
	m.sessions.delete(id)
	m.mu.unlock()
}

// lookup returns the live session or a not_found error.
fn (mut m Manager) lookup(id string) !&Session {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	s := m.sessions[id] or {
		return error('not_found: ' + 'session `${id}` not found')
	}
	return s
}

pub fn (s &Session) info() wire.SessionInfo {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return wire.SessionInfo{
		id:             s.id
		workspace:      s.workspace
		model:          s.model
		mode:           mode_name(s.mode)
		state:          s.state
		active_turn_id: s.turn_id
		head_seq:       s.seq
		created_at:     s.created
	}
}

fn mode_name(m agent.Mode) string {
	return match m {
		.plan { 'plan' }
		.build { 'build' }
	}
}

fn parse_mode(name string, fallback agent.Mode) !agent.Mode {
	return match name {
		'' { fallback }
		'plan' { agent.Mode.plan }
		'build' { agent.Mode.build }
		else { return error('invalid: ' + 'unknown mode `${name}`') }
	}
}

fn (s &Session) is_closed() bool {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.closed
}

fn (s &Session) current_turn_id() string {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	return s.turn_id
}

// append_wire stamps seq/id/ts and appends under the session lock, trimming
// the retained log to max_log_events.
fn (mut s Session) append_wire(input wire.Event) wire.Event {
	mut ev := input
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	s.seq++
	ev.v = 1
	ev.seq = s.seq
	ev.id = 'evt_${s.seq}'
	ev.session_id = s.id
	if ev.turn_id == '' {
		ev.turn_id = s.turn_id
	}
	ev.ts = time.now().unix_milli()
	s.log << ev
	if s.log.len > max_log_events {
		s.log = s.log[s.log.len - max_log_events..].clone()
	}
	return ev
}

fn turn_event_kind(k turn.TurnEventKind) string {
	return match k {
		.thinking { wire.kind_thinking }
		.retry { wire.kind_retry }
		.reasoning_delta { wire.kind_reasoning_delta }
		.text_delta { wire.kind_text_delta }
		.text_end { wire.kind_text_end }
		.tool_start { wire.kind_tool_start }
		.tool_result { wire.kind_tool_result }
	}
}

fn (mut s Session) append_turn_event(ev turn.TurnEvent) {
	mut w := wire.Event{
		kind:     turn_event_kind(ev.kind)
		text:     ev.text
		tool:     ev.tool
		args:     ev.args
		result:   ev.result
		failed:   ev.failed
		buffered: ev.buffered
	}
	s.append_wire(w)
}

// drain_session forwards agent turn events into the sequenced log. It polls
// try_event because the agent channel is never closed; the poll is cheap and
// matches the TUI's existing drain cadence. The turn thread performs a final
// drain before appending the lifecycle event, so ordering is exact.
fn (mut s Session) drain_loop() {
	for {
		if s.is_closed() {
			return
		}
		event := s.agent.try_event() or {
			time.sleep(drain_poll_ms * time.millisecond)
			continue
		}
		s.append_turn_event(event)
	}
}

fn (mut s Session) drain_final() {
	for {
		event := s.agent.try_event() or { break }
		s.append_turn_event(event)
	}
}

// start_turn begins an async turn. Resolution of @skill/@file references in
// the text (plus explicit lists) happens daemon-side against the session
// workspace and the manager's skill registry.
pub fn (mut m Manager) start_turn(id string, req wire.TurnRequest) !wire.TurnAccepted {
	mut s := m.lookup(id)!
	mode := parse_mode(req.mode, s.mode)!
	text_skills, text_files := resolve_text_refs(req.text, m.registry, s.workspace)
	mut sel_skills := dedupe_strings(text_skills)
	for name in req.skills {
		if name != '' && name !in sel_skills && m.registry.find(name) != none {
			sel_skills << name
		}
	}
	mut sel_files := dedupe_strings(text_files)
	for path in req.files {
		resolved := resolve_explicit_file(s.workspace, path) or {
			return error('invalid: ' + 'file reference `${path}` does not resolve inside the workspace')
		}
		if resolved !in sel_files {
			sel_files << resolved
		}
	}

	s.mu.lock()
	if s.state == 'running' {
		s.mu.unlock()
		return error('conflict: ' + 'session ${id} already has a running turn')
	}
	s.turn_id = 'turn_${time.now().unix_nano()}'
	turn_id := s.turn_id
	s.state = 'running'
	s.mode = mode
	s.mu.unlock()

	if req.text != '' {
		s.append_wire(wire.Event{
			kind:    wire.kind_user_message
			text:    req.text
			turn_id: turn_id
		})
	}
	s.append_wire(wire.Event{
		kind:    wire.kind_turn_started
		turn_id: turn_id
	})
	registry := m.registry
	spawn s.run_turn_async(turn_id, req.text, mode, sel_skills, sel_files, registry)
	return wire.TurnAccepted{
		ok:         true
		session_id: id
		turn_id:    turn_id
	}
}

fn (mut s Session) run_turn_async(turn_id string, text string, mode agent.Mode, sel_skills []string, sel_files []string, registry skills.Registry) {
	result := s.agent.run_turn_with_registry_refs(text, mode, sel_skills, sel_files, registry)
	// The agent has stopped producing events; drain whatever the poller has
	// not forwarded yet so lifecycle events always follow streamed output.
	s.drain_final()
	mut ev := wire.Event{
		turn_id: turn_id
		text:    result.text
	}
	if result.error == 'cancelled' {
		ev.kind = wire.kind_turn_cancelled
	} else if result.error != '' {
		ev.kind = wire.kind_turn_failed
		ev.error = result.error
		ev.failed = true
	} else {
		ev.kind = wire.kind_turn_completed
	}
	s.append_wire(ev)
	s.mu.lock()
	if s.turn_id == turn_id {
		s.state = 'idle'
		s.turn_id = ''
	}
	s.mu.unlock()
}

pub fn (mut m Manager) steer(id string, text string) !wire.TurnAccepted {
	mut s := m.lookup(id)!
	if text.trim_space() == '' {
		return error('invalid: ' + 'steer text is required')
	}
	s.mu.lock()
	running := s.state == 'running'
	turn_id := s.turn_id
	s.mu.unlock()
	if !running {
		return error('conflict: ' + 'session ${id} has no running turn to steer')
	}
	s.agent.add_steer(text)
	s.append_wire(wire.Event{
		kind:    wire.kind_steer
		text:    text
		turn_id: turn_id
	})
	return wire.TurnAccepted{
		ok:         true
		session_id: id
		turn_id:    turn_id
	}
}

pub fn (mut m Manager) cancel(id string) !wire.TurnAccepted {
	mut s := m.lookup(id)!
	s.agent.cancel_turn()
	s.mu.lock()
	turn_id := s.turn_id
	s.mu.unlock()
	return wire.TurnAccepted{
		ok:         true
		session_id: id
		turn_id:    turn_id
	}
}

// start_shell runs a user shell command on a daemon thread, at most one per
// session. include_context queues the output for the next turn exactly like
// the TUI's `!` command; `!!` output stays display-only.
pub fn (mut m Manager) start_shell(id string, req wire.ShellRequest) !wire.ShellAccepted {
	mut s := m.lookup(id)!
	if req.command.trim_space() == '' {
		return error('invalid: ' + 'shell command is required')
	}
	s.mu.lock()
	if s.shell_run {
		s.mu.unlock()
		return error('conflict: ' + 'session ${id} already has a running shell command')
	}
	s.shell_run = true
	s.mu.unlock()
	started := s.append_wire(wire.Event{
		kind: wire.kind_shell_started
		text: req.command
	})
	spawn s.run_shell_async(req.command, req.include_context)
	return wire.ShellAccepted{
		ok:         true
		session_id: id
		id:         started.id
	}
}

fn (mut s Session) run_shell_async(command string, include_context bool) {
	result := shell.run_in_workspace(command, s.workspace)
	if include_context {
		s.agent.add_shell_context(command, result.output, result.exit_code, result.timed_out)
	}
	s.mu.lock()
	s.shell_run = false
	s.mu.unlock()
	s.append_wire(wire.Event{
		kind:      wire.kind_shell_result
		text:      command
		result:    result.output
		failed:    result.exit_code != 0
		exit_code: result.exit_code
		turn_id:   ''
	})
}

pub fn (mut m Manager) clear(id string) !wire.OkResponse {
	mut s := m.lookup(id)!
	s.mu.lock()
	if s.state == 'running' {
		s.mu.unlock()
		return error('conflict: ' + 'cannot clear session ${id} while a turn is running')
	}
	s.mu.unlock()
	s.agent.clear_history()
	s.append_wire(wire.Event{
		kind:    wire.kind_session_cleared
		turn_id: ''
	})
	return wire.OkResponse{
		ok: true
	}
}

// events_after returns retained events with seq > after (at most limit).
// If after has fallen behind the retained window the caller gets a
// resync_required error instead of a silently incomplete replay.
pub fn (mut m Manager) events_after(id string, after i64, limit int) !wire.EventsResponse {
	mut s := m.lookup(id)!
	return s.events_after(after, limit)
}

fn (s &Session) events_after(after i64, limit int) !wire.EventsResponse {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.log.len > 0 && after > 0 && after < s.log[0].seq - 1 {
		return error('resync_required: ' +
			'events after ${after} are no longer retained; replay from head_seq ${s.seq}')
	}
	mut out := []wire.Event{}
	for ev in s.log {
		if ev.seq > after {
			out << ev
			if limit > 0 && out.len >= limit {
				break
			}
		}
	}
	return wire.EventsResponse{
		events:   out
		head_seq: s.seq
	}
}

// wait_events long-polls until an event after `after` exists or the timeout
// elapses, which is how frontends follow a session without SSE support in
// the stdlib server.
pub fn (mut m Manager) wait_events(id string, after i64, limit int, timeout_ms int) !wire.EventsResponse {
	mut s := m.lookup(id)!
	deadline := time.now().unix_milli() + timeout_ms
	for {
		resp := s.events_after(after, limit)!
		if resp.events.len > 0 || time.now().unix_milli() >= deadline || s.is_closed() {
			return resp
		}
		time.sleep(25 * time.millisecond)
	}
}

fn dedupe_strings(items []string) []string {
	mut out := []string{}
	for v in items {
		if v != '' && v !in out {
			out << v
		}
	}
	return out
}
