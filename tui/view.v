module main

import bobatea
import render
import time
import tui.state

fn col(r u8, g u8, b u8) bobatea.Color {
	return bobatea.Color{ r: r, g: g, b: b }
}

fn c_dim() bobatea.Color {
	return col(0x94, 0x94, 0x94)
}

fn c_text() bobatea.Color {
	return col(0xe5, 0xe5, 0xe5)
}

fn c_accent() bobatea.Color {
	return col(0x62, 0x9c, 0x7d)
}

fn c_warn() bobatea.Color {
	return col(0xe4, 0x9a, 0x44)
}

fn c_err() bobatea.Color {
	return col(0xdf, 0x64, 0x64)
}

struct Seg {
	text  string
	color bobatea.Color
}

struct DispLine {
	segs []Seg
}

fn seg_width(s string) int {
	return render.text_width(s)
}

fn clip(s string, max_w int) string {
	if max_w <= 0 {
		return ''
	}
	if seg_width(s) <= max_w {
		return s
	}
	mut w := 0
	mut out := ''
	for r in s.runes() {
		rw := seg_width('${r}')
		if w + rw > max_w - 1 {
			break
		}
		w += rw
		out += '${r}'
	}
	if out.len > 0 {
		out += '…'
	}
	return out
}

// wrap_text greedy-wraps on word boundaries using display width.
fn wrap_text(text string, width int) []string {
	if width <= 0 {
		return ['']
	}
	mut lines := []string{}
	for raw_line in text.split('\n') {
		if raw_line.trim_space() == '' {
			lines << ''
			continue
		}
		mut cur := ''
		for word in raw_line.split(' ') {
			if word == '' {
				continue
			}
			if cur == '' {
				cur = word
			} else if seg_width(cur) + 1 + seg_width(word) <= width {
				cur += ' ' + word
			} else {
				lines << cur
				cur = word
			}
			// Hard-clip overlong words.
			for seg_width(cur) > width {
				lines << clip(cur[..cur.len / 2 + 1], width)
				cur = cur[cur.len / 2 + 1..]
			}
		}
		lines << cur
	}
	if lines.len == 0 {
		return ['']
	}
	return lines
}

fn md_style_color(style render.MdStyle) bobatea.Color {
	return match style {
		.heading { c_accent() }
		.code { c_warn() }
		.link { c_accent() }
		else { c_text() }
	}
}

fn (mut app App) chat_lines(width int) []DispLine {
	mut out := []DispLine{}
	blocks := app.st.blocks_for(app.st.active)
	for b in blocks {
		match b.kind {
			.user {
				for line in wrap_text(b.text, width - 2) {
					out << DispLine{ segs: [Seg{ text: '› ${line}', color: c_accent() }] }
				}
				out << DispLine{ segs: [Seg{ text: '', color: c_text() }] }
			}
			.assistant {
				for md_line in render.render_markdown(b.text, width) {
					mut segs := []Seg{}
					for run in md_line.runs {
						segs << Seg{ text: run.text, color: md_style_color(run.style) }
					}
					if segs.len == 0 {
						segs << Seg{ text: '', color: c_text() }
					}
					out << DispLine{ segs: segs }
				}
				out << DispLine{ segs: [Seg{ text: '', color: c_text() }] }
			}
			.tool {
				first := b.text.split('\n')[0]
				extra := if b.text.contains('\n') { ' …' } else { '' }
				for line in wrap_text('⚙ ${first}${extra}', width) {
					out << DispLine{ segs: [Seg{ text: line, color: c_dim() }] }
				}
			}
			.note {
				for line in wrap_text(b.text, width) {
					out << DispLine{ segs: [Seg{ text: line, color: c_warn() }] }
				}
			}
		}
	}
	// Live streaming buffer: raw until the run completes.
	streaming := app.st.stream_for(app.st.active)
	if streaming != '' {
		for line in wrap_text(streaming, width) {
			out << DispLine{ segs: [Seg{ text: line, color: c_text() }] }
		}
	}
	// Transient failure/local-feedback notes (sanitized one-liners).
	for note in app.notes {
		for line in wrap_text('⚠ ${note}', width) {
			out << DispLine{ segs: [Seg{ text: line, color: c_warn() }] }
		}
	}
	return out
}

fn fmt_ms(ms i64) string {
	if ms <= 0 {
		return '-'
	}
	return time.unix(ms / 1000).str()
}

const palette_label_width = 14

fn pad_right(text string, width int) string {
	w := seg_width(text)
	if w >= width {
		return text
	}
	return text + ' '.repeat(width - w)
}

