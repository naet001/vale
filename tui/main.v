module main

// vale-tui: a thin terminal client for vale-daemon. It owns no agent state:
// it discovers the daemon (env + token file), renders whatever the daemon
// reports, and sends instructions over HTTP. The daemon runs 24/7 under
// systemd with or without this frontend attached.

import bobatea
import render
import time
import tui.client
import tui.composer
import tui.palette
import tui.state

enum ViewKind {
	chat
	schedules
	facts
	doctor
	help
}

// StatusKind classifies the one-line footer status above the separator.
// Connectivity (offline/reconnected) is owned by the poller; request is a
// local failure (e.g. a failed first send) cleared by the next successful
// send. Request failures inside a conversation go to transcript notes
// instead (see App.notes).
enum StatusKind {
	none
	offline
	reconnected
	request
}

// palette_max_rows caps how many palette entries are visible at once; the
// same value is the PgUp/PgDn page size while a palette is open.
const palette_max_rows = 8

// input_max_rows caps the composer's visible rows (it grows up to this
// many wrapped/newline rows, then scrolls internally).
const input_max_rows = 8

const tick_interval = 80 * time.millisecond

// The sand spinner (cli-spinners), advanced by the 80 ms tick while a
// run is active.
const spinner_frames = [
	'⠁',
	'⠂',
	'⠄',
	'⡀',
	'⡈',
	'⡐',
	'⡠',
	'⣀',
	'⣁',
	'⣂',
	'⣄',
	'⣌',
	'⣔',
	'⣤',
	'⣥',
	'⣦',
	'⣮',
	'⣶',
	'⣷',
	'⣿',
	'⡿',
	'⠿',
	'⢟',
	'⠟',
	'⡛',
	'⠛',
	'⠫',
	'⢋',
	'⠋',
	'⠍',
	'⡉',
	'⠉',
	'⠑',
	'⠡',
	'⢁',
]

