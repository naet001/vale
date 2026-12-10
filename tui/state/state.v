// Module state is the TUI's pure view model: daemon events and API
// responses are folded into conversations, messages, runs, and approvals
// here, with no bobatea or HTTP dependency. The UI shell renders this;
// tests drive it directly.
module state

import json2
import tui.client

pub enum BlockKind {
	user
	assistant
	tool
	thinking
	note
}

pub enum ToolStatus {
	running
	success
	failure
}

// Block is one transcript row group. For .tool blocks, text holds the
// tool output (empty while running), tool_name/tool_args the call, and
// expanded whether the output is shown.
pub struct Block {
pub mut:
	kind        BlockKind
	text        string
	streaming   bool
	tool_name   string
	tool_args   string
	tool_status ToolStatus = .running
	call_id     string
	expanded    bool
}

pub struct RunView {
pub mut:
	id               string
	convo            string
	state            string
	approval_text    string
	stream           string
	failed_text      string
	thinking         bool
	thinking_started i64
	had_reasoning    bool
	activity         string
}

pub struct State {
pub mut:
	conversations []client.Conversation
	active        string
	connected     bool
	last_seq      i64
	schedules     []client.Schedule
	facts         []client.Fact
mut:
	blocks map[string][]Block // conversation id -> transcript blocks
	runs   map[string]RunView // run id -> view
}

pub fn new_state() &State {
	return &State{
		blocks: map[string][]Block{}
		runs:   map[string]RunView{}
	}
}

pub fn (mut s State) set_connected(v bool) {
	s.connected = v
}

// set_conversations replaces the conversation list. It deliberately does
// not pick an active conversation: every TUI launch starts fresh, and the
// user selects a conversation explicitly (the /resume picker).
pub fn (mut s State) set_conversations(list []client.Conversation) {
	s.conversations = list.clone()
}

pub fn (s &State) conversation(title string, id string) bool {
	for c in s.conversations {
		if c.id == id {
			return true
		}
	}
	_ = title
	return false
}

pub fn (mut s State) ensure_conversation(id string, title string) {
	for c in s.conversations {
		if c.id == id {
			return
		}
	}
	s.conversations.prepend(client.Conversation{
		id:    id
		title: if title == '' { id } else { title }
	})
	if id !in s.blocks {
		s.blocks[id] = []
	}
}

pub fn (mut s State) set_active(id string) {
	s.active = id
}

// conversations_for_cwd returns conversations filtered by exact cwd match,
// or all of them when `all` is set (the /resume picker's Tab scope toggle).
pub fn (s &State) conversations_for_cwd(cwd string, all bool) []client.Conversation {
	mut out := []client.Conversation{}
	for c in s.conversations {
		if all || c.cwd == cwd {
			out << c
		}
	}
	return out
}

struct PersistedFn {
	name      string
	arguments string
}

struct PersistedCall {
	id       string
	function PersistedFn
}

// set_messages replaces a conversation's persisted blocks from the API.
// Assistant tool_calls and tool result rows are paired into single rich
// tool blocks (header + output), matching the live event rendering, so a
// resumed conversation looks like a live one. Live streaming buffers
// (runs still active) are preserved by the UI layer on top; this only
// swaps in the durable history.
pub fn (mut s State) set_messages(conv string, msgs []client.Message) {
	mut blocks := []Block{}
	mut call_index := map[string]int{}
	for m in msgs {
		match m.role {
			'user' {
				blocks << Block{ kind: .user, text: m.content }
			}
			'assistant' {
				calls := if m.tool_calls.trim_space() != '' {
					json2.decode[[]PersistedCall](m.tool_calls) or { []PersistedCall{} }
				} else {
					[]PersistedCall{}
				}
				if m.content != '' || calls.len == 0 {
					blocks << Block{ kind: .assistant, text: m.content }
				}
				for call in calls {
					if call.id != '' {
						call_index[call.id] = blocks.len
					}
					blocks << Block{
						kind:        .tool
						tool_name:   call.function.name
						tool_args:   call.function.arguments
						tool_status: .running
						call_id:     call.id
					}
				}
			}
			'tool' {
				status := if m.content.starts_with('error:') {
					ToolStatus.failure
				} else {
					ToolStatus.success
				}
				mut paired := false
				idx := call_index[m.tool_call_id] or { -1 }
				if idx >= 0 && idx < blocks.len {
					mut b := blocks[idx]
					b.text = m.content
					b.tool_status = status
					blocks[idx] = b
					paired = true
				}
				if !paired {
					blocks << Block{
						kind:        .tool
						text:        m.content
						tool_status: status
						call_id:     m.tool_call_id
					}
				}
			}
			else {
				blocks << Block{ kind: .note, text: m.content }
			}
		}
	}
	s.blocks[conv] = blocks
}

