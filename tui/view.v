module main

import bobatea
import json2
import render
import time
import tui.composer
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

fn c_blue() bobatea.Color {
	return col(0x4a, 0x8b, 0x8b)
}

fn c_g3() bobatea.Color {
	return col(0xb4, 0xb4, 0xb4)
}

struct Seg {
	text      string
	color     bobatea.Color
	underline bool
	strike    bool
}

struct DispLine {
	segs []Seg
mut:
	block_idx int = -1 // source block for mouse click mapping, -1 = none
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
		.strong { c_text() }
		.emphasis { c_g3() }
		.code { c_warn() }
		.link { c_blue() }
		.struck { c_dim() }
		.dim { c_dim() }
		else { c_text() }
	}
}

const tool_summary_limit = 60
const expanded_tool_output_cap = 500

fn tool_label(name string) string {
	if name == '' {
		return 'Tool'
	}
	runes := name.runes()
	if runes.len == 1 {
		return runes[0].str().to_upper()
	}
	return runes[0].str().to_upper() + runes[1..].string()
}

fn tool_summary(name string, args string) string {
	if args.trim_space() == '' {
		return ''
	}
	parsed := json2.decode[map[string]string](args) or { return args }
	return match name {
		'read', 'write', 'edit' { parsed['path'] or { '' } }
		'bash' { parsed['command'] or { '' } }
		'fetch' { parsed['url'] or { '' } }
		'create_schedule' { parsed['name'] or { '' } }
		'remember_fact' { parsed['key'] or { '' } }
		'delete_schedule' { parsed['id'] or { '' } }
		else { args }
	}
}

fn shorten_summary(s string) string {
	clean := s.replace('\r', ' ').replace('\n', ' ').replace('\t', ' ').trim_space()
	runes := clean.runes()
	if runes.len <= tool_summary_limit {
		return clean
	}
	return runes[..tool_summary_limit - 1].string() + '…'
}

fn tool_status_icon(status state.ToolStatus) string {
	return match status {
		.running { '□' }
		.success { '✓' }
		.failure { '✗' }
	}
}

// md_cache_key hashes an assistant block's identity+content+width so
// completed markdown is rendered once, not on every spinner tick.
fn md_cache_key(conv string, idx int, text string, width int) string {
	mut h := u32(2166136261)
	for b in text.bytes() {
		h ^= u32(b)
		h *= 16777619
	}
	return '${conv}:${idx}:${width}:${text.len}:${h:x}'
}

fn (mut app App) md_lines_for(conv string, idx int, text string, width int) []render.MdLine {
	key := md_cache_key(conv, idx, text, width)
	if cached := app.md_cache[key] {
		return cached
	}
	lines := render.render_markdown(text, width)
	if app.md_cache.len > 256 {
		app.md_cache = {}
	}
	app.md_cache[key] = lines
	return lines
}

