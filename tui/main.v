module main

// vale-tui: a thin terminal client for vale-daemon. It owns no agent state:
// it discovers the daemon (env + token file), renders whatever the daemon
// reports, and sends instructions over HTTP. The daemon runs 24/7 under
// systemd with or without this frontend attached.

import bobatea
import os
import time
import tui.client
import tui.state

enum ViewKind {
	chat
	schedules
	facts
}

pub struct App {
pub mut:
	cl            &client.Client
	st            &state.State
	input         []rune
	cursor        int
	view          ViewKind = .chat
	sidebar       bool     = true
	sidebar_focus bool
	sidebar_sel   int
	scroll        int
	follow        bool = true
	last_lines    int
	last_body_h   int
	notice        string
	win_width     int
	win_height    int
}

struct LoadedMsg {
	conversations []client.Conversation
	schedules     []client.Schedule
	facts         []client.Fact
	messages      []client.Message
	active        string
	ok            bool
	err           string
}

struct EventsMsg {
	events []client.Event
	head   i64
}

struct StatusMsg {
	connected bool
	err       string
}

struct ResyncMsg {}

struct SentMsg {
	conv   string
	run_id string
	text   string
	err    string
}

struct ApproveMsg {
	err string
}

struct RefreshMsg {
	conversations []client.Conversation
	schedules     []client.Schedule
	facts         []client.Fact
	ok            bool
	err           string
}

fn tick_interval() time.Duration {
	return 80 * time.millisecond
}

fn (mut app App) load_cmd() bobatea.Cmd {
	cl := app.cl
	active := app.st.active
	return bobatea.cmd_fn(fn [cl, active] () bobatea.Msg {
		convos := cl.list_conversations() or {
			return LoadedMsg{ ok: false, err: err.msg() }
		}
		schedules := cl.list_schedules() or { []client.Schedule{} }
		facts := cl.list_facts() or { []client.Fact{} }
		mut act := active
		if act == '' && convos.len > 0 {
			act = convos[0].id
		}
		mut msgs := []client.Message{}
		if act != '' {
			msgs = cl.messages(act) or { []client.Message{} }
		}
		return LoadedMsg{
			conversations: convos
			schedules:     schedules
			facts:         facts
			messages:      msgs
			active:        act
			ok:            true
		}
	})
}

fn (mut app App) refresh_cmd() bobatea.Cmd {
	cl := app.cl
	return bobatea.cmd_fn(fn [cl] () bobatea.Msg {
		convos := cl.list_conversations() or {
			return RefreshMsg{ ok: false, err: err.msg() }
		}
		schedules := cl.list_schedules() or { []client.Schedule{} }
		facts := cl.list_facts() or { []client.Fact{} }
		return RefreshMsg{
			conversations: convos
			schedules:     schedules
			facts:         facts
			ok:            true
		}
	})
}

// poll_loop is the long-poll thread: it owns the event stream for the whole
// process lifetime and pushes messages into the program queue directly
// (the same mechanism bobatea's tick threads use). A cmd-chain poller was
// tried first and intermittently stalled; a dedicated thread cannot.
fn poll_loop(prog &bobatea.App, cl &client.Client) {
	// Start at the current head: history is seeded synchronously in main(),
	// and replaying old events would duplicate blocks already loaded.
	mut after := i64(0)
	_, head_at_start := cl.events(0, 1, 0) or { []client.Event{}, i64(0) }
	after = head_at_start
	mut connected := cl.health()
	prog.send(StatusMsg{ connected: connected })
	mut backoff_ms := i64(250)
	for {
		events, _head := cl.events(after, 200, 10000) or {
			if connected {
				connected = false
				prog.send(StatusMsg{ connected: false, err: err.msg() })
			}
			time.sleep(time.Duration(backoff_ms) * time.millisecond)
			if backoff_ms < 5000 {
				backoff_ms *= 2
			}
			continue
		}
		backoff_ms = 250
		if !connected {
			connected = true
			prog.send(StatusMsg{ connected: true })
			prog.send(ResyncMsg{})
		}
		if events.len > 0 {
			after = events[events.len - 1].seq
			prog.send(EventsMsg{ events: events, head: after })
		}
	}
}

fn (mut app App) messages_cmd(conv string) bobatea.Cmd {
	cl := app.cl
	return bobatea.cmd_fn(fn [cl, conv] () bobatea.Msg {
		msgs := cl.messages(conv) or { []client.Message{} }
		return LoadedMsg{
			messages: msgs
			active:   conv
			ok:       true
		}
	})
}

pub fn (mut app App) init() bobatea.Cmd {
	return bobatea.no_cmd
}

// scroll_by moves the transcript offset (positive = back into history).
// Every scroll input — PgUp/PgDn, arrows, mouse wheel — goes through here so
// follow-tail semantics stay identical: scrolling up breaks follow, reaching
// the bottom (offset <= 0) re-engages it.
fn (mut app App) scroll_by(delta int) {
	if delta > 0 {
		// Clamp at the history top: the largest offset that still fills the
		// pane (first line at the top). Metrics come from the last render.
		mut max_offset := app.last_lines - app.last_body_h
		if max_offset < 0 {
			max_offset = 0
		}
		if max_offset == 0 {
			return
		}
		app.follow = false
		app.scroll += delta
		if app.scroll > max_offset {
			app.scroll = max_offset
		}
	} else {
		app.scroll += delta
		if app.scroll <= 0 {
			app.scroll = 0
			app.follow = true
		}
	}
}