// footer_reserve is the number of rows reserved directly above the input
// separator: the status row (when shown) plus the two approval-banner rows
// (chat view with a parked approval). The body height and the palette panel
// bottom are both derived from it so neither overwrites the footer rows.
fn (app &App) footer_reserve() int {
	mut rows := 0
	if app.status != '' {
		rows++
	}
	if app.view == .chat {
		pending_run, _ := app.st.pending_approval_for(app.st.active)
		if pending_run != '' {
			rows += 2
		}
	}
	return rows
}

// draw_palette paints the active bottom palette (command mode or resume
// mode) just above the footer rows, over the transcript's bottom rows. The
// panel bottom is computed from footer_reserve so it never overwrites the
// status row or the approval banner.
fn (mut app App) draw_palette(mut ctx bobatea.Context, width int, input_y int) {
	if !app.palette_open() {
		return
	}
	end_y := input_y - app.footer_reserve()
	body_top := 2
	avail := end_y - body_top
	if avail < 1 {
		return
	}
	body_width := width - 1
	if body_width < 1 {
		return
	}
	if app.resume_open {
		app.draw_resume_palette(mut ctx, body_width, end_y, avail)
		return
	}
	app.draw_command_palette(mut ctx, body_width, end_y, avail)
}

fn (mut app App) draw_command_palette(mut ctx bobatea.Context, body_width int, end_y int, avail int) {
	matches := app.command_matches()
	mut content_rows := matches.len
	if matches.len == 0 {
		content_rows = 1
	} else if content_rows > palette_max_rows {
		content_rows = palette_max_rows
	}
	if content_rows > avail {
		content_rows = avail
	}
	top := end_y - content_rows
	if matches.len == 0 {
		ctx.set_color(c_dim())
		ctx.draw_text(0, top, 'no matching commands')
		ctx.reset_color()
		return
	}
	mut selected := app.palette_sel
	if selected < 0 {
		selected = 0
	}
	if selected >= matches.len {
		selected = matches.len - 1
	}
	mut start := 0
	if selected >= content_rows {
		start = selected - content_rows + 1
	}
	for i in 0 .. content_rows {
		idx := start + i
		if idx >= matches.len {
			break
		}
		y := top + i
		cmd := matches[idx]
		label := pad_right('/${cmd.name}', palette_label_width)
		text := clip('${label}${cmd.summary}', body_width)
		if idx == selected {
			bobatea.paint_text_on_background(mut ctx, 0, y, c_text(), col(0x1e, 0x1e, 0x1e),
				pad_right(text, body_width))
			ctx.reset_bg_color()
			ctx.reset_color()
		} else {
			ctx.set_color(c_dim())
			ctx.draw_text(0, y, text)
			ctx.reset_color()
		}
	}
}

fn (mut app App) draw_resume_palette(mut ctx bobatea.Context, body_width int, end_y int, avail int) {
	list := app.resume_list()
	scoped_total := app.st.conversations_for_cwd(app.cwd, app.palette_all).len
	chrome := 2 // title row + footer hint row
	mut content_rows := if list.len == 0 { 1 } else { list.len }
	if content_rows > palette_max_rows {
		content_rows = palette_max_rows
	}
	if content_rows > avail - chrome {
		content_rows = avail - chrome
	}
	if content_rows < 1 {
		return
	}
	panel_h := content_rows + chrome
	top := end_y - panel_h
	title := if app.palette_all {
		'resume — all conversations (tab: this directory) · ${list.len}/${scoped_total}'
	} else {
		'resume — ${app.cwd} (tab: all) · ${list.len}/${scoped_total}'
	}
	ctx.set_color(c_text())
	ctx.draw_text(0, top, clip(one_line(title), body_width))
	ctx.reset_color()
	if list.len == 0 {
		ctx.set_color(c_dim())
		ctx.draw_text(0, top + 1, clip('no matching conversations', body_width))
		ctx.reset_color()
	} else {
		mut selected := app.palette_sel
		if selected < 0 {
			selected = 0
		}
		if selected >= list.len {
			selected = list.len - 1
		}
		mut start := 0
		if selected >= start + content_rows {
			start = selected - content_rows + 1
		}
		for i in start .. list.len {
			row := top + 1 + (i - start)
			if row >= top + 1 + content_rows {
				break
			}
			c := list[i]
			sel := if i == selected { '▸' } else { ' ' }
			mark := if c.id == app.st.active { '›' } else { ' ' }
			mut label := c.title
			if label == '' {
				label = c.id
			}
			text := clip(one_line('${sel}${mark} ${label}   ${c.cwd}   ${fmt_ms(c.created_at)}'), body_width)
			if i == selected {
				bobatea.paint_text_on_background(mut ctx, 0, row, c_text(), col(0x1e, 0x1e, 0x1e),
					pad_right(text, body_width))
				ctx.reset_bg_color()
				ctx.reset_color()
			} else {
				ctx.set_color(c_dim())
				ctx.draw_text(0, row, text)
				ctx.reset_color()
			}
		}
	}
	footer := if app.palette_all {
		'enter open · tab: this directory · esc cancel'
	} else {
		'enter open · tab: all directories · esc cancel'
	}
	ctx.set_color(c_dim())
	ctx.draw_text(0, top + panel_h - 1, clip(footer, body_width))
	ctx.reset_color()
}