fn (mut app App) chat_lines(width int) []DispLine {
	mut out := []DispLine{}
	app.row_blocks = []
	blocks := app.st.blocks_for(app.st.active)
	for idx, b in blocks {
		match b.kind {
			.user {
				for li, line in wrap_text(b.text, width - 2) {
					prefix := if li == 0 { '› ' } else { '  ' }
					pcolor := if li == 0 { c_accent() } else { c_dim() }
					out << DispLine{
						segs:      [Seg{ text: prefix, color: pcolor },
							Seg{ text: line, color: c_g3() }]
						block_idx: idx
					}
					app.row_blocks << idx
				}
				out << DispLine{ segs: [Seg{ text: '', color: c_text() }] }
				app.row_blocks << -1
			}
			.assistant {
				body_w := if width - 2 < 10 { 10 } else { width - 2 }
				for li, md_line in app.md_lines_for(app.st.active, idx, b.text, body_w) {
					prefix := if li == 0 { '● ' } else { '  ' }
					mut segs := [Seg{ text: prefix, color: c_text() }]
					for run in md_line.runs {
						segs << Seg{
							text:      run.text
							color:     md_style_color(run.style)
							underline: run.style == .link
							strike:    run.style == .struck
						}
					}
					out << DispLine{ segs: segs, block_idx: idx }
					app.row_blocks << idx
				}
				out << DispLine{ segs: [Seg{ text: '', color: c_text() }] }
				app.row_blocks << -1
			}
			.tool {
				icon := tool_status_icon(b.tool_status)
				marker := if b.text != '' {
					if b.expanded { '▾ ' } else { '▸ ' }
				} else {
					''
				}
				summary := shorten_summary(tool_summary(b.tool_name, b.tool_args))
				mut header := '${icon} ${marker}${tool_label(b.tool_name)}'
				if summary != '' {
					header += ' (${summary})'
				}
				header_color := match b.tool_status {
					.running { c_accent() }
					.success { c_text() }
					.failure { c_err() }
				}
				for line in wrap_text(header, width) {
					out << DispLine{ segs: [Seg{ text: line, color: header_color }], block_idx: idx }
					app.row_blocks << idx
				}
				if b.expanded && b.text != '' {
					wrapped := wrap_text(b.text.replace('\t', '    '), width - 2)
					shown := if wrapped.len > expanded_tool_output_cap {
						expanded_tool_output_cap
					} else {
						wrapped.len
					}
					for wi in 0 .. shown {
						out << DispLine{
							segs:      [Seg{ text: '  ${wrapped[wi]}', color: c_dim() }]
							block_idx: idx
						}
						app.row_blocks << idx
					}
					if wrapped.len > shown {
						out << DispLine{
							segs:      [Seg{ text: '  … ${wrapped.len - shown} lines truncated (cap)', color: c_dim() }]
							block_idx: idx
						}
						app.row_blocks << idx
					}
				}
			}
			.thinking {
				for line in wrap_text('◦ ${b.text}', width) {
					out << DispLine{ segs: [Seg{ text: line, color: c_dim() }], block_idx: idx }
					app.row_blocks << idx
				}
			}
			.note {
				is_fail := b.text.starts_with('run failed')
				prefix := if is_fail { '! ' } else { '· ' }
				ncolor := if is_fail { c_err() } else { c_dim() }
				for li, line in wrap_text(b.text, width - 2) {
					p := if li == 0 { prefix } else { '  ' }
					out << DispLine{
						segs:      [Seg{ text: p, color: ncolor }, Seg{ text: line, color: ncolor }]
						block_idx: idx
					}
					app.row_blocks << idx
				}
			}
		}
	}
	// Live run chrome: a spinner thought header while reasoning/productive
	// activity has produced no text yet, plus the raw streaming buffer
	// (markdown-rendered once the run completes).
	if run := app.st.active_run_for(app.st.active) {
		streaming := app.st.stream_for(app.st.active)
		if run.thinking && streaming == '' {
			label := if run.activity != '' { run.activity } else { 'Thinking…' }
			out << DispLine{ segs: [Seg{ text: '${app.spinner_frame()} ${label}', color: c_dim() }] }
			app.row_blocks << -1
		}
		if streaming != '' {
			for line in wrap_text(streaming, width) {
				out << DispLine{ segs: [Seg{ text: line, color: c_text() }] }
				app.row_blocks << -1
			}
		}
	}
	// Transient failure/local-feedback notes (sanitized one-liners).
	for note in app.notes {
		for line in wrap_text('⚠ ${note}', width) {
			out << DispLine{ segs: [Seg{ text: line, color: c_warn() }] }
			app.row_blocks << -1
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
// separator: the always-visible status row plus the two approval-banner
// rows (chat view with a parked approval). The body height and the
// palette panel bottom are both derived from it so neither overwrites
// the footer rows.
fn (app &App) footer_reserve() int {
	mut rows := 1
	if app.view == .chat {
		pending_run, _ := app.st.pending_approval_for(app.st.active)
		if pending_run != '' {
			rows += 2
		}
	}
	return rows
}

// footer_status is the one-line status row above the separator: offline /
// request failures first, then palette hints, a live run's activity with
// the spinner, scroll state, and finally the idle key hints.
fn (app &App) footer_status() (string, bobatea.Color) {
	if app.status_kind == .offline && app.status != '' {
		return app.status, c_err()
	}
	if app.status_kind == .reconnected && app.status != '' {
		return app.status, c_accent()
	}
	if app.status_kind == .request && app.status != '' {
		return app.status, c_err()
	}
	if app.palette_open() {
		if app.resume_open {
			return 'resume · type to search · tab scope · enter open · esc cancel', c_dim()
		}
		return 'command · ↑/↓ select · tab complete · enter run · esc close', c_dim()
	}
	if app.view == .chat {
		if run := app.st.active_run_for(app.st.active) {
			if run.state == 'awaiting_approval' {
				return 'awaiting approval · y approve · n reject', c_warn()
			}
			frame := app.spinner_frame()
			if run.activity != '' {
				return '${frame} ${run.activity} · ctrl+c cancel', c_dim()
			}
			if run.thinking {
				return '${frame} thinking… · ctrl+c cancel', c_dim()
			}
			return '${frame} working… · ctrl+c cancel', c_dim()
		}
		if !app.follow {
			return '↑ scrolled · pgdn bottom · enter send · ctrl+d quit', c_dim()
		}
	}
	return 'enter send · shift+enter newline · / commands · pgup/pgdn scroll · ctrl+d quit', c_dim()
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
	// Composer geometry: separator_y is the rule above the (possibly
	// multi-row) composer; the status/approval rows sit above it.
	layout := app.input_layout()
	visible_rows, layout_offset := composer.view(layout, app.input_limit())
	input_rows := if visible_rows.len < 1 { 1 } else { visible_rows.len }
	separator_y := height - 1 - input_rows

	// Header: connection dot + name + provider model/effort.
	dot_color := if app.st.connected { c_accent() } else { c_err() }
	ctx.set_color(dot_color)
	ctx.draw_text(0, 0, '●')
	ctx.reset_color()
	ctx.set_color(c_text())
	ctx.draw_text(2, 0, 'vale')
	ctx.reset_color()
	ctx.set_color(c_dim())
	model_label := if app.model == '' { '-' } else { app.model }
	effort_label := if app.effort == '' { '-' } else { app.effort }
	ctx.draw_text(7, 0, clip('model: ${model_label} · effort: ${effort_label}', width - 7))
	ctx.reset_color()
	ctx.draw_text(0, 1, '─'.repeat(width))
	ctx.reset_color()

	// Main pane. Reserve the footer rows above the separator (status row
	// and/or approval banner) so the transcript never draws underneath them.
	body_top := 2
	mut body_h := separator_y - app.footer_reserve() - body_top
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
		app.last_start = start_line
		mut y := body_top
		for i in start_line .. end {
			line := lines[i]
			mut x := main_x
			for seg in line.segs {
				if seg.text != '' {
					ctx.set_color(seg.color)
					if seg.underline {
						ctx.set_style(bobatea.Style.underline)
					}
					if seg.strike {
						ctx.set_style(bobatea.Style.strikethrough)
					}
					ctx.draw_text(x, y, seg.text)
					if seg.underline || seg.strike {
						ctx.clear_style()
					}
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
		// Inline approval banner (prompt directly above the separator,
		// hint above it; the status row sits above both).
		approval_run, approval_pending := app.st.pending_approval_for(app.st.active)
		if approval_run != '' {
			pending := approval_pending
			ctx.set_color(c_warn())
			ctx.draw_text(main_x, separator_y - 1, clip(one_line('⚠ approval needed: ${pending}'), main_w))
			ctx.reset_color()
			ctx.set_color(c_dim())
			ctx.draw_text(main_x, separator_y - 2, '[y] approve   [n] reject')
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
			'/cancel     cancel the active run',
			'/help       this list',
			'/quit       exit',
			'',
			'/           command palette: type to filter, arrows select, tab completes, enter runs',
			'enter       send (while a run streams, queues the text into it as steering)',
			'shift+enter newline in the draft; arrows move the cursor, pgup/pgdn scroll',
			'esc         close palette, back to chat, or clear the draft',
			'y / n       answer a pending approval (empty input)',
			'ctrl+c      clear draft, then cancel the run · ctrl+d quit (empty draft)',
			'tool rows   click a tool header to expand/collapse its output',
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

	// Status row (always reserved): connectivity, palette hints, live
	// run activity, or idle key hints. It is the topmost footer row,
	// above the approval banner when one is pending.
	{
		status_text, status_color := app.footer_status()
		row := separator_y - app.footer_reserve()
		ctx.set_color(status_color)
		ctx.draw_text(main_x, row, clip(one_line(status_text), main_w))
		ctx.reset_color()
	}

	// Bottom palette (command mode derived from input; resume mode while open).
	app.draw_palette(mut ctx, width, separator_y)

	// Composer: separator rule, prompt, and 1..8 wrapped input rows.
	ctx.set_color(c_dim())
	ctx.draw_text(0, separator_y, '─'.repeat(width))
	ctx.reset_color()
	if app.view == .chat {
		ctx.set_color(c_accent())
		ctx.draw_text(main_x, separator_y + 1, '>')
		ctx.reset_color()
		ctx.set_color(c_text())
		for ri, row_text in visible_rows {
			ctx.draw_text(main_x + 2, separator_y + 1 + ri, row_text)
		}
		ctx.reset_color()
		ctx.show_cursor()
		ctx.set_cursor_to_vertical_bar()
		cursor_x := main_x + 2 + layout.cursor_col
		cursor_y := separator_y + 1 + layout.cursor_row - layout_offset
		ctx.set_cursor_position(cursor_x, cursor_y)
	} else {
		ctx.hide_cursor()
	}
}