pub fn (mut app App) update(msg bobatea.Msg) (bobatea.Model, bobatea.Cmd) {
	mut cmd := bobatea.no_cmd
	if msg is bobatea.MouseMsg {
		app.handle_mouse(msg)
	} else if msg is bobatea.KeyMsg {
		cmd = app.handle_key(msg)
	} else if msg is LoadedMsg {
		cmd = app.handle_loaded(msg)
	} else if msg is RefreshMsg {
		if msg.ok {
			app.st.set_conversations(msg.conversations)
			app.st.set_schedules(msg.schedules)
			app.st.set_facts(msg.facts)
			app.st.set_connected(true)
		}
	} else if msg is EventsMsg {
		app.st.set_connected(true)
		for ev in msg.events {
			app.st.apply_event(ev)
			if ev.convo != '' {
				app.st.ensure_conversation(ev.convo, '')
			}
		}
		if app.follow {
			app.scroll = 0
		}
	} else if msg is StatusMsg {
		app.st.set_connected(msg.connected)
		if msg.connected {
			app.notice = ''
		} else {
			app.notice = 'daemon unreachable (${msg.err}); retrying…'
		}
	} else if msg is ResyncMsg {
		cmd = app.load_cmd()
	} else if msg is SentMsg {
		cmd = app.handle_sent(msg)
	} else if msg is ApproveMsg {
		if msg.err != '' {
			app.notice = msg.err
		}
	}
	// Batch-wrap every command: a bare CmdFn returned from update would run
	// synchronously on the update thread (bobatea exec_cmd), blocking the UI
	// for the whole long-poll. BatchCmd dispatches off-thread instead.
	return copy_app(app), bobatea.batch(cmd)
}

fn copy_app(app App) App {
	return app
}

pub fn (mut app App) clone() bobatea.Model {
	return copy_app(app)
}

fn (mut app App) handle_loaded(msg LoadedMsg) bobatea.Cmd {
	if !msg.ok {
		app.st.set_connected(false)
		app.notice = 'daemon unreachable (${msg.err}); retrying…'
		return bobatea.no_cmd
	}
	app.st.set_connected(true)
	app.notice = ''
	if msg.conversations.len > 0 {
		app.st.set_conversations(msg.conversations)
	}
	app.st.set_schedules(msg.schedules)
	app.st.set_facts(msg.facts)
	if msg.active != '' {
		app.st.set_active(msg.active)
		app.st.set_messages(msg.active, msg.messages)
	}
	return bobatea.no_cmd
}

fn (mut app App) handle_sent(msg SentMsg) bobatea.Cmd {
	if msg.err != '' {
		app.notice = msg.err
		return bobatea.no_cmd
	}
	app.notice = ''
	if msg.conv != '' {
		app.st.ensure_conversation(msg.conv, '')
		app.st.set_active(msg.conv)
		// The optimistic user block was only added for existing
		// conversations; for a brand-new one add it now.
		if app.st.blocks_for(msg.conv).len == 0 {
			app.st.add_local_user(msg.conv, msg.text)
		}
	}
	return app.refresh_cmd()
}

fn (mut app App) submit() bobatea.Cmd {
	text := app.input.string().trim_space()
	if text == '' {
		return bobatea.no_cmd
	}
	app.input = []
	app.cursor = 0
	app.follow = true
	app.scroll = 0
	cl := app.cl
	active := app.st.active
	if active != '' {
		app.st.add_local_user(active, text)
		return bobatea.cmd_fn(fn [cl, active, text] () bobatea.Msg {
			run_id := cl.send_message(active, text) or {
				return SentMsg{ conv: active, text: text, err: err.msg() }
			}
			return SentMsg{ conv: active, run_id: run_id, text: text }
		})
	}
	return bobatea.cmd_fn(fn [cl, text] () bobatea.Msg {
		conv, run_id := cl.create_run(text, '', '') or {
			return SentMsg{ text: text, err: err.msg() }
		}
		return SentMsg{ conv: conv, run_id: run_id, text: text }
	})
}

fn (mut app App) answer_approval(approved bool) bobatea.Cmd {
	run_id, _ := app.st.pending_approval_for(app.st.active)
	if run_id == '' {
		return bobatea.no_cmd
	}
	cl := app.cl
	return bobatea.cmd_fn(fn [cl, run_id, approved] () bobatea.Msg {
		cl.approve(run_id, approved) or {
			return ApproveMsg{ err: err.msg() }
		}
		return ApproveMsg{}
	})
}