pub struct App {
pub mut:
	cl           &client.Client
	st           &state.State
	input        []rune
	cursor       int
	view         ViewKind = .chat
	cwd          string
	resume_open  bool
	palette_sel  int
	palette_all  bool
	doctor_lines []string
	scroll       int
	follow       bool = true
	last_lines   int
	last_body_h  int
	status       string
	status_kind  StatusKind = .none
	notes        []string
	win_width    int
	win_height   int
	model        string
	effort       string
	spinner      int
	ticking      bool
	md_cache     map[string][]render.MdLine
	row_blocks   []int // display line -> block index from the last render
	last_start   int   // first visible display line offset from last render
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

struct StatusClearMsg {}

struct FetchFailMsg {
	conv string
	err  string
}

struct SentMsg {
	conv   string
	run_id string
	text   string
	err    string
}

struct ApproveMsg {
	err string
}

struct TickMsg {}

struct SteerMsg {
	conv   string
	run_id string
	text   string
	err    string
}

struct CancelMsg {
	err string
}

struct DoctorMsg {
	lines  []string
	model  string
	effort string
}

struct RefreshMsg {
	conversations []client.Conversation
	schedules     []client.Schedule
	facts         []client.Fact
	ok            bool
	err           string
}

// one_line flattens display text to a single safe line (see client.sanitize);
// defined here so view.v does not need its own tui.client import.
fn one_line(s string) string {
	return client.sanitize(s)
}

// show_offline sets the connectivity status from a raw error ('' for a
// generic offline state with no cause yet).
fn (mut app App) show_offline(raw string) {
	app.status_kind = .offline
	cause := client.explain_error(raw)
	if cause == '' {
		app.status = '⚠ daemon offline (${app.cl.host()}) · retrying'
	} else {
		app.status = '⚠ daemon offline (${app.cl.host()}) — ${cause} · retrying'
	}
}

// show_not_sent rewords the offline status after an Enter that was not sent;
// the draft stays in the composer untouched.
fn (mut app App) show_not_sent() {
	app.status_kind = .offline
	app.status = '⚠ not sent — daemon offline (${app.cl.host()}) · retrying'
}

fn (mut app App) show_request_status(text string) {
	app.status_kind = .request
	app.status = text
}

fn (mut app App) clear_request_status() {
	if app.status_kind == .request {
		app.status_kind = .none
		app.status = ''
	}
}

// add_note appends a sanitized one-line failure note to the transcript.
// Notes are flat (not per-conversation) and drop on conversation switch,
// /new, and successful resync.
fn (mut app App) add_note(text string) {
	clean := client.sanitize(text)
	if clean != '' {
		app.notes << clean
	}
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
		act := active
		mut msgs := []client.Message{}
		if act != '' {
			msgs = cl.messages(act) or {
				return FetchFailMsg{ conv: act, err: err.msg() }
			}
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

fn (mut app App) doctor_cmd() bobatea.Cmd {
	cl := app.cl
	return bobatea.cmd_fn(fn [cl] () bobatea.Msg {
		d := cl.doctor() or {
			mut lines := ['✗ daemon unreachable — ${client.explain_error(err.msg())}']
			for detail in client.detail_lines(err.msg()) {
				lines << '· ${detail}'
			}
			return DoctorMsg{ lines: lines }
		}
		mut lines := []string{}
		lines << '✓ daemon reachable (auth ok)'
		lines << '✓ database: ${d.db_path} (schema v${d.schema_version})'
		lines << '✓ conversations: ${d.conversations}   schedules: ${d.schedules}   facts: ${d.facts}'
		lines << '✓ runs: ${d.runs_queued} queued, ${d.runs_running} running, ${d.runs_awaiting} awaiting approval'
		if d.provider.configured {
			lines << '✓ provider configured: ${d.provider.model} @ ${d.provider.base_url}'
		} else {
			lines << '✗ provider NOT configured — set VALE_API_KEY/VALE_MODEL or config.toml'
		}
		return DoctorMsg{ lines: lines, model: d.provider.model, effort: d.provider.effort }
	})
}

fn tick_cmd() bobatea.Cmd {
	return bobatea.tick(tick_interval, fn (_t time.Time) bobatea.Msg {
		return TickMsg{}
	})
}

// needs_tick is true while the footer spinner/thinking line must animate:
// a live run (running, queued, or parked for approval) in the chat view.
fn (app &App) needs_tick() bool {
	if app.view != .chat || app.st.active == '' {
		return false
	}
	return app.st.active_run_for(app.st.active) != none
}

fn (app &App) spinner_frame() string {
	return spinner_frames[app.spinner % spinner_frames.len]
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
	// The first failure of an outage is always reported with its cause, even
	// when the daemon was already down at startup (health said so, but with
	// no error text); repeat failures while down stay silent.
	mut failure_reported := false
	mut backoff_ms := i64(250)
	for {
		events, _head := cl.events(after, 200, 10000) or {
			if !failure_reported {
				failure_reported = true
				connected = false
				prog.send(StatusMsg{ connected: false, err: err.msg() })
			}
			time.sleep(time.Duration(backoff_ms) * time.millisecond)
			if backoff_ms < 5000 {
				backoff_ms *= 2
			}
			continue
		}
		failure_reported = false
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
		msgs := cl.messages(conv) or {
			return FetchFailMsg{ conv: conv, err: err.msg() }
		}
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

// --- Composer geometry -------------------------------------------------------

fn (app &App) term_width() int {
	if app.win_width > 0 {
		return app.win_width
	}
	return 80
}

fn (app &App) input_width() int {
	width := app.term_width() - 4
	return if width < 1 { 1 } else { width }
}

fn (app &App) input_layout() composer.Layout {
	return composer.layout(app.input, app.cursor, app.input_width())
}

fn (app &App) input_limit() int {
	limit := app.win_height - 5
	if limit < 1 {
		return 1
	}
	return if limit > input_max_rows { input_max_rows } else { limit }
}

fn (app &App) input_row_count() int {
	rows, _ := composer.view(app.input_layout(), app.input_limit())
	if rows.len < 1 {
		return 1
	}
	return rows.len
}

// separator_y is the row of the rule above the composer: the status and
// approval rows live above it, the composer rows below it.
fn (app &App) separator_y() int {
	return app.win_height - 1 - app.input_row_count()
}

fn (mut app App) clear_input() {
	app.input = []
	app.cursor = 0
	app.palette_sel = 0
}

fn (mut app App) insert_runes(runes []rune) {
	mut next := []rune{cap: app.input.len + runes.len}
	next << app.input[..app.cursor]
	next << runes
	next << app.input[app.cursor..]
	app.input = next
	app.cursor += runes.len
	app.palette_sel = 0
	app.follow = true
	app.scroll = 0
}

// move_cursor_vertical moves the composer cursor one visual row. It
// reports false when already on the edge row, so callers can fall back
// to transcript scrolling (single-row drafts scroll with ↑/↓).
fn (mut app App) move_cursor_vertical(delta int) bool {
	layout := app.input_layout()
	next := composer.move_vertical(layout, app.cursor, delta)
	if next == app.cursor {
		return false
	}
	app.cursor = next
	return true
}

pub fn (mut app App) update(msg bobatea.Msg) (bobatea.Model, bobatea.Cmd) {
	mut cmd := bobatea.no_cmd
	if msg is bobatea.MouseMsg {
		app.handle_mouse(msg)
	} else if msg is TickMsg {
		app.spinner = (app.spinner + 1) % spinner_frames.len
		if app.needs_tick() {
			app.ticking = true
			cmd = tick_cmd()
		} else {
			app.ticking = false
		}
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
		} else if msg.err != '' {
			text := 'sync failed — ${client.explain_error(msg.err)}'
			if app.st.active != '' {
				app.add_note(text)
			} else {
				app.show_request_status('⚠ ${text}')
			}
		}
	} else if msg is FetchFailMsg {
		app.add_note('could not load conversation — ${client.explain_error(msg.err)}')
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
		was_connected := app.st.connected
		app.st.set_connected(msg.connected)
		if !msg.connected {
			app.show_offline(msg.err)
		} else if !was_connected && app.status_kind == .offline {
			app.status_kind = .reconnected
			app.status = '✓ reconnected'
			cmd = bobatea.tick(3 * time.second, fn (_t time.Time) bobatea.Msg {
				return StatusClearMsg{}
			})
		}
	} else if msg is StatusClearMsg {
		if app.status_kind == .reconnected {
			app.status_kind = .none
			app.status = ''
		}
	} else if msg is ResyncMsg {
		cmd = app.load_cmd()
	} else if msg is SentMsg {
		cmd = app.handle_sent(msg)
	} else if msg is ApproveMsg {
		if msg.err != '' {
			app.add_note('approval response failed — ${client.explain_error(msg.err)}')
		}
	} else if msg is SteerMsg {
		cmd = app.handle_steer(msg)
	} else if msg is CancelMsg {
		if msg.err != '' {
			app.add_note('cancel failed — ${client.explain_error(msg.err)}')
		}
	} else if msg is DoctorMsg {
		app.doctor_lines = msg.lines.clone()
		if msg.model != '' {
			app.model = msg.model
			app.effort = msg.effort
		}
	}
	// Start the spinner tick chain when a run becomes active; the chain
	// re-arms itself in the TickMsg branch and stops when no run is live.
	if app.needs_tick() && !app.ticking {
		app.ticking = true
		cmd = bobatea.batch(cmd, tick_cmd())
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
		app.show_offline(msg.err)
		return bobatea.no_cmd
	}
	app.st.set_connected(true)
	app.clear_request_status()
	// A successful load is either a resync or a conversation switch (via
	// /resume): transient notes from the previous context drop here.
	app.notes = []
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
		// Restore the draft (submit cleared the composer optimistically) so
		// a transient failure never eats the message, and roll back the
		// optimistic user block for existing conversations.
		if app.input.len == 0 {
			app.input = msg.text.runes()
			app.cursor = app.input.len
		}
		if msg.conv != '' {
			app.st.remove_last_user(msg.conv, msg.text)
		}
		text := 'send failed — ${client.explain_error(msg.err)}'
		if msg.conv != '' {
			app.add_note(text)
		} else {
			// No conversation to attach the note to yet.
			app.show_request_status('⚠ ${text}')
		}
		return bobatea.no_cmd
	}
	app.clear_request_status()
	if msg.conv != '' {
		if msg.conv != app.st.active {
			app.notes = []
		}
		app.st.ensure_conversation(msg.conv, '')
		app.st.set_active(msg.conv)
		app.st.add_local_run(msg.conv, msg.run_id)
		// The optimistic user block was only added for existing
		// conversations; for a brand-new one add it now.
		if app.st.blocks_for(msg.conv).len == 0 {
			app.st.add_local_user(msg.conv, msg.text)
		}
	}
	return app.refresh_cmd()
}

fn (mut app App) send_existing_cmd(conv string, text string) bobatea.Cmd {
	cl := app.cl
	return bobatea.cmd_fn(fn [cl, conv, text] () bobatea.Msg {
		run_id := cl.send_message(conv, text) or {
			return SentMsg{ conv: conv, text: text, err: err.msg() }
		}
		return SentMsg{ conv: conv, run_id: run_id, text: text }
	})
}

// handle_steer resolves a steering submission. A 409 means the run ended
// between the view-model check and the request; the optimistic user
// block stays and the text simply starts a fresh run instead.
fn (mut app App) handle_steer(msg SteerMsg) bobatea.Cmd {
	if msg.err != '' {
		if msg.err.contains('status 409') {
			return app.send_existing_cmd(msg.conv, msg.text)
		}
		if app.input.len == 0 {
			app.input = msg.text.runes()
			app.cursor = app.input.len
		}
		app.st.remove_last_user(msg.conv, msg.text)
		app.add_note('steer failed — ${client.explain_error(msg.err)}')
		return bobatea.no_cmd
	}
	app.clear_request_status()
	return bobatea.no_cmd
}

// cancel_active_cmd asks the daemon to cancel the active conversation's
// live run (the TUI note arrives via the run_cancelled event).
fn (mut app App) cancel_active_cmd() bobatea.Cmd {
	run := app.st.active_run_for(app.st.active) or { return bobatea.no_cmd }
	cl := app.cl
	run_id := run.id
	return bobatea.cmd_fn(fn [cl, run_id] () bobatea.Msg {
		cl.cancel(run_id) or {
			return CancelMsg{ err: err.msg() }
		}
		return CancelMsg{}
	})
}

fn (mut app App) submit() bobatea.Cmd {
	text := app.input.string().trim_space()
	if text == '' {
		return bobatea.no_cmd
	}
	if text.starts_with('/') {
		app.input = []
		app.cursor = 0
		return app.handle_command(text)
	}
	if !app.st.connected {
		// Known offline: keep the draft exactly as typed, send nothing.
		app.show_not_sent()
		return bobatea.no_cmd
	}
	active := app.st.active
	if active != '' {
		if run := app.st.active_run_for(active) {
			if run.state == 'awaiting_approval' {
				// Keep the draft; the run must be answered first.
				app.add_note('run is awaiting approval — answer it (y/n) before sending')
				return bobatea.no_cmd
			}
			if run.state == 'running' {
				// Steering: queue the text into the live run; the
				// daemon folds it in before its next model request.
				app.input = []
				app.cursor = 0
				app.follow = true
				app.scroll = 0
				app.st.add_local_user(active, text)
				cl := app.cl
				run_id := run.id
				return bobatea.cmd_fn(fn [cl, active, run_id, text] () bobatea.Msg {
					cl.steer(run_id, text) or {
						return SteerMsg{ conv: active, run_id: run_id, text: text, err: err.msg() }
					}
					return SteerMsg{ conv: active, run_id: run_id, text: text }
				})
			}
			// Queued: fall through; the new message queues behind it.
		}
		app.input = []
		app.cursor = 0
		app.follow = true
		app.scroll = 0
		app.st.add_local_user(active, text)
		return app.send_existing_cmd(active, text)
	}
	app.input = []
	app.cursor = 0
	app.follow = true
	app.scroll = 0
	cl := app.cl
	return bobatea.cmd_fn(fn [cl, text] () bobatea.Msg {
		conv, run_id := cl.create_run(text, '', '') or {
			return SentMsg{ text: text, err: err.msg() }
		}
		return SentMsg{ conv: conv, run_id: run_id, text: text }
	})
}

// command_query returns the text after a leading slash while the command
// palette is open: chat view, input starting with `/`, and no whitespace
// anywhere (a space means the user is typing a command the normal way, or
// prose). Multi-word input is an ordinary message/command line, not a query.
fn (app &App) command_query() ?string {
	if app.view != .chat || app.resume_open || app.input.len == 0 || app.input[0] != `/` {
		return none
	}
	for r in app.input {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			return none
		}
	}
	return app.input[1..].string()
}

fn (app &App) command_palette_open() bool {
	return app.command_query() != none
}

fn (app &App) palette_open() bool {
	return app.resume_open || app.command_palette_open()
}

fn (app &App) command_matches() []palette.Command {
	query := app.command_query() or { return []palette.Command{} }
	return palette.filter_commands(query)
}

// resume_list is the conversation picker contents: exact-cwd conversations
// (or all of them when palette_all is set) fuzzy-filtered by the composer
// text, best match first.
fn (app &App) resume_list() []client.Conversation {
	scoped := app.st.conversations_for_cwd(app.cwd, app.palette_all)
	return palette.filter_conversations(app.input.string().trim_space(), scoped)
}

fn (mut app App) clamp_palette_sel(list_len int) int {
	if list_len <= 0 {
		app.palette_sel = 0
		return 0
	}
	if app.palette_sel < 0 {
		app.palette_sel = 0
	}
	if app.palette_sel >= list_len {
		app.palette_sel = list_len - 1
	}
	return app.palette_sel
}

fn (mut app App) move_palette(delta int, list_len int) {
	if list_len <= 0 {
		app.palette_sel = 0
		return
	}
	mut sel := app.palette_sel + delta
	if sel < 0 {
		sel = 0
	}
	if sel >= list_len {
		sel = list_len - 1
	}
	app.palette_sel = sel
}

// complete_palette fills the composer with the highlighted command name.
fn (mut app App) complete_palette() {
	matches := app.command_matches()
	if matches.len == 0 {
		return
	}
	sel := app.clamp_palette_sel(matches.len)
	app.input = ('/${matches[sel].name}').runes()
	app.cursor = app.input.len
	app.palette_sel = 0
}

// submit_palette runs the highlighted command. A bare `/` only completes the
// highlighted entry (old safety behavior: a stray Enter must not wipe the
// draft), and with no matches the typed text stays put with a notice.
fn (mut app App) submit_palette() bobatea.Cmd {
	query := app.command_query() or { return bobatea.no_cmd }
	if query.trim_space() == '' {
		app.complete_palette()
		return bobatea.no_cmd
	}
	matches := app.command_matches()
	if matches.len == 0 {
		app.add_note('unknown command `/${query}` (try /help)')
		return bobatea.no_cmd
	}
	sel := app.clamp_palette_sel(matches.len)
	name := matches[sel].name
	app.input = []
	app.cursor = 0
	app.palette_sel = 0
	return app.run_command(name, '')
}

// handle_command_palette_key handles the keys the command palette owns
// (arrows, Tab, Enter, Esc, PgUp/PgDn) while it is open. Other keys fall
// through to normal editing.
fn (mut app App) handle_command_palette_key(key string) bobatea.Cmd {
	matches := app.command_matches()
	match key {
		'up' {
			app.move_palette(-1, matches.len)
		}
		'down' {
			app.move_palette(1, matches.len)
		}
		'page_up' {
			app.move_palette(-palette_max_rows, matches.len)
		}
		'page_down' {
			app.move_palette(palette_max_rows, matches.len)
		}
		'tab' {
			app.complete_palette()
		}
		'enter' {
			return app.submit_palette()
		}
		'escape' {
			app.input = []
			app.cursor = 0
			app.palette_sel = 0
		}
		else {}
	}
	return bobatea.no_cmd
}

// open_resume enters resume mode: the composer becomes the search field
// (prefilled with query), scoped to conversations from this directory.
// The highlight starts on the active conversation when it is in the list.
fn (mut app App) open_resume(query string) {
	app.resume_open = true
	app.palette_all = false
	app.view = .chat
	app.input = query.trim_space().runes()
	app.cursor = app.input.len
	app.palette_sel = 0
	list := app.resume_list()
	for i, c in list {
		if c.id == app.st.active {
			app.palette_sel = i
			break
		}
	}
}

fn (mut app App) close_resume() {
	app.resume_open = false
	app.palette_sel = 0
}

// handle_resume_key handles keys while the resume picker is open. Navigation
// and scope keys are the picker's; everything else is ordinary composer
// editing (typing filters, backspace edits the query). Notably `a`/`k`/`j`
// are plain search characters here, and y/n never answer approvals.
fn (mut app App) handle_resume_key(key string, msg bobatea.KeyMsg) bobatea.Cmd {
	list := app.resume_list()
	match key {
		'escape' {
			app.close_resume()
			app.input = []
			app.cursor = 0
		}
		'enter' {
			if list.len == 0 {
				return bobatea.no_cmd
			}
			sel := app.clamp_palette_sel(list.len)
			conv := list[sel]
			app.close_resume()
			app.input = []
			app.cursor = 0
			app.notes = []
			app.st.set_active(conv.id)
			app.view = .chat
			app.follow = true
			app.scroll = 0
			return app.messages_cmd(conv.id)
		}
		'tab' {
			app.palette_all = !app.palette_all
			app.palette_sel = 0
		}
		'up' {
			app.move_palette(-1, list.len)
		}
		'down' {
			app.move_palette(1, list.len)
		}
		'page_up' {
			app.move_palette(-palette_max_rows, list.len)
		}
		'page_down' {
			app.move_palette(palette_max_rows, list.len)
		}
		else {
			return app.handle_edit_key(key, msg)
		}
	}
	return bobatea.no_cmd
}

// handle_edit_key is plain composer editing (text changes, cursor motion),
// shared by the normal path and the resume picker. Text changes reset the
// palette selection, matching the old palette's behavior.
fn (mut app App) handle_edit_key(key string, msg bobatea.KeyMsg) bobatea.Cmd {
	match key {
		'backspace' {
			if app.cursor > 0 {
				app.input.delete(app.cursor - 1)
				app.cursor--
				app.palette_sel = 0
			}
		}
		'delete' {
			if app.cursor < app.input.len {
				app.input.delete(app.cursor)
				app.palette_sel = 0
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
			layout := app.input_layout()
			app.cursor = layout.starts[layout.cursor_row]
		}
		'end' {
			layout := app.input_layout()
			app.cursor = layout.ends[layout.cursor_row]
		}
		else {
			if msg.k_type == .runes {
				mut inserted := []rune{}
				for r in msg.runes {
					if r != `\n` && r != `\r` {
						inserted << r
					}
				}
				if inserted.len > 0 {
					app.insert_runes(inserted)
				}
			}
		}
	}
	return bobatea.no_cmd
}

// run_command executes one slash command by name (no leading slash). Commands
// are local TUI actions; they are never sent to the daemon as chat messages.
// `arg` is the text after the command word (only /resume uses it, as the
// picker's initial query).
fn (mut app App) run_command(name string, arg string) bobatea.Cmd {
	match name {
		'new' {
			app.st.set_active('')
			app.close_resume()
			app.view = .chat
			app.follow = true
			app.scroll = 0
			app.clear_request_status()
			app.notes = []
		}
		'resume' {
			app.open_resume(arg)
			app.view = .chat
		}
		'doctor' {
			app.view = .doctor
			app.doctor_lines = []
			return app.doctor_cmd()
		}
		'schedules' {
			app.view = .schedules
			return app.refresh_cmd()
		}
		'facts' {
			app.view = .facts
			return app.refresh_cmd()
		}
		'help' {
			app.view = .help
		}
		'cancel' {
			if app.st.active_run_for(app.st.active) == none {
				app.add_note('no active run to cancel')
				return bobatea.no_cmd
			}
			return app.cancel_active_cmd()
		}
		'quit' {
			return bobatea.quit()
		}
		else {
			app.add_note('unknown command `/${name}` (try /help)')
		}
	}
	return bobatea.no_cmd
}

// handle_command dispatches a typed slash command line (the Enter path when
// the palette is closed, e.g. `/resume mig` or `/doctor now`). The first
// word is the command; the rest is its argument.
fn (mut app App) handle_command(text string) bobatea.Cmd {
	trimmed := text.trim_space()
	word := trimmed.split(' ')[0]
	mut arg := ''
	if trimmed.len > word.len {
		arg = trimmed[word.len..].trim_space()
	}
	mut name := word.to_lower()
	if name.starts_with('/') {
		name = name[1..]
	}
	return app.run_command(name, arg)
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
// scroll state as PgUp/PgDn, and left presses on a tool row toggle its
// expanded output. While a palette is open the wheel instead moves its
// selection and clicks are ignored. Terminal mouse coordinates are
// 1-based; the view's row_blocks map (from the last render) translates
// the press back to a transcript block.
fn (mut app App) handle_mouse(msg bobatea.MouseMsg) {
	if app.view != .chat || app.win_width <= 0 {
		return
	}
	row := msg.y - 1
	sep_y := app.separator_y()
	if row < 2 || row >= sep_y {
		return
	}
	if msg.action == .scroll_up || msg.action == .scroll_down {
		if app.palette_open() {
			list_len := if app.resume_open {
				app.resume_list().len
			} else {
				app.command_matches().len
			}
			if msg.action == .scroll_up {
				app.move_palette(-3, list_len)
			} else {
				app.move_palette(3, list_len)
			}
			return
		}
		if msg.action == .scroll_up {
			app.scroll_by(3)
		} else {
			app.scroll_by(-3)
		}
		return
	}
	if msg.action == .press && msg.button == .left && !app.palette_open() {
		disp := app.last_start + (row - 2)
		if disp >= 0 && disp < app.row_blocks.len {
			blk := app.row_blocks[disp]
			if blk >= 0 {
				app.st.toggle_tool(app.st.active, blk)
			}
		}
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
	// Ctrl+C follows the old in-process TUI: clear the draft first, then
	// cancel the live run, then do nothing. Ctrl+D quits on an empty draft.
	if key == 'ctrl+c' {
		if app.input.len > 0 {
			app.clear_input()
		} else if app.view == .chat {
			return app.cancel_active_cmd()
		}
		return bobatea.no_cmd
	}
	if key == 'ctrl+d' {
		if app.input.len == 0 {
			return bobatea.quit()
		}
		return bobatea.no_cmd
	}
	// Palettes own their navigation keys ahead of everything else (including
	// the y/n approval shortcuts and the Esc-returns-to-chat shortcut below).
	if app.resume_open {
		return app.handle_resume_key(key, msg)
	}
	if app.command_palette_open() {
		match key {
			'up', 'down', 'tab', 'enter', 'escape', 'page_up', 'page_down' {
				return app.handle_command_palette_key(key)
			}
			else {}
		}
	}
	if key == 'escape' {
		if app.view != .chat {
			app.view = .chat
		} else {
			app.clear_input()
		}
		return bobatea.no_cmd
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
		'shift+enter', 'alt+enter' {
			// Newline in the draft (multi-line composer).
			if app.view == .chat {
				app.insert_runes([`\n`])
			}
		}
		'page_up' {
			app.scroll_by(10)
		}
		'page_down' {
			app.scroll_by(-10)
		}
		'up' {
			if !app.move_cursor_vertical(-1) {
				app.scroll_by(1)
			}
		}
		'down' {
			if !app.move_cursor_vertical(1) {
				app.scroll_by(-1)
			}
		}
		else {
			return app.handle_edit_key(key, msg)
		}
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
	// Deliberately no active conversation at startup: every launch begins
	// with a fresh conversation; /resume continues an existing one.
	schedules := cl.list_schedules() or { []client.Schedule{} }
	st.set_schedules(schedules)
	facts := cl.list_facts() or { []client.Fact{} }
	st.set_facts(facts)
	runs := cl.list_runs() or { []client.Run{} }
	st.seed_runs(runs)
	st.set_connected(cl.health())
	// Best-effort header metadata (model/effort); /doctor refreshes it.
	doc := cl.doctor() or { client.DoctorResp{} }
	mut app := App{
		cl:       cl
		st:       st
		cwd:      cl.cwd
		model:    doc.provider.model
		effort:   doc.provider.effort
		md_cache: {}
	}
	if !st.connected {
		app.show_offline('')
	}
	mut program := bobatea.new_program(mut app, mouse: true)
	spawn poll_loop(&program, cl)
	program.run() or {
		eprintln('vale-tui: ${err}')
		exit(1)
	}
}