fn (mut app App) view(mut ctx bobatea.Context) {
	width := ctx.window_width()
	height := ctx.window_height()
	app.win_width = width
	app.win_height = height
	if width < 20 || height < 8 {
		return
	}
	main_x := 0
	main_w := width - 1
	if main_w < 10 {
		return
	}
	input_y := height - 2

	// Header: status dot + name only (details live in /doctor).
	dot_color := if app.st.connected { c_accent() } else { c_err() }
	ctx.set_color(dot_color)
	ctx.draw_text(0, 0, '●')
	ctx.reset_color()
	ctx.set_color(c_text())
	ctx.draw_text(2, 0, 'vale')
	ctx.reset_color()
	ctx.set_color(c_dim())
	ctx.draw_text(0, 1, '─'.repeat(width))
	ctx.reset_color()

	// Main pane. Reserve the footer rows above the separator (status row
	// and/or approval banner) so the transcript never draws underneath them.
	body_top := 2
	mut body_h := input_y - app.footer_reserve() - body_top
	if body_h < 1 {
		body_h = 1
	}
	if app.view == .chat {
		lines := app.chat_lines(main_w)
		app.last_lines = lines.len
		app.last_body_h = body_h
		mut offset := app.scroll
		if app.follow {
			offset = 0
		}
		// Defensive clamp (resizes, conversation switches): never scroll
		// past the point where the first line sits at the pane top.
		mut max_offset := lines.len - body_h
		if max_offset < 0 {
			max_offset = 0
		}
		if offset > max_offset {
			offset = max_offset
		}
		mut end := lines.len - offset
		if end < 0 {
			end = 0
		}
		mut start_line := end - body_h
		if start_line < 0 {
			start_line = 0
		}
		mut y := body_top
		for i in start_line .. end {
			line := lines[i]
			mut x := main_x
			for seg in line.segs {
				if seg.text != '' {
					ctx.set_color(seg.color)
					ctx.draw_text(x, y, seg.text)
					ctx.reset_color()
				}
				x += seg_width(seg.text)
				if x >= width {
					break
				}
			}
			y++
			if y >= body_top + body_h {
				break
			}
		}
		if lines.len == 0 && app.st.active == '' && !app.palette_open() {
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, body_top, 'new message — type and press enter, or /resume to continue')
			ctx.reset_color()
		}
		// Scrollbar: track on the last column, thumb sized/positioned by the
		// visible window. Drawn after the lines so it cleanly overwrites the
		// final column instead of reflowing text.
		if lines.len > body_h {
			bar_x := width - 1
			ctx.set_color(c_dim())
			for ry in body_top .. body_top + body_h {
				ctx.draw_text(bar_x, ry, '│')
			}
			ctx.reset_color()
			mut thumb_len := body_h * body_h / lines.len
			if thumb_len < 1 {
				thumb_len = 1
			}
			max_start := lines.len - body_h
			mut thumb_top := body_top + body_h - thumb_len
			if max_start > 0 {
				ratio := f64(start_line) / f64(max_start)
				thumb_top = body_top + int(ratio * f64(body_h - thumb_len))
			}
			ctx.set_color(c_accent())
			for ry in thumb_top .. thumb_top + thumb_len {
				ctx.draw_text(bar_x, ry, '█')
			}
			ctx.reset_color()
		}
		// Inline approval banner.
		approval_run, approval_pending := app.st.pending_approval_for(app.st.active)
		if approval_run != '' {
			pending := approval_pending
			ctx.set_color(c_warn())
			ctx.draw_text(main_x, input_y - 1, clip(one_line('⚠ approval needed: ${pending}'), main_w))
			ctx.reset_color()
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, input_y - 2, '[y] approve   [n] reject')
			ctx.reset_color()
		}
	} else if app.view == .schedules {
		mut y := body_top
		ctx.set_color(c_text())
		ctx.draw_text(main_x, y, 'schedules (read-only; manage via chat or API)')
		ctx.reset_color()
		y++
		if app.st.schedules.len == 0 {
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, y, '(none)')
			ctx.reset_color()
		}
		for sch in app.st.schedules {
			if y >= body_top + body_h {
				break
			}
			next_str := fmt_ms(sch.next_fire)
			ctx.set_color(c_text())
			ctx.draw_text(main_x, y, clip(one_line('${sch.name}  `${sch.cron}`  next: ${next_str}'), main_w))
			ctx.reset_color()
			y++
			if y >= body_top + body_h {
				break
			}
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, y, clip(one_line('  ${sch.prompt}'), main_w))
			ctx.reset_color()
			y++
		}
	} else if app.view == .facts {
		mut y := body_top
		ctx.set_color(c_text())
		ctx.draw_text(main_x, y, 'facts (read-only; manage via chat or API)')
		ctx.reset_color()
		y++
		if app.st.facts.len == 0 {
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, y, '(none)')
			ctx.reset_color()
		}
		for f in app.st.facts {
			if y >= body_top + body_h {
				break
			}
			ctx.set_color(c_text())
			ctx.draw_text(main_x, y, clip(one_line('${f.key} = ${f.value}'), main_w))
			ctx.reset_color()
			y++
		}
	} else if app.view == .doctor {
		mut y := body_top
		ctx.set_color(c_text())
		ctx.draw_text(main_x, y, 'doctor')
		ctx.reset_color()
		y++
		if app.doctor_lines.len == 0 {
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, y, 'checking…')
			ctx.reset_color()
		}
		for line in app.doctor_lines {
			line_color := if line.starts_with('✗') {
				c_err()
			} else if line.starts_with('·') {
				c_dim()
			} else {
				c_text()
			}
			// Wrap long lines (raw error detail) instead of clipping them.
			mut done := false
			for wl in wrap_text(one_line(line), main_w) {
				if done || y >= body_top + body_h {
					done = true
					break
				}
				ctx.set_color(line_color)
				ctx.draw_text(main_x, y, wl)
				ctx.reset_color()
				y++
			}
			if done {
				break
			}
		}
	} else {
		mut y := body_top
		ctx.set_color(c_text())
		ctx.draw_text(main_x, y, 'commands')
		ctx.reset_color()
		y++
		for line in [
			'/new        start a fresh conversation',
			'/resume     continue a conversation (type to search, tab = all directories)',
			'/doctor     check daemon, database, and provider',
			'/schedules  list scheduled jobs (read-only)',
			'/facts      list remembered facts (read-only)',
			'/help       this list',
			'/quit       exit',
			'',
			'/           command palette: type to filter, arrows select, tab completes, enter runs',
			'esc         close palette (or back to chat)',
			'y / n       answer a pending approval (empty input)',
			'pgup/pgdn   scroll (wheel too; wheel/pgup/pgdn move the palette selection while open)',
		] {
			if y >= body_top + body_h {
				break
			}
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, y, clip(line, main_w))
			ctx.reset_color()
			y++
		}
	}
	_ = state.BlockKind.user

	// Status row: connectivity (offline/reconnected) or a local request
	// failure with no conversation to annotate. It is the topmost footer
	// row, above the approval banner when one is pending.
	if app.status != '' {
		row := input_y - app.footer_reserve()
		status_color := if app.status_kind == .reconnected { c_accent() } else { c_err() }
		ctx.set_color(status_color)
		ctx.draw_text(main_x, row, clip(one_line(app.status), main_w))
		ctx.reset_color()
	}

	// Bottom palette (command mode derived from input; resume mode while open).
	app.draw_palette(mut ctx, width, input_y)

	// Input.
	ctx.set_color(c_dim())
	ctx.draw_text(0, input_y, '─'.repeat(width))
	ctx.reset_color()
	if app.view == .chat {
		ctx.set_color(c_accent())
		ctx.draw_text(main_x, input_y + 1, '>')
		ctx.reset_color()
		input_text := app.input.string()
		ctx.set_color(c_text())
		ctx.draw_text(main_x + 2, input_y + 1, clip(input_text, width - main_x - 3))
		ctx.reset_color()
		ctx.show_cursor()
		cursor_x := main_x + 2 + seg_width(app.input[..app.cursor].string())
		ctx.set_cursor_position(cursor_x, input_y + 1)
	} else {
		ctx.hide_cursor()
	}
}