pub fn (mut s State) add_local_user(conv string, text string) {
	s.ensure_conversation(conv, '')
	mut bs := s.blocks[conv] or { []Block{} }
	bs << Block{ kind: .user, text: text }
	s.blocks[conv] = bs
}

// remove_last_user deletes the most recent user block with the given text
// (used to roll back the optimistic echo of a send that failed).
pub fn (mut s State) remove_last_user(conv string, text string) {
	mut bs := s.blocks[conv] or { return }
	mut idx := bs.len - 1
	for idx >= 0 {
		if bs[idx].kind == .user && bs[idx].text == text {
			bs.delete(idx)
			break
		}
		idx--
	}
	s.blocks[conv] = bs
}

pub fn (s &State) blocks_for(conv string) []Block {
	return s.blocks[conv] or { []Block{} }
}

pub fn (mut s State) set_schedules(list []client.Schedule) {
	s.schedules = list.clone()
}

pub fn (mut s State) set_facts(list []client.Fact) {
	s.facts = list.clone()
}

struct PendingFn {
	name      string
	arguments string
}

struct PendingToolCall {
	function PendingFn
}

struct PendingPayload {
	calls []PendingToolCall
	index int
}

// seed_runs reconstructs live/parked run views from the daemon's run list
// (used at startup so a restart mid-approval still shows the banner).
pub fn (mut s State) seed_runs(runs []client.Run) {
	for r in runs {
		if r.state == 'completed' || r.state == 'failed' || r.state == 'cancelled' {
			continue
		}
		mut view := RunView{
			id:    r.id
			convo: r.convo
			state: r.state
		}
		if r.state == 'awaiting_approval' && r.pending.trim_space() != '' {
			payload := json2.decode[PendingPayload](r.pending) or { PendingPayload{} }
			if payload.index < payload.calls.len {
				call := payload.calls[payload.index]
				view.approval_text = '${call.function.name}: ${call.function.arguments}'
			}
		}
		s.runs[r.id] = view
		if r.convo != '' {
			s.ensure_conversation(r.convo, '')
		}
	}
}

// add_local_run registers a just-submitted run before its first daemon
// event arrives (the daemon records provider events after each model
// request returns, so a slow stream would otherwise look idle and the
// shell could not steer into the live run). Later events overwrite it.
pub fn (mut s State) add_local_run(conv string, run_id string) {
	if run_id == '' {
		return
	}
	mut r := s.runs[run_id] or {
		RunView{
			id:    run_id
			convo: conv
			state: 'running'
		}
	}
	if r.convo == '' {
		r.convo = conv
	}
	if r.state == '' || r.state == 'queued' {
		r.state = 'running'
	}
	s.runs[run_id] = r
}

pub fn (s &State) run_for(id string) ?RunView {
	return s.runs[id]
}

// active_run_for returns the conversation's live run view, preferring
// running over queued over awaiting approval (one conversation normally
// has at most one). Returns none when no run is live.
pub fn (s &State) active_run_for(conv string) ?RunView {
	for wanted in ['running', 'queued', 'awaiting_approval'] {
		for r in s.runs.values() {
			if r.convo == conv && r.state == wanted {
				return r
			}
		}
	}
	return none
}

// toggle_tool flips a tool block's expanded flag (click-to-expand in the
// shell). It reports whether such a block existed.
pub fn (mut s State) toggle_tool(conv string, idx int) bool {
	mut bs := s.blocks[conv] or { return false }
	if idx < 0 || idx >= bs.len || bs[idx].kind != .tool {
		return false
	}
	bs[idx].expanded = !bs[idx].expanded
	s.blocks[conv] = bs
	return true
}