// handle_mouse routes wheel events over the transcript pane into the same
// scroll state as PgUp/PgDn. Wheel events elsewhere (sidebar, views other
// than chat) are ignored.
fn (mut app App) handle_mouse(msg bobatea.MouseMsg) {
	if msg.action != .scroll_up && msg.action != .scroll_down {
		return
	}
	if app.view != .chat || app.win_width <= 0 {
		return
	}
	mut main_x := 0
	if app.sidebar {
		main_x = 28 + 1
	}
	input_y := app.win_height - 2
	if msg.x < main_x || msg.y < 2 || msg.y >= input_y {
		return
	}
	if msg.action == .scroll_up {
		app.scroll_by(3)
	} else {
		app.scroll_by(-3)
	}
}

fn (mut app App) handle_key(msg bobatea.KeyMsg) bobatea.Cmd {
	mut key := msg.string()
	// Some terminals deliver Enter as a raw CR/LF rune instead of the
	// 'enter' special key name; normalize so submit works everywhere.
	if key == '\r' || key == '\n' || key == 'ctrl+m' {
		key = 'enter'
	}
	if key == 'ctrl+i' {
		key = 'tab'
	}
	match key {
		'ctrl+c' {
			return bobatea.quit()
		}
		'ctrl+b' {
			app.sidebar = !app.sidebar
			return bobatea.no_cmd
		}
		'escape' {
			app.sidebar_focus = false
			app.view = .chat
			return bobatea.no_cmd
		}
		'tab' {
			app.sidebar_focus = !app.sidebar_focus
			return bobatea.no_cmd
		}
		else {}
	}
	if app.sidebar_focus {
		return app.handle_sidebar_key(key)
	}
	// Inline approval: y/n only answer when the input is empty, so typing
	// a message starting with y/n still works while a run streams.
	if app.view == .chat && app.input.len == 0 {
		if key == 'y' {
			return app.answer_approval(true)
		}
		if key == 'n' {
			return app.answer_approval(false)
		}
	}
	match key {
		'enter' {
			if app.view == .chat {
				return app.submit()
			}
		}
		'backspace' {
			if app.cursor > 0 {
				app.input.delete(app.cursor - 1)
				app.cursor--
			}
		}
		'left' {
			if app.cursor > 0 {
				app.cursor--
			}
		}
		'right' {
			if app.cursor < app.input.len {
				app.cursor++
			}
		}
		'home' {
			app.cursor = 0
		}
		'end' {
			app.cursor = app.input.len
		}
		'page_up' {
			app.scroll_by(10)
		}
		'page_down' {
			app.scroll_by(-10)
		}
		'up' {
			app.scroll_by(1)
		}
		'down' {
			app.scroll_by(-1)
		}
		else {
			if msg.k_type == .runes {
				for r in msg.runes {
					if r != `\n` && r != `\r` {
						app.input.insert(app.cursor, r)
						app.cursor++
					}
				}
				app.follow = true
				app.scroll = 0
			}
		}
	}
	return bobatea.no_cmd
}

fn (mut app App) handle_sidebar_key(key string) bobatea.Cmd {
	lower := key.to_lower()
	match lower {
		'up', 'k' {
			if app.sidebar_sel > 0 {
				app.sidebar_sel--
			}
		}
		'down', 'j' {
			if app.sidebar_sel + 1 < app.st.conversations.len {
				app.sidebar_sel++
			}
		}
		'enter' {
			if app.sidebar_sel < app.st.conversations.len {
				conv := app.st.conversations[app.sidebar_sel]
				app.st.set_active(conv.id)
				app.view = .chat
				app.sidebar_focus = false
				app.follow = true
				app.scroll = 0
				return app.messages_cmd(conv.id)
			}
		}
		'n' {
			// New conversation: clear active; submit() will create one.
			app.st.set_active('')
			app.view = .chat
			app.sidebar_focus = false
		}
		's' {
			app.view = .schedules
			app.sidebar_focus = false
			return app.refresh_cmd()
		}
		'f' {
			app.view = .facts
			app.sidebar_focus = false
			return app.refresh_cmd()
		}
		'c' {
			app.view = .chat
			app.sidebar_focus = false
		}
		else {}
	}
	return bobatea.no_cmd
}

fn main() {
	cl := client.new_client()
	st := state.new_state()
	// Seed synchronously (best-effort): if the daemon is down the poller
	// thread reports status and a reconnect triggers a resync load.
	convos := cl.list_conversations() or { []client.Conversation{} }
	st.set_conversations(convos)
	if convos.len > 0 {
		act := convos[0].id
		st.set_active(act)
		msgs := cl.messages(act) or { []client.Message{} }
		st.set_messages(act, msgs)
	}
	schedules := cl.list_schedules() or { []client.Schedule{} }
	st.set_schedules(schedules)
	facts := cl.list_facts() or { []client.Fact{} }
	st.set_facts(facts)
	runs := cl.list_runs() or { []client.Run{} }
	st.seed_runs(runs)
	st.set_connected(cl.health())
	mut app := App{
		cl: cl
		st: st
	}
	mut program := bobatea.new_program(mut app, mouse: true)
	spawn poll_loop(&program, cl)
	program.run() or {
		eprintln('vale-tui: ${err}')
		exit(1)
	}
	_ = tick_interval
}
