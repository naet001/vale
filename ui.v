module main

import agent
import bobatea
import commands
import config
import files
import json2
import logging
import os
import render
import shell
import skills
import time
import turn

const input_max_rows = 8
// cli-spinners' `sand` spinner; its 80 ms interval matches tick_interval.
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
const tick_interval = 80 * time.millisecond
const fallback_width = 80
const fallback_height = 24
const page_scroll = 10
const wheel_scroll = 3
const reasoning_tail_lines = 6
const reasoning_text_limit = 16 * 1024
const tool_summary_limit = 60
// Maximum number of wrapped tool-output rows to render before adding a marker.
const expanded_tool_output_cap = 2000
// Maximum command-palette rows drawn above the input.
const palette_max_rows = 8
// Column where the command summary starts in the palette.
const palette_label_width = 14
// Refresh the project file index at most this often when @ is opened again.
const file_index_ttl_ms = 2000

pub enum LineKind {
	user
	assistant
	thinking
	reasoning
	tool
	tool_output
	shell
	shell_output
	error
	info
}

pub enum ToolStatus {
	running
	success
	failure
}

pub struct Line {
pub mut:
	kind          LineKind
	text          string
	markdown      bool
	md_width      int
	md_lines      []render.MdLine
	tool_call_id  int        // 0 = not a tool header/output; >0 pairs header+output
	tool_group_id int        // >0 when this call belongs to a parallel tool batch
	tool_status   ToolStatus // only meaningful on .tool header lines
	expanded      bool       // only meaningful on .tool header lines
}

pub struct AgentState {
pub mut:
	agent agent.Agent
}

enum MentionKind {
	file
	skill
}

struct MentionMatch {
	kind        MentionKind
	value       string
	description string
	score       int
	rank        int
}

pub struct App {
pub mut:
	cfg            config.Config
	state          &AgentState = unsafe { nil }
	provider_store config.ProviderStore
	providers_path string
	login          LoginState
	transcript     []Line
mut:
	mode                  agent.Mode = .build
	turn_mode             agent.Mode = .build
	effort_picker         bool
	input                 []rune
	cursor                int
	palette_index         int
	palette_kind          string
	file_index            []string
	files_loading         bool
	files_loaded          bool
	files_last_ms         i64
	busy                  bool
	shell_running         bool
	shell_id              int
	follow                bool = true
	scroll_pos            int
	spinner               int
	activity              string
	stream_line           int = -1
	streamed_text         string
	think_line            int = -1
	think_body_line       int = -1
	think_started_ms      i64
	think_first_ms        i64
	think_last_ms         i64
	think_buffered        bool
	turn_tools            int
	tool_batch_id         int
	tool_batch_count      int
	current_tool_group_id int
	last_tick_ms          i64
	win_width             int
	win_height            int
	next_tool_id          int
	hover_tool_idx        int = -1
}

struct AgentReplyMsg {
	result agent.TurnResult
}

struct ShellReplyMsg {
	reply           shell.Result
	command         string
	include_context bool
	id              int
}

struct TickMsg {}

struct FileIndexMsg {
	paths []string
}

fn tick_cmd() bobatea.Cmd {
	return bobatea.tick(tick_interval, tick_message)
}

fn tick_message(_ time.Time) bobatea.Msg {
	return TickMsg{}
}

fn copy_app(app App) App {
	return app
}

pub fn (mut app App) init() bobatea.Cmd {
	return bobatea.no_cmd
}

pub fn (mut app App) update(msg bobatea.Msg) (bobatea.Model, bobatea.Cmd) {
	mut cmd := bobatea.no_cmd
	if msg is bobatea.KeyMsg {
		was_mention := app.mention_palette_query() != none
		cmd = app.handle_key(msg)
		if !app.login.active && !was_mention && app.mention_palette_query() != none {
			cmd = bobatea.batch(cmd, app.refresh_files_cmd())
		}
	} else if msg is AgentReplyMsg {
		cmd = app.handle_reply(msg)
	} else if msg is ShellReplyMsg {
		cmd = app.handle_shell_reply(msg)
	} else if msg is FileIndexMsg {
		cmd = app.handle_file_index(msg)
	} else if msg is LoginModelsMsg {
		cmd = app.handle_login_models(msg)
	} else if msg is bobatea.MouseMsg {
		cmd = app.handle_mouse(msg)
	} else if msg is TickMsg {
		cmd = app.handle_tick()
	}
	return copy_app(app), cmd
}

fn current_reasoning_effort(cfg config.Config) string {
	effort := if cfg.effort != unsafe { nil } { cfg.effort.get() } else { cfg.reasoning_effort }
	return if effort == '' { 'unknown' } else { effort }
}

fn (mut app App) select_reasoning_effort(effort string) {
	if effort !in app.cfg.reasoning_effort_levels {
		return
	}
	if app.cfg.effort == unsafe { nil } {
		app.cfg.effort = config.new_effort_selection(effort)
	} else {
		app.cfg.effort.set(effort)
	}
	app.cfg.reasoning_effort = effort
	app.cfg.reasoning_effort_explicit = true
	app.cfg.logger.info('reasoning effort changed to ${effort}')
	config.save_reasoning_effort(app.cfg.config_path, effort) or {
		warning := 'Could not save reasoning effort: ${err.msg()}'
		app.cfg.logger.warn(warning)
		app.transcript << Line{
			kind: .info
			text: 'warning: ${warning}'
		}
	}
}

fn (app &App) reasoning_effort_options() []string {
	return app.cfg.reasoning_effort_levels.clone()
}

fn (mut app App) open_effort_picker() {
	app.clear_input()
	app.effort_picker = true
	app.palette_index = 0
	for i, effort in app.reasoning_effort_options() {
		if effort == current_reasoning_effort(app.cfg) {
			app.palette_index = i
			break
		}
	}
}