pub fn (s &State) convo_has_active_run(conv string) bool {
	for r in s.runs.values() {
		if r.convo == conv && (r.state == 'running' || r.state == 'queued' || r.state == 'awaiting_approval') {
			return true
		}
	}
	return false
}

// pending_approval_for returns (run_id, prompt text) for the conversation's
// parked approval, or ('', '') when none is waiting.
pub fn (s &State) pending_approval_for(conv string) (string, string) {
	for id, r in s.runs {
		if r.convo == conv && r.state == 'awaiting_approval' && r.approval_text != '' {
			return id, r.approval_text
		}
	}
	return '', ''
}

fn (mut s State) run_view(ev client.Event) RunView {
	mut r := s.runs[ev.run] or {
		RunView{
			id:    ev.run
			convo: ev.convo
			state: 'running'
		}
	}
	if r.convo == '' {
		r.convo = ev.convo
	}
	return r
}

fn (mut s State) push_block(conv string, kind BlockKind, text string) {
	if conv == '' {
		return
	}
	s.ensure_conversation(conv, '')
	mut bs := s.blocks[conv] or { []Block{} }
	bs << Block{ kind: kind, text: text }
	s.blocks[conv] = bs
}

fn pad_two(value int) string {
	return if value < 10 { '0${value}' } else { '${value}' }
}

fn format_thought_duration(ms i64) string {
	if ms < 1_000 {
		return '<1s'
	}
	seconds := ms / 1_000
	if seconds < 60 {
		return '${seconds}s'
	}
	minutes := seconds / 60
	if minutes < 60 {
		return '${minutes}m ${pad_two(int(seconds % 60))}s'
	}
	hours := minutes / 60
	return '${hours}h ${pad_two(int(minutes % 60))}m'
}

// finish_thinking closes the run's open thought block at end_ts. A
// collapsed "Thought for Xs" block is appended only when reasoning
// actually streamed during it (the daemon records reasoning_delta
// events with empty text, so the event kind itself is the signal).
fn (mut s State) finish_thinking(mut r &RunView, conv string, end_ts i64) {
	if !r.thinking {
		return
	}
	if r.had_reasoning && conv != '' {
		end := if end_ts > 0 { end_ts } else { r.thinking_started }
		s.push_block(conv, .thinking, 'Thought for ${format_thought_duration(end - r.thinking_started)}')
	}
	r.thinking = false
	r.had_reasoning = false
	r.thinking_started = 0
	r.activity = ''
}

// flush_stream turns the run's accumulated streaming buffer into a
// durable assistant block. Needed when a steer or a tool call extends
// the run: run_completed only carries the final text, so without this
// the intermediate streamed text would vanish from the transcript.
fn (mut s State) flush_stream(mut r &RunView, conv string) {
	if r.stream != '' && conv != '' {
		s.push_block(conv, .assistant, r.stream)
		r.stream = ''
	}
}

// split_tool_text splits a recorded "<name>: <payload>" tool event text
// at the first ": " (tool names never contain one).
fn split_tool_text(text string) (string, string) {
	i := text.index(': ') or { return text, '' }
	return text[..i], text[i + 2..]
}

fn tool_status_for(result string) ToolStatus {
	return if result.starts_with('error:') { .failure } else { .success }
}

// attach_tool_result folds a tool_result payload into the most recent
// still-running tool block (paired by tool_start), or appends a fresh
// completed block when no header was seen (older daemon events).
fn (mut s State) attach_tool_result(conv string, name string, result string) {
	if conv == '' {
		return
	}
	s.ensure_conversation(conv, '')
	mut bs := s.blocks[conv] or { []Block{} }
	for idx := bs.len - 1; idx >= 0; idx-- {
		if bs[idx].kind == .tool && bs[idx].tool_status == .running
			&& (bs[idx].tool_name == name || bs[idx].tool_name == '') {
			if bs[idx].tool_name == '' {
				bs[idx].tool_name = name
			}
			bs[idx].text = result
			bs[idx].tool_status = tool_status_for(result)
			s.blocks[conv] = bs
			return
		}
	}
	bs << Block{
		kind:        .tool
		text:        result
		tool_name:   name
		tool_status: tool_status_for(result)
	}
	s.blocks[conv] = bs
}

