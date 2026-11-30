module main

import bobatea

enum LineKind {
	user
	assistant
	tool
	tool_output
	error
	info
}

struct Line {
	kind LineKind
	text string
}

struct AgentState {
mut:
	agent Agent
}

struct App {
	cfg Config
mut:
	state      &AgentState = unsafe { nil }
	mode       Mode        = .build
	transcript []Line
	input      []rune
	cursor     int
	busy       bool
	scroll     int
}

struct AgentReplyMsg {
	result TurnResult
}

fn copy_app(app App) App {
	return app
}

fn (mut app App) init() bobatea.Cmd {
	return bobatea.no_cmd
}

fn (mut app App) update(msg bobatea.Msg) (bobatea.Model, bobatea.Cmd) {
	mut cmd := bobatea.no_cmd
	if msg is bobatea.KeyMsg {
		cmd = app.handle_key(msg)
	} else if msg is AgentReplyMsg {
		app.handle_reply(msg)
	}
	return copy_app(app), cmd
}

fn (mut app App) handle_key(msg bobatea.KeyMsg) bobatea.Cmd {
	key := msg.string()
	match key {
		'ctrl+c' {
			return bobatea.quit()
		}
		'tab', 'ctrl+i' {
			// Terminals send tab as ctrl+i; bobatea reports it either way.
			app.mode = if app.mode == .plan { .build } else { .plan }
			return bobatea.no_cmd
		}
		'page_up' {
			app.scroll += 10
			return bobatea.no_cmd
		}
		'page_down' {
			if app.scroll >= 10 {
				app.scroll -= 10
			} else {
				app.scroll = 0
			}
			return bobatea.no_cmd
		}
		else {}
	}

	if app.busy {
		return bobatea.no_cmd
	}
	match key {
		'enter' {
			return app.submit()
		}
		'backspace' {
			if app.cursor > 0 {
				app.input.delete(app.cursor - 1)
				app.cursor--
			}
		}
		'delete' {
			if app.cursor < app.input.len {
				app.input.delete(app.cursor)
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
		'escape' {
			app.input = []rune{}
			app.cursor = 0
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
	mut next := []rune{cap: app.input.len + runes.len}
	next << app.input[..app.cursor]
	next << runes
	next << app.input[app.cursor..]
	app.input = next
	app.cursor += runes.len
}

fn (mut app App) submit() bobatea.Cmd {
	text := app.input.string().trim_space()
	if text == '' {
		return bobatea.no_cmd
	}
	app.transcript << Line{
		kind: .user
		text: text
	}
	app.input = []rune{}
	app.cursor = 0
	app.busy = true
	app.scroll = 0
	mut state := app.state
	input := text
	mode := app.mode
	return bobatea.cmd_fn(fn [mut state, input, mode] () bobatea.Msg {
		result := state.agent.run_turn(input, mode)
		return AgentReplyMsg{
			result: result
		}
	})
}

fn (mut app App) handle_reply(msg AgentReplyMsg) {
	app.busy = false
	app.scroll = 0
	for step in msg.result.steps {
		app.transcript << Line{
			kind: .tool
			text: '${step.tool} ${step.args}'
		}
		app.transcript << Line{
			kind: .tool_output
			text: step.result
		}
	}
	if msg.result.error != '' {
		app.transcript << Line{
			kind: .error
			text: msg.result.error
		}
	} else {
		app.transcript << Line{
			kind: .assistant
			text: msg.result.text
		}
	}
}

fn (mut app App) view(mut ctx bobatea.Context) {
	width := ctx.window_width()
	height := ctx.window_height()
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

	mode_color := if app.mode == .plan {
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
	mode_label := if app.mode == .plan { '[PLAN]' } else { '[BUILD]' }
	ctx.set_color(mode_color)
	ctx.draw_text(7, 0, mode_label)
	ctx.reset_color()

	ctx.set_color(bobatea.Color{
		r: 140
		g: 140
		b: 140
	})
	ctx.draw_text(15, 0, 'model: ${app.cfg.model}')
	ctx.reset_color()

	ctx.set_color(bobatea.Color{
		r: 70
		g: 70
		b: 70
	})
	ctx.draw_text(0, 1, '─'.repeat(width))
	ctx.draw_text(0, height - 3, '─'.repeat(width))
	ctx.reset_color()

	visible := height - 5
	lines := app.render_lines(width - 2)
	max_scroll := if lines.len > visible { lines.len - visible } else { 0 }
	mut scroll := max_scroll - app.scroll
	if scroll < 0 {
		scroll = 0
	}
	if scroll > max_scroll {
		scroll = max_scroll
	}
	for i in 0 .. visible {
		idx := scroll + i
		if idx >= lines.len {
			break
		}
		line := lines[idx]
		ctx.set_color(color_for(line.kind))
		ctx.draw_text(1, 2 + i, line.text)
		ctx.reset_color()
	}

	ctx.set_color(bobatea.Color{
		r: 120
		g: 220
		b: 140
	})
	ctx.draw_text(1, height - 2, '>')
	ctx.reset_color()

	input_width := width - 4
	input_end := if app.input.len < input_width { app.input.len } else { input_width }
	input_text := app.input[..input_end].string()
	ctx.draw_text(3, height - 2, input_text)
	ctx.show_cursor()
	cursor_x := 3 + bobatea.visible_len(app.input[..app.cursor].string())
	ctx.set_cursor_position(if cursor_x < width { cursor_x } else { width - 1 }, height - 2)

	ctx.set_color(bobatea.Color{
		r: 110
		g: 110
		b: 110
	})
	status_mode := if app.mode == .plan { 'plan' } else { 'build' }
	status := if app.busy {
		'${status_mode} · working…'
	} else {
		'${status_mode} · enter send · tab mode · pgup/pgdn scroll · ctrl+c quit'
	}
	ctx.draw_text(1, height - 1, status)
	ctx.reset_color()
}

fn (mut app App) clone() bobatea.Model {
	return copy_app(app)
}

struct RenderLine {
	kind LineKind
	text string
}

fn (app App) render_lines(width int) []RenderLine {
	mut out := []RenderLine{}
	for line in app.transcript {
		prefix := match line.kind {
			.user { '› ' }
			.assistant { '● ' }
			.tool { '⚙ ' }
			.tool_output { '  ' }
			.error { '! ' }
			.info { '· ' }
		}

		body := prefix + line.text.replace('\t', '    ')
		wrapped := wrap_text(body, width)
		for i, part in wrapped {
			text := if i == 0 { part } else { '  ' + part }
			out << RenderLine{
				kind: line.kind
				text: text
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
		mut line := []rune{}
		for r in raw.runes() {
			line << r
			if line.len >= width {
				out << line.string()
				line = []rune{}
			}
		}
		out << line.string()
	}
	return out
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