fn (mut app App) handle_key(msg bobatea.KeyMsg) bobatea.Cmd {
	key_name := msg.string()
	if app.login.active {
		return app.handle_login_key(msg)
	}
	if msg.alt && key_name == 'tab' {
		return bobatea.no_cmd
	}
	// The command palette owns the arrow keys and Tab while it is open so the
	// user can pick a command without moving the input cursor or switching modes.
	if key_name == 'up' || key_name == 'down' {
		if app.palette_open() {
			app.move_palette(if key_name == 'up' { -1 } else { 1 })
			return bobatea.no_cmd
		}
	}
	if app.effort_picker {
		return app.handle_effort_picker_key(key_name)
	}
	if (key_name == 'tab' || key_name == 'ctrl+i') && app.palette_open() {
		app.palette_kind = app.active_palette_kind()
		app.complete_palette()
		return bobatea.no_cmd
	}
	match key_name {
		'ctrl+d' {
			if app.input.len == 0 {
				app.cfg.logger.info('ui quit')
				return bobatea.quit()
			}
			return bobatea.no_cmd
		}
		'ctrl+c' {
			if app.input.len > 0 {
				app.cfg.logger.debug('ui clear draft chars=${app.input.len}')
				app.clear_input()
			} else if app.busy && app.state != unsafe { nil } {
				app.cfg.logger.info('ui cancel requested')
				app.state.agent.cancel_turn()
				app.activity = 'cancelling…'
			} else if app.shell_running {
				// os.exec cannot be interrupted once started. Stop tracking the
				// result and let the child finish; the id check discards it.
				app.shell_id++
				app.shell_running = false
				app.activity = ''
				app.cfg.logger.info('ui shell detached')
				app.command_info('stopped waiting for the shell command; it may still be running')
			} else {
				app.cfg.logger.debug('ui cancel ignored state=idle')
			}
			return bobatea.no_cmd
		}
		'tab', 'ctrl+i' {
			// Terminals send tab as ctrl+i; bobatea reports it either way.
			app.mode = if app.mode == .plan { .build } else { .plan }
			app.cfg.logger.debug('ui mode=${app.mode}')
			return bobatea.no_cmd
		}
		'page_up' {
			app.scroll_up()
			return bobatea.no_cmd
		}
		'page_down' {
			app.scroll_down()
			return bobatea.no_cmd
		}
		else {}
	}

	// Editing stays live while a turn runs, so the user can type a steer or a
	// follow-up without waiting for the model to finish.
	match key_name {
		'shift+enter', 'alt+enter' {
			app.insert_runes([`\n`])
		}
		'enter' {
			return app.submit()
		}
		'backspace' {
			if app.cursor > 0 {
				app.input.delete(app.cursor - 1)
				app.cursor--
				app.palette_index = 0
			}
		}
		'delete' {
			if app.cursor < app.input.len {
				app.input.delete(app.cursor)
				app.palette_index = 0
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
		'up' {
			app.move_cursor_vertical(-1)
		}
		'down' {
			app.move_cursor_vertical(1)
		}
		'home' {
			layout := app.input_layout()
			app.cursor = layout.starts[layout.cursor_row]
		}
		'end' {
			layout := app.input_layout()
			app.cursor = layout.ends[layout.cursor_row]
		}
		'escape' {
			app.clear_input()
		}
		else {
			if msg.k_type == .runes {
				app.insert_runes(msg.runes)
			}
		}
	}

	return bobatea.no_cmd
}

fn (mut app App) insert_runes(runes []rune) {
	was_mention_palette := app.mention_palette_query() != none
	mut next := []rune{cap: app.input.len + runes.len}
	next << app.input[..app.cursor]
	next << runes
	next << app.input[app.cursor..]
	app.input = next
	app.cursor += runes.len
	app.palette_index = 0
	if was_mention_palette && app.mention_palette_query() == none {
		app.palette_kind = ''
	}
}

fn (mut app App) clear_input() {
	app.input = []rune{}
	app.cursor = 0
	app.palette_index = 0
	app.palette_kind = ''
}

// refresh_files_cmd loads the project file index in the background. The @
// palette keeps working with skills while the index is being built, and the TTL
// avoids spawning a git process every time the palette is reopened.
fn (mut app App) refresh_files_cmd() bobatea.Cmd {
	if app.files_loading {
		return bobatea.no_cmd
	}
	now := time.now().unix_milli()
	if app.files_loaded && now - app.files_last_ms < file_index_ttl_ms {
		return bobatea.no_cmd
	}
	app.files_loading = true
	return bobatea.cmd_fn(fn () bobatea.Msg {
		return FileIndexMsg{
			paths: files.discover(os.getwd())
		}
	})
}

fn (mut app App) handle_file_index(msg FileIndexMsg) bobatea.Cmd {
	app.files_loading = false
	app.files_loaded = true
	app.files_last_ms = time.now().unix_milli()
	app.file_index = msg.paths
	app.palette_index = 0
	app.cfg.logger.debug('ui file index count=${msg.paths.len}')
	return bobatea.no_cmd
}

fn (mut app App) move_cursor_vertical(delta int) {
	layout := app.input_layout()
	target := layout.cursor_row + delta
	if target < 0 || target >= layout.rows.len {
		return
	}
	width := layout.ends[target] - layout.starts[target]
	mut col := layout.cursor_col
	if col > width {
		col = width
	}
	app.cursor = layout.starts[target] + col
}

fn (app &App) active_palette_kind() string {
	if app.effort_picker {
		return 'effort'
	}
	if app.palette_query() != none {
		return 'command'
	}
	if app.mention_palette_query() != none {
		return 'mention'
	}
	return ''
}

// palette_query returns the text after a leading slash. Multi-line input is
// ordinary text, not a command query.
fn (app &App) palette_query() ?string {
	if app.input.len == 0 || app.input[0] != `/` {
		return none
	}
	for r in app.input {
		if r == `\n` {
			return none
		}
	}
	return app.input[1..].string()
}

// mention_palette_query returns the text after an @ token at the cursor. The
// token must start the input or follow whitespace, so email addresses do not
// open the palette. Quoted paths are only produced by completion; while typing
// the query ends at the next @, space, or newline.
fn (app &App) mention_palette_query() ?string {
	if app.input_starts_with_shell() {
		return none
	}
	if app.cursor < 0 || app.cursor > app.input.len {
		return none
	}
	mut start := app.cursor - 1
	for start >= 0 && app.input[start] != `@` && !mention_boundary(app.input[start]) {
		start--
	}
	if start < 0 || app.input[start] != `@` {
		return none
	}
	if start > 0 && !mention_boundary(app.input[start - 1]) {
		return none
	}
	for i in start + 1 .. app.cursor {
		if app.input[i] == `@` {
			return none
		}
	}
	return app.input[start + 1..app.cursor].string()
}

fn (app &App) palette_open() bool {
	return app.effort_picker || app.palette_query() != none || app.mention_palette_query() != none
}

// input_starts_with_shell mirrors submit's check: leading ASCII whitespace is
// ignored, so " !ls" is a shell command and must not open the mention palette.
fn (app &App) input_starts_with_shell() bool {
	for r in app.input {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			continue
		}
		return r == `!`
	}
	return false
}

fn (app &App) mention_palette_matches() []MentionMatch {
	query := app.mention_palette_query() or { return []MentionMatch{} }
	registry := skills.discover()
	mut scored := []MentionMatch{}
	if query == '' {
		for i, path in app.file_index {
			scored << MentionMatch{
				kind:  .file
				value: path
				rank:  i
			}
		}
		for i, skill in registry.skills {
			scored << MentionMatch{
				kind:        .skill
				value:       skill.name
				description: skill.description
				rank:        i
			}
		}
		return scored
	}
	for i, path in app.file_index {
		if score := commands.fuzzy_score(query, path) {
			scored << MentionMatch{
				kind:  .file
				value: path
				score: score
				rank:  i
			}
		}
	}
	for i, skill in registry.skills {
		if score := commands.fuzzy_score(query, skill.name) {
			scored << MentionMatch{
				kind:        .skill
				value:       skill.name
				description: skill.description
				score:       score
				rank:        i
			}
		}
	}
	for i in 1 .. scored.len {
		mut j := i
		for j > 0 && (scored[j].score > scored[j - 1].score
			|| (scored[j].score == scored[j - 1].score && scored[j].rank < scored[j - 1].rank)) {
			scored[j - 1], scored[j] = scored[j], scored[j - 1]
			j--
		}
	}
	return scored
}

fn (app &App) palette_matches() []commands.Command {
	query := app.palette_query() or { return []commands.Command{} }
	return commands.filter(query.trim_space())
}

fn (app &App) palette_selected() ?commands.Command {
	matches := app.palette_matches()
	if matches.len == 0 {
		return none
	}
	mut index := app.palette_index
	if index < 0 {
		index = 0
	}
	if index >= matches.len {
		index = matches.len - 1
	}
	return matches[index]
}

fn (mut app App) move_palette(delta int) {
	if app.active_palette_kind() == 'effort' {
		options := app.reasoning_effort_options()
		if options.len == 0 {
			return
		}
		app.palette_index += delta
		if app.palette_index < 0 {
			app.palette_index = 0
		}
		if app.palette_index >= options.len {
			app.palette_index = options.len - 1
		}
		return
	}
	if app.active_palette_kind() == 'mention' {
		app.move_mention_palette(delta)
		return
	}
	matches := app.palette_matches()
	if matches.len == 0 {
		return
	}
	app.palette_index += delta
	if app.palette_index < 0 {
		app.palette_index = 0
	}
	if app.palette_index >= matches.len {
		app.palette_index = matches.len - 1
	}
}

fn (mut app App) handle_effort_picker_key(key_name string) bobatea.Cmd {
	options := app.reasoning_effort_options()
	match key_name {
		'up' {
			app.move_palette(-1)
		}
		'down' {
			app.move_palette(1)
		}
		'enter' {
			if options.len == 0 {
				app.command_info('no reasoning effort options are known for this model')
			} else if app.palette_index >= 0 && app.palette_index < options.len {
				effort := options[app.palette_index]
				app.select_reasoning_effort(effort)
				app.command_info('reasoning effort set to ${effort}')
			}
			app.effort_picker = false
		}
		'escape' {
			app.effort_picker = false
		}
		else {}
	}
	return bobatea.no_cmd
}

fn (mut app App) move_mention_palette(delta int) {
	matches := app.mention_palette_matches()
	if matches.len == 0 {
		return
	}
	app.palette_index += delta
	if app.palette_index < 0 {
		app.palette_index = 0
	}
	if app.palette_index >= matches.len {
		app.palette_index = matches.len - 1
	}
}

fn (app &App) selected_mention() ?MentionMatch {
	matches := app.mention_palette_matches()
	if matches.len == 0 {
		return none
	}
	mut index := app.palette_index
	if index < 0 {
		index = 0
	}
	if index >= matches.len {
		index = matches.len - 1
	}
	return matches[index]
}

fn mention_has_whitespace(value string) bool {
	for r in value {
		if r == ` ` || r == `\t` || r == `\n` || r == `\r` {
			return true
		}
	}
	return false
}

fn mention_completion_text(item MentionMatch) string {
	mut value := item.value
	if item.kind == .file && mention_has_whitespace(value) {
		value = '"${value}"'
	}
	return '@' + value
}

fn (mut app App) complete_palette() {
	if app.palette_kind == 'mention' {
		selected := app.selected_mention() or { return }
		mut start := app.cursor - 1
		for start >= 0 && app.input[start] != `@` {
			start--
		}
		if start < 0 {
			return
		}
		text := mention_completion_text(selected)
		mut updated := app.input[..start].clone()
		updated << text.runes()
		updated << app.input[app.cursor..]
		app.input = updated
		app.cursor = start + text.runes().len
		app.palette_index = 0
		return
	}
	cmd := app.palette_selected() or { return }
	app.input = ('/' + cmd.name).runes()
	app.cursor = app.input.len
	app.palette_index = 0
}

fn (mut app App) submit_palette() bobatea.Cmd {
	if app.active_palette_kind() == 'mention' {
		app.palette_kind = 'mention'
		if app.selected_mention() != none {
			app.complete_palette()
			app.insert_runes([' '.runes()[0]])
		}
		return bobatea.no_cmd
	}
	query := app.palette_query() or { return bobatea.no_cmd }
	if query.trim_space() == '' {
		// A bare "/" completes the highlighted command instead of running it,
		// so a stray Enter cannot wipe history.
		app.complete_palette()
		return bobatea.no_cmd
	}
	cmd := app.palette_selected() or {
		app.command_info('no matching commands')
		app.clear_input()
		return bobatea.no_cmd
	}
	return app.run_command(cmd)
}

fn (mut app App) run_command(cmd commands.Command) bobatea.Cmd {
	app.cfg.logger.info('ui command /${cmd.name}')
	match cmd.name {
		'help' {
			app.show_help()
		}
		'effort' {
			if app.reasoning_effort_options().len == 0 {
				if app.cfg.reasoning_metadata_known && !app.cfg.reasoning_supported {
					app.command_info('model ${app.cfg.model} does not advertise reasoning support')
				} else {
					app.command_info('reasoning effort support is unknown for ${app.cfg.model}; configure reasoning_effort_levels in config.toml if supported')
				}
				app.clear_input()
				return bobatea.no_cmd
			}
			app.open_effort_picker()
		}
		'login' {
			if app.busy {
				app.command_info('cannot run /login while a turn is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			if app.shell_running {
				app.command_info('cannot run /login while a shell command is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			app.open_login(false)
		}
		'models' {
			if app.busy {
				app.command_info('cannot run /models while a turn is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			if app.shell_running {
				app.command_info('cannot run /models while a shell command is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			return app.open_models_picker()
		}
		'new' {
			if app.busy {
				app.command_info('cannot run /new while a turn is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			if app.shell_running {
				app.command_info('cannot run /new while a shell command is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			app.clear_context()
		}
		'init' {
			if app.busy {
				app.command_info('cannot run /init while a turn is running')
				app.clear_input()
				return bobatea.no_cmd
			}
			return app.run_init()
		}
		else {
			app.command_info('unknown command: /${cmd.name}')
			app.clear_input()
		}
	}
	return bobatea.no_cmd
}

// run_init dispatches the AGENTS.md-generator prompt as a build turn, even when
// the UI is in plan mode. The header keeps the user's selected mode; the status
// line shows the mode the turn actually runs with.
fn (mut app App) run_init() bobatea.Cmd {
	if app.state == unsafe { nil } {
		app.clear_input()
		return bobatea.no_cmd
	}
	cmd := app.start_turn_with(commands.init_prompt(), .build, '/init')
	if app.mode == .plan {
		app.command_info('running /init in build mode')
	}
	return cmd
}

fn (mut app App) clear_context() {
	if app.state != unsafe { nil } {
		app.state.agent.clear_history()
	}
	app.transcript = []Line{}
	app.stream_line = -1
	app.streamed_text = ''
	app.reset_thought()
	app.turn_tools = 0
	app.scroll_pos = 0
	app.follow = true
	app.hover_tool_idx = -1
	app.next_tool_id = 0
	app.spinner = 0
	app.activity = ''
	app.clear_input()
	app.command_info('new conversation — context and history cleared')
}

fn (mut app App) show_help() {
	app.clear_input()
	app.transcript << Line{
		kind: .info
		text: 'Commands\n' +
			'  /login  Configure a provider and API key\n' +
			'  /models Choose the active model; ctrl+p pins favorites\n' +
			'  /effort Choose a supported reasoning effort for this model\n' +
			'  /new   Start a fresh conversation (clears context and history)\n' +
			'  /init  Inspect the project and create or update AGENTS.md (build mode)\n' +
			'  /help  Show this help\n\n' +
			'Shell\n' +
			'  !cmd   Run a shell command and add its output to context\n' +
			'  !!cmd  Run a shell command without adding it to context\n\n' +
			'Type / to open the command palette. Type to filter, ↑/↓ select, Tab completes, Enter runs, Esc closes.\n\n' +
			'Tips\n' +
			'  Tab switches plan/build; /effort changes supported reasoning levels\n' +
			'  Shift+Enter inserts a newline; Enter sends or steers\n' +
			'  PgUp/PgDn or the mouse wheel scrolls the transcript\n' +
			'  Ctrl+C clears the draft, cancels a turn, or stops waiting for a shell command\n' +
			'  Ctrl+D quits'
	}
	app.follow = true
}

fn (mut app App) command_info(text string) {
	app.transcript << Line{
		kind: .info
		text: text
	}
	app.follow = true
}

fn (mut app App) submit() bobatea.Cmd {
	text := app.input.string().trim_space()
	if invocation := parse_shell_command(text) {
		if invocation.command == '' {
			return bobatea.no_cmd
		}
		return app.start_shell(invocation.command, invocation.include_context)
	}
	if app.palette_open() {
		if app.mention_palette_query() != none {
			if app.selected_mention() != none {
				app.palette_kind = 'mention'
				app.complete_palette()
				app.insert_runes(' '.runes())
				return bobatea.no_cmd
			}
		} else {
			return app.submit_palette()
		}
	}
	if text == '' {
		app.cfg.logger.debug('ui submit ignored empty')
		return bobatea.no_cmd
	}
	if app.busy {
		if app.state == unsafe { nil } {
			return bobatea.no_cmd
		}
		app.cfg.logger.info('ui steer chars=${text.len}')
		app.cfg.logger.debug('ui steer input=${logging.log_preview(text, 200)}')
		app.state.agent.add_steer(text)
		app.transcript << Line{
			kind: .user
			text: text
		}
		app.clear_input()
		app.follow = true
		return bobatea.no_cmd
	}
	return app.start_turn(text)
}

struct ShellCommand {
	command         string
	include_context bool
}

// parse_shell_command recognizes the leading shell marker: a single "!" adds
// the command and output to model context; "!!" runs it as display-only.
fn parse_shell_command(text string) ?ShellCommand {
	if !text.starts_with('!') {
		return none
	}
	silent := text.starts_with('!!')
	mut prefix_len := 1
	if silent {
		prefix_len = 2
	}
	return ShellCommand{
		command:         text[prefix_len..].trim_space()
		include_context: !silent
	}
}

fn (mut app App) start_shell(command string, include_context bool) bobatea.Cmd {
	if app.state == unsafe { nil } {
		return bobatea.no_cmd
	}
	if app.shell_running {
		app.command_info('a shell command is already running')
		return bobatea.no_cmd
	}
	label := if include_context { '! ' } else { '!! ' }
	app.transcript << Line{
		kind: .shell
		text: label + command
	}
	app.clear_input()
	app.shell_running = true
	app.shell_id++
	id := app.shell_id
	was_ticking := app.busy
	if !app.busy {
		app.activity = 'running shell…'
	}
	app.follow = true
	app.cfg.logger.info('ui shell start id=${id} include_context=${include_context} chars=${command.len}')
	app.cfg.logger.debug('ui shell command=${logging.log_preview(command, 200)}')
	shell_cmd := bobatea.cmd_fn(fn [command, include_context, id] () bobatea.Msg {
		result := shell.run(command)
		return ShellReplyMsg{
			reply:           result
			command:         command
			include_context: include_context
			id:              id
		}
	})
	if was_ticking {
		return shell_cmd
	}
	return bobatea.batch(shell_cmd, tick_cmd())
}

fn (mut app App) start_turn(text string) bobatea.Cmd {
	return app.start_turn_with_refs(text, app.mode, text, skill_references(text),
		file_references(text))
}

fn skill_references(text string) []string {
	return skill_references_from(text, skills.discover())
}

fn skill_references_from(text string, registry skills.Registry) []string {
	mut selected := []string{}
	for raw in text.split_any(' \t\r\n') {
		if !raw.starts_with('@') || raw.len < 2 {
			continue
		}
		mut name := raw[1..]
		for name.len > 0 && name[name.len - 1] in [`,`, `.`, `;`, `:`, `!`, `?`, `)`, `]`, `}`] {
			name = name[..name.len - 1]
		}
		if name != '' && registry.find(name) != none && name !in selected {
			selected << name
		}
	}
	return selected
}

fn file_references(text string) []string {
	return file_references_from(text, skills.discover(), os.getwd())
}

fn mention_boundary(r rune) bool {
	return r == ` ` || r == `\t` || r == `\n` || r == `\r`
}

// trim_file_reference removes trailing sentence punctuation only when the
// longer token does not itself name a file. A file such as "notes.v" therefore
// keeps its extension, while "notes.v," still resolves.
fn trim_file_reference(raw string, root string) string {
	mut candidate := raw
	for candidate != '' {
		if files.resolve(root, candidate) != none {
			return candidate
		}
		last := candidate[candidate.len - 1]
		if last !in [`,`, `.`, `;`, `:`, `!`, `?`, `)`, `]`, `}`] {
			break
		}
		candidate = candidate[..candidate.len - 1]
	}
	return candidate
}

// file_references_from returns files mentioned as @path tokens. Quoted paths
// support spaces; unquoted paths run to the next whitespace. A token that names
// a skill is left to skill_references_from so an exact @skill keeps its meaning.
fn file_references_from(text string, registry skills.Registry, root string) []string {
	runes := text.runes()
	mut selected := []string{}
	mut seen := map[string]bool{}
	mut i := 0
	for i < runes.len {
		if runes[i] != `@` {
			i++
			continue
		}
		if i > 0 && !mention_boundary(runes[i - 1]) {
			i++
			continue
		}
		mut j := i + 1
		if j >= runes.len {
			break
		}
		mut raw := ''
		if runes[j] == `"` {
			j++
			start := j
			for j < runes.len && runes[j] != `"` {
				j++
			}
			if j >= runes.len {
				break
			}
			raw = runes[start..j].string()
			j++
		} else {
			start := j
			for j < runes.len && !mention_boundary(runes[j]) {
				j++
			}
			raw = runes[start..j].string()
		}
		i = j
		raw = trim_file_reference(raw, root)
		if raw == '' || registry.find(raw) != none {
			continue
		}
		path := files.resolve(root, raw) or { continue }
		if seen[path] {
			continue
		}
		seen[path] = true
		selected << path
	}
	return selected
}

// start_turn_with sends text to the model in mode while showing display in the
// transcript. Commands use a compact display line for their long prompts.
fn (mut app App) start_turn_with(text string, mode agent.Mode, display string) bobatea.Cmd {
	return app.start_turn_with_refs(text, mode, display, [], [])
}

fn (mut app App) start_turn_with_refs(text string, mode agent.Mode, display string, selected_skills []string, selected_files []string) bobatea.Cmd {
	if app.state == unsafe { nil } {
		return bobatea.no_cmd
	}
	already_ticking := app.busy || app.shell_running
	if display != '' {
		app.transcript << Line{
			kind: .user
			text: display
		}
	}
	app.clear_input()
	app.busy = true
	app.turn_mode = mode
	app.follow = true
	app.scroll_pos = 0
	app.spinner = 0
	app.activity = 'thinking…'
	app.stream_line = -1
	app.streamed_text = ''
	app.reset_thought()
	app.turn_tools = 0
	app.last_tick_ms = time.now().unix_milli()
	app.cfg.logger.info('ui turn dispatch mode=${mode} chars=${text.len} files=${selected_files.len} skills=${selected_skills.len}')
	if text != '' {
		app.cfg.logger.debug('ui turn input=${logging.log_preview(text, 200)}')
	}
	mut state := app.state
	turn_cmd := bobatea.cmd_fn(fn [mut state, text, mode, selected_skills, selected_files] () bobatea.Msg {
		result := state.agent.run_turn_with_refs(text, mode, selected_skills, selected_files)
		return AgentReplyMsg{
			result: result
		}
	})
	if already_ticking {
		return turn_cmd
	}
	return bobatea.batch(turn_cmd, tick_cmd())
}

fn (mut app App) handle_tick() bobatea.Cmd {
	now := time.now().unix_milli()
	if (app.busy || app.shell_running) && app.last_tick_ms > 0 && now - app.last_tick_ms > 1000 {
		app.cfg.logger.warn('ui tick delayed by ${now - app.last_tick_ms}ms')
	}
	app.last_tick_ms = now
	app.spinner = (app.spinner + 1) % spinner_frames.len
	drained := app.drain_events()
	if drained > 0 {
		app.cfg.logger.debug('ui tick drained=${drained}')
	}
	if app.busy || app.shell_running || app.login.fetching {
		return tick_cmd()
	}
	app.activity = ''
	return bobatea.no_cmd
}

fn (mut app App) drain_events() int {
	if app.state == unsafe { nil } {
		return 0
	}
	mut count := 0
	for {
		event := app.state.agent.try_event() or { break }
		app.handle_turn_event(event)
		count++
	}
	return count
}

fn (mut app App) handle_turn_event(event turn.TurnEvent) {
	app.cfg.logger.debug('ui handle_turn_event kind=${event.kind} text_chars=${event.text.len} tool=${event.tool} buffered=${event.buffered}')
	match event.kind {
		.thinking {
			app.begin_thought()
			app.tool_batch_count = 0
			app.current_tool_group_id = 0
			app.activity = 'thinking…'
		}
		.retry {
			app.activity = event.text
		}
		.reasoning_delta {
			app.append_reasoning(event)
		}
		.text_delta {
			if event.text == '' {
				return
			}
			app.finalize_thought()
			app.streamed_text += event.text
			if app.stream_line < 0 {
				app.transcript << Line{
					kind: .assistant
					text: event.text
				}
				app.stream_line = app.transcript.len - 1
				app.cfg.logger.debug('ui text_delta created_stream_line stream_line=${app.stream_line}')
			} else {
				mut line := app.transcript[app.stream_line]
				line.text += event.text
				app.transcript[app.stream_line] = line
			}
			app.activity = 'working…'
		}
		.text_end {
			app.finalize_thought()
			app.finalize_stream_line()
		}
		.tool_start {
			app.finalize_thought()
			app.finalize_stream_line()
			app.activity = 'working…'
			app.next_tool_id++
			if event.tool != 'read_skill' {
				app.tool_batch_count++
				if app.tool_batch_count == 2 {
					app.tool_batch_id++
					app.current_tool_group_id = app.tool_batch_id
					prior_tool_id := app.next_tool_id - 1
					for i in 0 .. app.transcript.len {
						mut prior := app.transcript[i]
						if prior.tool_call_id == prior_tool_id
							&& (prior.kind == .tool || prior.kind == .tool_output) {
							prior.tool_group_id = app.current_tool_group_id
							app.transcript[i] = prior
						}
					}
				}
			}
			app.transcript << Line{
				kind:          .tool
				text:          format_tool_call(event.tool, event.args)
				tool_call_id:  app.next_tool_id
				tool_group_id: if event.tool == 'read_skill' {
					0
				} else {
					app.current_tool_group_id
				}
				tool_status:   .running
				expanded:      false
			}
			app.turn_tools++
		}
		.tool_result {
			if event.tool == 'read_skill' {
				for i in 0 .. app.transcript.len {
					mut line := app.transcript[i]
					if line.kind == .tool && line.tool_call_id == app.next_tool_id {
						line.tool_status = if event.failed { .failure } else { .success }
						app.transcript[i] = line
						break
					}
				}
				app.activity = 'working…'
				return
			}
			text := if event.result == '' { '(no output)' } else { event.result }
			mut group_id := 0
			for i in 0 .. app.transcript.len {
				mut line := app.transcript[i]
				if line.kind == .tool && line.tool_call_id == app.next_tool_id {
					line.tool_status = if event.failed { .failure } else { .success }
					group_id = line.tool_group_id
					app.transcript[i] = line
					break
				}
			}
			app.transcript << Line{
				kind:          .tool_output
				text:          text
				tool_call_id:  app.next_tool_id
				tool_group_id: group_id
			}
			app.activity = 'working…'
		}
	}
}

fn (mut app App) reset_thought() {
	app.think_line = -1
	app.think_body_line = -1
	app.think_started_ms = 0
	app.think_first_ms = 0
	app.think_last_ms = 0
	app.think_buffered = false
}

// begin_thought opens one header per request. A provider retry re-emits
// `thinking` without ending the request, so an open block is left alone.
fn (mut app App) begin_thought() {
	if app.think_line >= 0 {
		app.cfg.logger.debug('ui begin_thought skipped already_open think_line=${app.think_line}')
		return
	}
	app.cfg.logger.info('ui begin_thought start')
	app.transcript << Line{
		kind: .thinking
		text: 'Thinking…'
	}
	app.think_line = app.transcript.len - 1
	app.think_started_ms = time.now().unix_milli()
	app.cfg.logger.debug('ui begin_thought think_line=${app.think_line} think_started_ms=${app.think_started_ms}')
}

fn (mut app App) append_reasoning(event turn.TurnEvent) {
	app.begin_thought()
	now := time.now().unix_milli()
	if app.think_first_ms == 0 {
		app.think_first_ms = now
		app.cfg.logger.debug('ui append_reasoning first_chunk think_first_ms=${app.think_first_ms} since_start_ms=${app.think_first_ms - app.think_started_ms} buffered=${event.buffered}')
	}
	app.think_last_ms = now
	if event.buffered {
		app.think_buffered = true
		app.cfg.logger.debug('ui append_reasoning buffered_chunk')
	}
	if app.think_body_line < 0 {
		app.transcript << Line{
			kind: .reasoning
		}
		app.think_body_line = app.transcript.len - 1
		app.cfg.logger.debug('ui append_reasoning created_body_line think_body_line=${app.think_body_line}')
	}
	mut line := app.transcript[app.think_body_line]
	line.text += event.text
	if line.text.len > reasoning_text_limit {
		mut start := line.text.len - reasoning_text_limit
		// Never cut through a UTF-8 continuation byte.
		for start < line.text.len && (line.text[start] & 0xc0) == 0x80 {
			start++
		}
		line.text = line.text[start..]
	}
	app.transcript[app.think_body_line] = line
	app.activity = 'thinking…'
	app.cfg.logger.debug('ui append_reasoning done total_reasoning_chars=${line.text.len} think_last_ms=${app.think_last_ms}')
}

fn (mut app App) finalize_thought() {
	if app.think_line < 0 {
		app.cfg.logger.debug('ui finalize_thought skipped no_thought')
		return
	}
	now := time.now().unix_milli()
	duration := if app.think_first_ms > 0 && !app.think_buffered {
		app.think_last_ms - app.think_first_ms
	} else {
		now - app.think_started_ms
	}
	app.cfg.logger.info('ui finalize_thought think_started_ms=${app.think_started_ms} think_first_ms=${app.think_first_ms} think_last_ms=${app.think_last_ms} now=${now} duration_ms=${duration} buffered=${app.think_buffered} think_line=${app.think_line} think_body_line=${app.think_body_line}')
	if app.think_line < app.transcript.len {
		mut line := app.transcript[app.think_line]
		line.text = 'Thought for ${format_thought_duration(duration)}'
		app.transcript[app.think_line] = line
	}
	if app.think_body_line >= 0 && app.think_body_line < app.transcript.len {
		app.transcript.delete(app.think_body_line)
		if app.stream_line > app.think_body_line {
			app.stream_line--
		}
	}
	app.reset_thought()
	app.activity = 'working…'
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

fn (mut app App) finalize_stream_line() {
	if app.stream_line >= 0 && app.stream_line < app.transcript.len {
		mut line := app.transcript[app.stream_line]
		if line.kind == .assistant && !line.markdown {
			line.markdown = true
			line.md_width = -1
			app.transcript[app.stream_line] = line
		}
	}
	app.stream_line = -1
}

fn tool_label(tool string) string {
	if tool == 'read_skill' {
		return 'Skill'
	}
	if tool == '' {
		return 'Tool'
	}
	runes := tool.runes()
	if runes.len == 1 {
		return runes[0].str().to_upper()
	}
	return runes[0].str().to_upper() + runes[1..].string()
}

fn tool_summary(tool string, args string) string {
	if args == '' {
		return ''
	}
	parsed := json2.decode[map[string]string](args) or { return args }
	return match tool {
		'read', 'write', 'edit' { parsed['path'] or { '' } }
		'read_skill' { parsed['name'] or { '' } }
		'bash' { parsed['command'] or { '' } }
		else { args }
	}
}

fn shorten_tool_summary(s string) string {
	clean := s.replace('\r', ' ').replace('\n', ' ').replace('\t', ' ').trim_space()
	runes := clean.runes()
	if runes.len <= tool_summary_limit {
		return clean
	}
	return runes[..tool_summary_limit - 1].string() + '…'
}

fn format_tool_call(tool string, args string) string {
	label := tool_label(tool)
	summary := shorten_tool_summary(tool_summary(tool, args))
	if summary == '' {
		return label
	}
	return '${label} (${summary})'
}

fn tool_status_icon(status ToolStatus) string {
	return match status {
		.running { '□' }
		.success { '✓' }
		.failure { '✗' }
	}
}

fn (mut app App) handle_reply(msg AgentReplyMsg) bobatea.Cmd {
	app.drain_events()
	app.finalize_thought()
	app.finalize_stream_line()
	app.busy = false
	app.activity = if app.shell_running { 'running shell…' } else { '' }
	app.stream_line = -1
	app.cfg.logger.debug('ui reply error=${msg.result.error != ''} steps=${msg.result.steps.len} text_chars=${msg.result.text.len}')
	if msg.result.error != '' {
		if app.state != unsafe { nil } {
			app.state.agent.clear_steers()
		}
		if msg.result.error == 'cancelled' {
			app.transcript << Line{
				kind: .info
				text: 'turn cancelled'
			}
		} else {
			app.transcript << Line{
				kind: .error
				text: msg.result.error
			}
		}
	} else {
		if app.turn_tools == 0 && msg.result.steps.len > 0 {
			app.cfg.logger.info('ui fallback steps=${msg.result.steps.len}')
			for step in msg.result.steps {
				app.next_tool_id++
				app.transcript << Line{
					kind:         .tool
					text:         format_tool_call(step.tool, step.args)
					tool_call_id: app.next_tool_id
					tool_status:  if step.failed { .failure } else { .success }
					expanded:     false
				}
				app.transcript << Line{
					kind:         .tool_output
					text:         step.result
					tool_call_id: app.next_tool_id
				}
				app.turn_tools++
			}
		}
		if msg.result.text != '' && app.streamed_text == '' {
			app.cfg.logger.info('ui fallback text_chars=${msg.result.text.len}')
			app.transcript << Line{
				kind:     .assistant
				text:     msg.result.text
				markdown: true
				md_width: -1
			}
		}
	}
	app.streamed_text = ''
	app.turn_tools = 0
	if app.state != unsafe { nil } && msg.result.error == '' && app.state.agent.has_steers() {
		app.cfg.logger.info('ui follow-up turn for late steer')
		return app.start_turn_with('', app.turn_mode, '')
	}
	return bobatea.no_cmd
}

fn (mut app App) handle_shell_reply(msg ShellReplyMsg) bobatea.Cmd {
	if msg.id != app.shell_id {
		app.cfg.logger.debug('ui shell result ignored id=${msg.id} current=${app.shell_id}')
		return bobatea.no_cmd
	}
	app.shell_running = false
	if !app.busy {
		app.activity = ''
	}
	display := if msg.reply.output == '' { '(no output)' } else { msg.reply.output }
	app.transcript << Line{
		kind: .shell_output
		text: display
	}
	if msg.reply.timed_out {
		app.transcript << Line{
			kind: .error
			text: 'shell command timed out after ${shell.default_timeout_seconds}s'
		}
	} else if msg.reply.exit_code != 0 {
		app.transcript << Line{
			kind: .info
			text: 'shell command exited with code ${msg.reply.exit_code}'
		}
	}
	if msg.include_context && app.state != unsafe { nil } {
		app.state.agent.add_shell_context(msg.command, msg.reply.output, msg.reply.exit_code, msg.reply.timed_out)
		if app.busy {
			app.transcript << Line{
				kind: .info
				text: 'shell output queued for the next turn'
			}
		}
	} else if !msg.include_context {
		app.transcript << Line{
			kind: .info
			text: 'output not added to context'
		}
	}
	app.follow = true
	app.cfg.logger.info('ui shell done id=${msg.id} exit=${msg.reply.exit_code} timed_out=${msg.reply.timed_out} chars=${msg.reply.output.len} include_context=${msg.include_context}')
	return bobatea.no_cmd
}

fn (app App) term_width() int {
	if app.win_width > 0 {
		return app.win_width
	}
	return fallback_width
}

fn (app App) term_height() int {
	if app.win_height > 0 {
		return app.win_height
	}
	return fallback_height
}

fn (app App) input_width() int {
	width := app.term_width() - 4
	return if width < 1 { 1 } else { width }
}

fn (app App) input_layout() InputLayout {
	return input_layout(app.input, app.cursor, app.input_width())
}

fn (app App) input_row_count() int {
	layout := app.input_layout()
	rows := if layout.rows.len < 1 { 1 } else { layout.rows.len }
	limit := app.input_limit()
	return if rows > limit { limit } else { rows }
}

fn (app App) input_limit() int {
	limit := app.term_height() - 4
	if limit < 1 {
		return 1
	}
	return if limit > input_max_rows { input_max_rows } else { limit }
}

fn (app App) transcript_visible() int {
	separator_y := app.term_height() - 2 - app.input_row_count()
	visible := separator_y - 2
	return if visible < 0 { 0 } else { visible }
}

fn (mut app App) max_transcript_top() int {
	lines := app.render_lines(app.term_width() - 2)
	visible := app.transcript_visible()
	if lines.len > visible {
		return lines.len - visible
	}
	return 0
}

fn (mut app App) scroll_up() {
	app.scroll_lines(-page_scroll)
}

fn (mut app App) scroll_down() {
	app.scroll_lines(page_scroll)
}

// scroll_lines moves the transcript viewport by a signed number of lines and
// recomputes follow, so page keys and the mouse wheel share one implementation.
fn (mut app App) scroll_lines(lines int) {
	if lines == 0 {
		return
	}
	max_top := app.max_transcript_top()
	mut top := if app.follow { max_top } else { app.scroll_pos }
	top += lines
	if top < 0 {
		top = 0
	} else if top > max_top {
		top = max_top
	}
	app.scroll_pos = top
	app.follow = top >= max_top
}

fn (mut app App) handle_mouse(msg bobatea.MouseMsg) bobatea.Cmd {
	if app.palette_open() {
		// Keep wheel scrolling, but do not let clicks and hovers fall through to
		// the transcript hidden under the palette.
		match msg.action {
			.scroll_up { app.scroll_lines(-wheel_scroll) }
			.scroll_down { app.scroll_lines(wheel_scroll) }
			else {}
		}
		return bobatea.no_cmd
	}
	match msg.action {
		.scroll_up { app.scroll_lines(-wheel_scroll) }
		.scroll_down { app.scroll_lines(wheel_scroll) }
		.move {
			app.update_tool_hover(msg.y)
		}
		.drag {
			app.update_tool_hover(msg.y)
		}
		.release {}
		.press {
			app.update_tool_hover(msg.y)
			if msg.button == .left {
				idx := app.transcript_index_from_mouse_y(msg.y)
				if idx >= 0 && idx < app.transcript.len && app.transcript[idx].kind == .tool {
					mut line := app.transcript[idx]
					line.expanded = !line.expanded
					app.transcript[idx] = line
				}
			}
		}
	}
	return bobatea.no_cmd
}

fn (mut app App) update_tool_hover(y int) {
	idx := app.transcript_index_from_mouse_y(y)
	if idx >= 0 && idx < app.transcript.len && app.transcript[idx].kind == .tool {
		app.hover_tool_idx = idx
	} else {
		app.hover_tool_idx = -1
	}
}

// transcript_index_from_mouse_y maps a terminal y-coordinate to a transcript
// index by replicating view()'s scroll math and using RenderLine.line_idx.
fn (mut app App) transcript_index_from_mouse_y(y int) int {
	width := app.win_width
	height := app.win_height
	if width < 10 || height < 8 {
		return -1
	}
	layout := app.input_layout()
	visible_rows, _ := input_view(layout, app.input_limit())
	input_rows := if visible_rows.len < 1 { 1 } else { visible_rows.len }
	separator_y := height - 2 - input_rows
	transcript_visible := separator_y - 2
	if transcript_visible <= 0 {
		return -1
	}
	// Terminal mouse coordinates are 1-based. The transcript area starts at
	// zero-based y=2 (terminal row 3), after the header and top rule.
	row := y - 1
	if row < 2 || row >= 2 + transcript_visible {
		return -1
	}
	render_lines := app.render_lines(width - 2)
	max_top := if transcript_visible > 0 && render_lines.len > transcript_visible {
		render_lines.len - transcript_visible
	} else {
		0
	}
	mut top := if app.follow { max_top } else { app.scroll_pos }
	if top < 0 {
		top = 0
	}
	if top > max_top {
		top = max_top
	}
	render_line_idx := (row - 2) + top
	if render_line_idx < 0 || render_line_idx >= render_lines.len {
		return -1
	}
	return render_lines[render_line_idx].line_idx
}

struct InputLayout {
	rows       []string
	starts     []int
	ends       []int
	cursor_row int
	cursor_col int
}

// input_layout wraps the input exactly like the renderer. It keeps the input
// index at the start and end of every visual row so movement keys can work on
// what the user actually sees.
fn input_layout(input []rune, cursor int, width int) InputLayout {
	row_width := if width < 1 { 1 } else { width }
	mut rows := []string{}
	mut starts := [0]
	mut ends := []int{}
	mut current := []rune{}
	mut cursor_row := 0
	mut cursor_col := 0
	mut cursor_set := false

	for i, r in input {
		if r != `\n` && current.len >= row_width {
			rows << current.string()
			ends << i
			current = []rune{}
			starts << i
		}
		if !cursor_set && i == cursor {
			cursor_row = rows.len
			cursor_col = current.len
			cursor_set = true
		}
		if r == `\n` {
			rows << current.string()
			ends << i
			current = []rune{}
			starts << i + 1
		} else {
			current << r
		}
	}

	if !cursor_set {
		cursor_row = rows.len
		cursor_col = current.len
	}
	rows << current.string()
	ends << input.len

	return InputLayout{
		rows:       rows
		starts:     starts
		ends:       ends
		cursor_row: cursor_row
		cursor_col: cursor_col
	}
}

fn input_view(layout InputLayout, max_rows int) ([]string, int) {
	limit := if max_rows < 1 { 1 } else { max_rows }
	if layout.rows.len <= limit {
		return layout.rows, 0
	}
	mut offset := layout.cursor_row - limit + 1
	if offset < 0 {
		offset = 0
	}
	max_offset := layout.rows.len - limit
	if offset > max_offset {
		offset = max_offset
	}
	return layout.rows[offset..offset + limit], offset
}

fn mode_name(mode agent.Mode) string {
	return if mode == .plan { 'plan' } else { 'build' }
}

fn pad_right(text string, width int) string {
	runes := text.runes()
	if runes.len >= width {
		return text
	}
	return text + ' '.repeat(width - runes.len)
}

fn clip_to_width(text string, width int) string {
	if width < 1 {
		return ''
	}
	runes := text.runes()
	if runes.len <= width {
		return text
	}
	return runes[..width - 1].string() + '…'
}

fn (mut app App) draw_mention_palette(mut ctx bobatea.Context, separator_y int, width int) {
	matches := app.mention_palette_matches()
	max_rows := separator_y - 2
	if max_rows < 1 {
		return
	}
	mut rows := if matches.len == 0 {
		1
	} else if matches.len > palette_max_rows {
		palette_max_rows
	} else {
		matches.len
	}
	if rows > max_rows {
		rows = max_rows
	}
	top := separator_y - rows
	if top < 2 {
		return
	}
	mut selected := app.palette_index
	if selected < 0 {
		selected = 0
	}
	if matches.len > 0 && selected >= matches.len {
		selected = matches.len - 1
	}
	mut start := 0
	if matches.len > rows && selected >= rows {
		start = selected - rows + 1
	}
	body_width := if width - 2 < 1 { 1 } else { width - 2 }
	for i in 0 .. rows {
		y := top + i
		if matches.len == 0 {
			ctx.set_color(bobatea.Color{ r: 210, g: 170, b: 100 })
			message := if app.files_loading {
				'loading project files…'
			} else {
				'no matching files or skills'
			}
			ctx.draw_text(1, y, clip_to_width(message, body_width))
			ctx.reset_color()
			continue
		}
		idx := start + i
		if idx >= matches.len {
			break
		}
		item := matches[idx]
		label := if item.kind == .file { 'file' } else { 'skill' }
		mut text := pad_right(label, 5) + ' @' + item.value
		if item.kind == .skill && item.description != '' {
			text += '   ${item.description}'
		}
		text = clip_to_width(text, body_width)
		if idx == selected {
			bobatea.paint_text_on_background(mut ctx, 1, y, bobatea.Color{ r: 55, g: 62, b: 76 },
				bobatea.Color{ r: 245, g: 245, b: 245 }, pad_right(text, body_width))
			ctx.reset_bg_color()
			ctx.reset_color()
		} else {
			ctx.set_color(bobatea.Color{ r: 155, g: 155, b: 155 })
			ctx.draw_text(1, y, text)
			ctx.reset_color()
		}
	}
}

fn (mut app App) draw_effort_palette(mut ctx bobatea.Context, separator_y int, width int) {
	options := app.reasoning_effort_options()
	max_rows := separator_y - 2
	if max_rows < 1 {
		return
	}
	rows := if options.len > max_rows {
		max_rows
	} else if options.len == 0 {
		1
	} else {
		options.len
	}
	top := separator_y - rows
	body_width := if width - 2 < 1 { 1 } else { width - 2 }
	if options.len == 0 {
		ctx.set_color(login_error_color())
		ctx.draw_text(1, top, clip_to_width('reasoning effort support unknown for this model', body_width))
		ctx.reset_color()
		return
	}
	mut start := 0
	if options.len > rows && app.palette_index >= rows {
		start = app.palette_index - rows + 1
	}
	for i in 0 .. rows {
		idx := start + i
		if idx >= options.len {
			break
		}
		effort := options[idx]
		default_note := if effort == app.cfg.reasoning_default_effort { ' · default' } else { '' }
		mandatory_note := if app.cfg.reasoning_mandatory { ' · reasoning required' } else { '' }
		active_note := if effort == current_reasoning_effort(app.cfg) { ' · current' } else { '' }
		text := clip_to_width('${effort}${default_note}${active_note}${mandatory_note}', body_width)
		if idx == app.palette_index {
			bobatea.paint_text_on_background(mut ctx, 1, top + i, bobatea.Color{ r: 55, g: 62, b: 76 },
				bobatea.Color{ r: 245, g: 245, b: 245 }, pad_right(text, body_width))
			ctx.reset_bg_color()
			ctx.reset_color()
		} else {
			ctx.set_color(bobatea.Color{ r: 155, g: 155, b: 155 })
			ctx.draw_text(1, top + i, text)
			ctx.reset_color()
		}
	}
}

// draw_palette paints a fuzzy command or mention palette over the bottom rows
// of the transcript, just above the input separator.
fn (mut app App) draw_palette(mut ctx bobatea.Context, separator_y int, width int) {
	if app.active_palette_kind() == 'effort' {
		app.draw_effort_palette(mut ctx, separator_y, width)
		return
	}
	if app.active_palette_kind() == 'mention' {
		app.draw_mention_palette(mut ctx, separator_y, width)
		return
	}
	matches := app.palette_matches()
	max_rows := separator_y - 2
	if max_rows < 1 {
		return
	}
	mut rows := if matches.len == 0 {
		1
	} else if matches.len > palette_max_rows {
		palette_max_rows
	} else {
		matches.len
	}
	if rows > max_rows {
		rows = max_rows
	}
	top := separator_y - rows
	if top < 2 {
		return
	}
	mut selected := app.palette_index
	if selected < 0 {
		selected = 0
	}
	if matches.len > 0 && selected >= matches.len {
		selected = matches.len - 1
	}
	mut start := 0
	if matches.len > rows && selected >= rows {
		start = selected - rows + 1
	}
	body_width := if width - 2 < 1 { 1 } else { width - 2 }
	for i in 0 .. rows {
		y := top + i
		if matches.len == 0 {
			ctx.set_color(bobatea.Color{
				r: 210
				g: 170
				b: 100
			})
			ctx.draw_text(1, y, clip_to_width('no matching commands', body_width))
			ctx.reset_color()
			continue
		}
		idx := start + i
		if idx >= matches.len {
			break
		}
		cmd := matches[idx]
		left := '/${cmd.name}'
		label := if left.runes().len < palette_label_width {
			pad_right(left, palette_label_width)
		} else {
			left + ' '
		}
		text := clip_to_width('${label}${cmd.summary}', body_width)
		if idx == selected {
			bobatea.paint_text_on_background(mut ctx, 1, y, bobatea.Color{
				r: 55
				g: 62
				b: 76
			}, bobatea.Color{
				r: 245
				g: 245
				b: 245
			}, pad_right(text, body_width))
			ctx.reset_bg_color()
			ctx.reset_color()
		} else {
			ctx.set_color(bobatea.Color{
				r: 155
				g: 155
				b: 155
			})
			ctx.draw_text(1, y, text)
			ctx.reset_color()
		}
	}
}

pub fn (mut app App) view(mut ctx bobatea.Context) {
	width := ctx.window_width()
	height := ctx.window_height()
	app.win_width = width
	app.win_height = height
	if width < 10 || height < 8 {
		return
	}

	ctx.set_color(bobatea.Color{
		r: 230
		g: 230
		b: 230
	})
	ctx.draw_text(1, 0, 'vale')
	ctx.reset_color()

	mode_color := if app.login.active {
		login_accent_color()
	} else if app.mode == .plan {
		bobatea.Color{
			r: 240
			g: 200
			b: 90
		}
	} else {
		bobatea.Color{
			r: 120
			g: 220
			b: 140
		}
	}
	mode_label := if app.login.active {
		'[LOGIN]'
	} else if app.mode == .plan {
		'[PLAN]'
	} else {
		'[BUILD]'
	}
	ctx.set_color(mode_color)
	ctx.draw_text(7, 0, mode_label)
	ctx.reset_color()

	ctx.set_color(bobatea.Color{
		r: 140
		g: 140
		b: 140
	})
	header_model := if app.cfg.model == '' { 'model: -' } else { 'model: ${app.cfg.model}' }
	ctx.draw_text(15, 0, '${header_model} · effort: ${current_reasoning_effort(app.cfg)}')
	ctx.reset_color()

	ctx.set_color(bobatea.Color{
		r: 70
		g: 70
		b: 70
	})
	ctx.draw_text(0, 1, '─'.repeat(width))
	if app.login.active {
		ctx.draw_text(0, height - 2, '─'.repeat(width))
		ctx.reset_color()
		cursor_x, cursor_y, has_cursor := app.draw_login(mut ctx, width, height)
		ctx.set_color(bobatea.Color{
			r: 110
			g: 110
			b: 110
		})
		ctx.draw_text(1, height - 1, clip_to_width(app.login_status(), width - 1))
		ctx.reset_color()
		if has_cursor {
			ctx.show_cursor()
			ctx.set_cursor_to_vertical_bar()
			ctx.set_cursor_position(cursor_x + 1, cursor_y + 1)
		} else {
			ctx.hide_cursor()
		}
		return
	}
	ctx.reset_color()

	layout := app.input_layout()
	visible_rows, offset := input_view(layout, app.input_limit())
	input_rows := if visible_rows.len < 1 { 1 } else { visible_rows.len }
	separator_y := height - 2 - input_rows
	transcript_visible := separator_y - 2

	ctx.set_color(bobatea.Color{
		r: 70
		g: 70
		b: 70
	})
	if separator_y > 1 {
		ctx.draw_text(0, separator_y, '─'.repeat(width))
	}
	ctx.reset_color()

	lines := app.render_lines(width - 2)
	max_top := if transcript_visible > 0 && lines.len > transcript_visible {
		lines.len - transcript_visible
	} else {
		0
	}
	mut top := if app.follow { max_top } else { app.scroll_pos }
	if top < 0 {
		top = 0
	}
	if top > max_top {
		top = max_top
	}
	for i in 0 .. transcript_visible {
		idx := top + i
		if idx >= lines.len {
			break
		}
		line := lines[idx]
		if line.batch_gutter {
			ctx.set_color(bobatea.Color{
				r: 75
				g: 75
				b: 75
			})
			ctx.draw_text(1, 2 + i, '│')
			ctx.reset_color()
		}
		is_hovered := line.kind == .tool && line.line_idx == app.hover_tool_idx
		if line.runs.len > 0 {
			ctx.set_color(if is_hovered {
				bobatea.Color{ r: 255, g: 255, b: 100 }
			} else {
				color_for(line.kind)
			})
			ctx.draw_text(if line.batch_gutter { 3 } else { 1 }, 2 + i, line.text)
			ctx.reset_color()
			mut x := if line.batch_gutter { 5 } else { 3 }
			for run in line.runs {
				ctx.set_color(md_style_color(run.style))
				if md_style_has_strikethrough(run.style) {
					ctx.set_style(bobatea.Style.strikethrough)
				}
				if md_style_has_underline(run.style) {
					ctx.set_style(bobatea.Style.underline)
				}
				ctx.draw_text(x, 2 + i, run.text)
				if md_style_has_strikethrough(run.style) || md_style_has_underline(run.style) {
					ctx.clear_style()
				}
				ctx.reset_color()
				x += render.text_width(run.text)
			}
		} else {
			ctx.set_color(if is_hovered {
				bobatea.Color{ r: 255, g: 255, b: 100 }
			} else {
				color_for(line.kind)
			})
			ctx.draw_text(if line.batch_gutter { 3 } else { 1 }, 2 + i, line.text)
			ctx.reset_color()
		}
	}

	if app.palette_open() {
		app.draw_palette(mut ctx, separator_y, width)
	}

	input_y := separator_y + 1
	ctx.set_color(bobatea.Color{
		r: 120
		g: 220
		b: 140
	})
	ctx.draw_text(1, input_y, '>')
	ctx.reset_color()
	for i, row in visible_rows {
		ctx.draw_text(3, input_y + i, row)
	}

	ctx.set_color(bobatea.Color{
		r: 110
		g: 110
		b: 110
	})
	status_mode := mode_name(if app.busy { app.turn_mode } else { app.mode })
	effort_str := current_reasoning_effort(app.cfg)
	shell_note := if app.shell_running { ' · shell running' } else { '' }
	mut status := if app.palette_open() {
		if app.active_palette_kind() == 'effort' {
			'effort · ↑/↓ select · enter choose · esc close'
		} else if app.active_palette_kind() == 'mention' {
			loading := if app.files_loading { ' · loading files…' } else { '' }
			'mention · ↑/↓ select · tab/enter complete · esc close${loading}'
		} else {
			'command · ↑/↓ select · tab complete · enter run · esc close'
		}
	} else if app.busy {
		frame := spinner_frames[app.spinner % spinner_frames.len]
		'${status_mode} · ${frame} ${app.activity}${shell_note} · ctrl+c cancel · effort=${effort_str}'
	} else if app.shell_running {
		frame := spinner_frames[app.spinner % spinner_frames.len]
		'${status_mode} · ${frame} running shell… · ctrl+c stop waiting · effort=${effort_str}'
	} else {
		'${status_mode} · enter send · shift+enter newline · tab mode · /effort (${effort_str}) · pgup/pgdn · ctrl+d quit'
	}
	if !app.follow {
		status += ' · ↑ scrolled'
	}
	ctx.draw_text(1, height - 1, status)
	ctx.reset_color()

	// The cursor is set last, after every draw_text call. bobatea flushes
	// cursor_pos to the terminal as a 1-based coordinate without converting the
	// 0-based grid position, so compensate here.
	cursor_y := input_y + layout.cursor_row - offset
	cursor_x := 3 + layout.cursor_col
	ctx.show_cursor()
	ctx.set_cursor_to_vertical_bar()
	ctx.set_cursor_position(cursor_x + 1, cursor_y + 1)
}

pub fn (mut app App) clone() bobatea.Model {
	return copy_app(app)
}

struct RenderLine {
	kind         LineKind
	line_idx     int // source transcript index
	batch_gutter bool
mut:
	text string
	runs []render.MdRun
}

fn (mut app App) render_lines(width int) []RenderLine {
	mut out := []RenderLine{}
	mut expanded_tools := map[int]bool{}
	mut grouped_tools := map[int]bool{}
	for line in app.transcript {
		if line.kind == .tool && line.tool_call_id > 0 {
			expanded_tools[line.tool_call_id] = line.expanded
			grouped_tools[line.tool_call_id] = line.tool_group_id > 0
		}
	}
	for idx in 0 .. app.transcript.len {
		mut line := app.transcript[idx]
		if line.markdown {
			mut body_width := width - 2
			if body_width < 10 {
				body_width = 10
			}
			if line.md_width != body_width || line.md_lines.len == 0 {
				line.md_lines = render.render_markdown(line.text, body_width)
				line.md_width = body_width
				app.transcript[idx] = line
			}
			for i, md_line in line.md_lines {
				mut rl := RenderLine{
					kind:     line.kind
					line_idx: idx
					runs:     md_line.runs
				}
				if i == 0 {
					rl.text = '● '
				} else {
					rl.text = '  '
				}
				out << rl
			}
		} else if line.kind == .reasoning {
			body_width := if width - 2 < 1 { 1 } else { width - 2 }
			wrapped := wrap_text(line.text.replace('\t', '    '), body_width)
			mut start := 0
			if wrapped.len > reasoning_tail_lines {
				start = wrapped.len - reasoning_tail_lines
			}
			for i in start .. wrapped.len {
				prefix := if i == start && start > 0 { '│ … ' } else { '│ ' }
				out << RenderLine{
					kind:     .reasoning
					line_idx: idx
					text:     prefix + wrapped[i]
				}
			}
		} else if line.kind == .tool_output {
			// Tool output is hidden unless its matching header is expanded.
			header_expanded := expanded_tools[line.tool_call_id] or { false }
			if !header_expanded {
				continue
			}
			body_width := if width - 2 < 1 { 1 } else { width - 2 }
			wrapped := wrap_text(line.text.replace('\t', '    '), body_width)
			if wrapped.len <= expanded_tool_output_cap {
				for part in wrapped {
					out << RenderLine{
						kind:         .tool_output
						line_idx:     idx
						batch_gutter: grouped_tools[line.tool_call_id] or { false }
						text:         '  ' + part
					}
				}
			} else {
				for i in 0 .. expanded_tool_output_cap {
					out << RenderLine{
						kind:         .tool_output
						line_idx:     idx
						batch_gutter: grouped_tools[line.tool_call_id] or { false }
						text:         '  ' + wrapped[i]
					}
				}
				omitted := wrapped.len - expanded_tool_output_cap
				out << RenderLine{
					kind:         .tool_output
					line_idx:     idx
					batch_gutter: grouped_tools[line.tool_call_id] or { false }
					text:         '  … ${omitted} lines truncated (cap)'
				}
			}
		} else {
			prefix := match line.kind {
				.user { '› ' }
				.assistant { '● ' }
				.shell { '' }
				.shell_output { '  ' }
				.thinking {
					if idx == app.think_line {
						spinner_frames[app.spinner % spinner_frames.len] + ' '
					} else {
						'◦ '
					}
				}
				.reasoning { '│ ' }
				.tool { '${tool_status_icon(line.tool_status)} ' }
				.tool_output { '  ' }
				.error { '! ' }
				.info { '· ' }
			}

			body := prefix + line.text.replace('\t', '    ')
			wrapped := wrap_text(body, width)
			for i, part in wrapped {
				text := if i == 0 { part } else { '  ' + part }
				out << RenderLine{
					kind:         line.kind
					line_idx:     idx
					batch_gutter: line.kind == .tool && line.tool_group_id > 0
					text:         text
				}
			}
		}
	}
	return out
}

fn wrap_text(text string, width int) []string {
	if width < 1 {
		return [text]
	}
	mut out := []string{}
	for raw in text.split('\n') {
		if raw.len == 0 {
			out << ''
			continue
		}
		mut line := []rune{}
		for r in raw.runes() {
			if line.len >= width {
				out << line.string()
				line = []rune{}
			}
			line << r
		}
		if line.len > 0 {
			out << line.string()
		}
	}
	return out
}

fn md_style_color(style render.MdStyle) bobatea.Color {
	return match style {
		.heading, .strong { bobatea.Color{ r: 255, g: 255, b: 255 } }
		.emphasis { bobatea.Color{ r: 200, g: 200, b: 200 } }
		.code { bobatea.Color{ r: 230, g: 200, b: 100 } }
		.link { bobatea.Color{ r: 100, g: 180, b: 255 } }
		.struck, .dim { bobatea.Color{ r: 130, g: 130, b: 130 } }
		.plain { bobatea.Color{ r: 230, g: 230, b: 230 } }
	}
}

fn md_style_has_underline(style render.MdStyle) bool {
	return style == .link
}

fn md_style_has_strikethrough(style render.MdStyle) bool {
	return style == .struck
}

fn color_for(kind LineKind) bobatea.Color {
	return match kind {
		.user {
			bobatea.Color{
				r: 120
				g: 200
				b: 255
			}
		}
		.assistant {
			bobatea.Color{
				r: 230
				g: 230
				b: 230
			}
		}
		.thinking {
			bobatea.Color{
				r: 150
				g: 150
				b: 150
			}
		}
		.reasoning {
			bobatea.Color{
				r: 110
				g: 110
				b: 110
			}
		}
		.tool {
			bobatea.Color{
				r: 170
				g: 170
				b: 120
			}
		}
		.tool_output {
			bobatea.Color{
				r: 130
				g: 130
				b: 130
			}
		}
		.shell {
			bobatea.Color{
				r: 190
				g: 220
				b: 140
			}
		}
		.shell_output {
			bobatea.Color{
				r: 150
				g: 150
				b: 150
			}
		}
		.error {
			bobatea.Color{
				r: 255
				g: 110
				b: 110
			}
		}
		.info {
			bobatea.Color{
				r: 150
				g: 150
				b: 150
			}
		}
	}
}