// apply_event folds one daemon event into the view model. Unknown kinds are
// recorded in seq order only.
pub fn (mut s State) apply_event(ev client.Event) {
	if ev.seq > s.last_seq {
		s.last_seq = ev.seq
	}
	if ev.run == '' {
		return
	}
	mut r := s.run_view(ev)
	if ev.convo != '' {
		s.ensure_conversation(ev.convo, '')
	}
	match ev.kind {
		'run_queued' {
			r.state = 'queued'
			// A remotely-started run (cron/other frontend): show its prompt
			// once. Locally-sent messages already added their user block.
			if ev.convo != '' && !s.block_exists(ev.convo, .user, ev.text) {
				s.push_block(ev.convo, .user, ev.text)
			}
		}
		'run_started' {
			r.state = 'running'
		}
		'thinking' {
			if !r.thinking {
				r.thinking = true
				r.thinking_started = ev.ts
				r.had_reasoning = false
			}
			r.state = 'running'
			r.activity = ''
		}
		'retry' {
			r.state = 'running'
			r.activity = ev.text
		}
		'reasoning_delta' {
			if !r.thinking {
				r.thinking = true
				r.thinking_started = ev.ts
			}
			r.had_reasoning = true
			r.state = 'running'
		}
		'text_delta' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.stream += ev.text
			r.state = 'running'
		}
		'text_end' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.state = 'running'
		}
		'tool_start' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			s.flush_stream(mut &r, ev.convo)
			r.state = 'running'
			name, args := split_tool_text(ev.text)
			if ev.convo != '' {
				s.ensure_conversation(ev.convo, '')
				mut bs := s.blocks[ev.convo] or { []Block{} }
				bs << Block{
					kind:        .tool
					tool_name:   name
					tool_args:   args
					tool_status: .running
				}
				s.blocks[ev.convo] = bs
			}
		}
		'tool_result' {
			r.state = 'running'
			name, result := split_tool_text(ev.text)
			s.attach_tool_result(ev.convo, name, result)
		}
		'steer' {
			s.flush_stream(mut &r, ev.convo)
			// The sending front-end already echoed the text locally;
			// show it once here for everyone else.
			if ev.convo != '' && !s.block_exists(ev.convo, .user, ev.text) {
				s.push_block(ev.convo, .user, ev.text)
			}
		}
		'approval_requested' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.state = 'awaiting_approval'
			r.approval_text = ev.text
		}
		'approval_granted', 'approval_rejected' {
			r.state = 'running'
			r.approval_text = ''
		}
		'approval_timeout' {
			r.state = 'approval_timeout'
			r.approval_text = ''
			s.push_block(ev.convo, .note, 'approval timed out; tool call dropped')
		}
		'run_completed' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.state = 'completed'
			r.approval_text = ''
			final_text := if ev.text != '' { ev.text } else { r.stream }
			if final_text != '' {
				s.push_block(ev.convo, .assistant, final_text)
			}
			r.stream = ''
		}
		'run_failed' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.state = 'failed'
			r.failed_text = ev.text
			r.approval_text = ''
			s.push_block(ev.convo, .note, 'run failed: ${ev.text}')
			r.stream = ''
		}
		'run_cancelled' {
			s.finish_thinking(mut &r, ev.convo, ev.ts)
			r.state = 'cancelled'
			r.approval_text = ''
			s.push_block(ev.convo, .note, 'run cancelled')
			r.stream = ''
		}
		else {
			// Unknown kinds: seq bookkeeping only.
		}
	}
	s.runs[ev.run] = r
}

fn (s &State) block_exists(conv string, kind BlockKind, text string) bool {
	for b in s.blocks[conv] or { []Block{} } {
		if b.kind == kind && b.text == text {
			return true
		}
	}
	return false
}

// stream_for returns the in-progress assistant text for a conversation's
// active run, or '' when nothing is streaming.
pub fn (s &State) stream_for(conv string) string {
	for r in s.runs.values() {
		if r.convo == conv && r.stream != '' {
			return r.stream
		}
	}
	return ''
}
