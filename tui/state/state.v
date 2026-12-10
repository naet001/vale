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
	note
}

pub struct Block {
pub mut:
	kind      BlockKind
	text      string
	streaming bool
}

pub struct RunView {
pub mut:
	id            string
	convo         string
	state         string
	approval_text string
	stream        string
	failed_text   string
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

// set_messages replaces a conversation's persisted blocks from the API.
// Live streaming buffers (runs still active) are preserved by the UI layer
// on top; this only swaps in the durable history.
pub fn (mut s State) set_messages(conv string, msgs []client.Message) {
	mut blocks := []Block{}
	for m in msgs {
		kind := match m.role {
			'user' { BlockKind.user }
			'assistant' { BlockKind.assistant }
			'tool' { BlockKind.tool }
			else { BlockKind.note }
		}
		// Tool-result rows and assistant tool-call rows carry raw payloads;
		// the UI truncates/collapses them for display.
		blocks << Block{ kind: kind, text: m.content }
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

pub fn (s &State) run_for(id string) ?RunView {
	return s.runs[id]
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
		'text_delta' {
			r.stream += ev.text
			r.state = 'running'
		}
		'tool_result' {
			r.state = 'running'
			s.push_block(ev.convo, .tool, ev.text)
		}
		'approval_requested' {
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
			r.state = 'completed'
			r.approval_text = ''
			final_text := if ev.text != '' { ev.text } else { r.stream }
			if final_text != '' {
				s.push_block(ev.convo, .assistant, final_text)
			}
			r.stream = ''
		}
		'run_failed' {
			r.state = 'failed'
			r.failed_text = ev.text
			r.approval_text = ''
			s.push_block(ev.convo, .note, 'run failed: ${ev.text}')
			r.stream = ''
		}
		'run_cancelled' {
			r.state = 'cancelled'
			r.approval_text = ''
			s.push_block(ev.convo, .note, 'run cancelled')
			r.stream = ''
		}
		else {
			// thinking/retry/reasoning_delta/text_end: seq bookkeeping only.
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
