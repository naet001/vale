module main

import x.markdown
import bobatea

const md_max_nesting = 32

enum MdStyle {
	plain
	dim
	heading
	strong
	emphasis
	code
	link
	struck
}

struct MdRun {
mut:
	text  string
	style MdStyle
}

struct MdLine {
mut:
	runs []MdRun
}

struct MarkdownRenderer {
mut:
	opts    markdown.Options
	ref_map map[string]markdown.LinkRef
	width   int
	depth   int
	runs    []MdRun
	lines   []MdLine
}

fn new_markdown_renderer(width int) MarkdownRenderer {
	mut md := markdown.Markdown.new(markdown.Options{
		extensions: markdown.gfm()
	})
	return MarkdownRenderer{
		opts:    md.opts
		ref_map: md.ref_map
		width:   if width < 1 { 1 } else { width }
	}
}

fn render_markdown(src string, width int) []MdLine {
	mut renderer := new_markdown_renderer(width)
	mut md := markdown.Markdown.new(renderer.opts)
	doc := md.parse(src)
	renderer.ref_map = md.ref_map
	renderer.render_node(doc)
	renderer.flush_line()
	return renderer.lines
}

fn (mut r MarkdownRenderer) render_node(node &markdown.Node) {
	if r.depth >= md_max_nesting {
		r.add_text(node.text_content(), .plain)
		return
	}
	r.depth++
	defer { r.depth-- }
	match node.kind {
		.document { r.render_children(node) }
		.heading {
			r.render_inline_text(node.literal, .heading)
			r.flush_line()
			r.blank_line()
		}
		.paragraph {
			r.render_inline_text(node.literal, .plain)
			r.flush_line()
			r.blank_line()
		}
		.blockquote { r.render_blockquote(node) }
		.list { r.render_list(node) }
		.list_item { r.render_list_item(node, false, 1) }
		.code_block, .fenced_code { r.render_code_block(node.literal) }
		.thematic_break {
			r.flush_line()
			r.lines << MdLine{ runs: [MdRun{ text: '─'.repeat(r.width), style: .dim }] }
			r.blank_line()
		}
		.html_block { r.render_literal_lines(node.literal) }
		.table { r.render_table(node) }
		.table_head, .table_body, .table_row { r.render_children(node) }
		.table_cell { r.render_inline_text(node.literal, .plain) }
		.text { r.add_text(node.literal, .plain) }
		.emphasis { r.render_inline_children(node, .emphasis) }
		.strong { r.render_inline_children(node, .strong) }
		.code_span { r.add_hard_text('`' + node.literal + '`', .code) }
		.link { r.render_link(node) }
		.image { r.render_image(node) }
		.autolink { r.add_text(node.literal, .link) }
		.raw_html { r.add_text(node.literal, .plain) }
		.hard_break { r.flush_line() }
		.soft_break { r.add_text(' ', .plain) }
		.strikethrough { r.render_inline_children(node, .struck) }
		.task_checkbox { r.add_text(if node.checked { '☑' } else { '☐' }, .plain) }
		.link_ref_def, .footnote_def {}
		else {}
	}
}

fn (mut r MarkdownRenderer) render_children(node &markdown.Node) {
	for child in node.children {
		r.render_node(child)
	}
}

fn (mut r MarkdownRenderer) render_inline_text(src string, style MdStyle) {
	for node in markdown.parse_inline(src, r.opts, r.ref_map) {
		r.render_inline_node(node, style)
	}
}

fn (mut r MarkdownRenderer) render_inline_node(node &markdown.Node, inherited MdStyle) {
	if r.depth >= md_max_nesting {
		r.add_text(node.text_content(), inherited)
		return
	}
	r.depth++
	defer { r.depth-- }
	match node.kind {
		.text { r.add_text(node.literal, inherited) }
		.emphasis { r.render_inline_children(node, .emphasis) }
		.strong { r.render_inline_children(node, .strong) }
		.code_span { r.add_hard_text('`' + node.literal + '`', .code) }
		.link { r.render_link(node) }
		.image { r.render_image(node) }
		.autolink { r.add_text(node.literal, .link) }
		.raw_html { r.add_text(node.literal, inherited) }
		.hard_break { r.flush_line() }
		.soft_break { r.add_text(' ', inherited) }
		.strikethrough { r.render_inline_children(node, .struck) }
		.task_checkbox { r.add_text(if node.checked { '☑' } else { '☐' }, inherited) }
		else { r.render_inline_children(node, inherited) }
	}
}

fn (mut r MarkdownRenderer) render_inline_children(node &markdown.Node, style MdStyle) {
	for child in node.children {
		r.render_inline_node(child, style)
	}
}

fn (mut r MarkdownRenderer) add_text(text string, style MdStyle) {
	if text == '' {
		return
	}
	mut word := []rune{}
	for ch in text.runes() {
		if ch == ` ` || ch == `\t` || ch == `\n` {
			if word.len > 0 {
				r.add_word(word.string(), style)
				word = []rune{}
			}
			if ch == `\n` {
				r.flush_line()
			} else if r.line_width() > 0 && r.line_width() < r.width {
				r.runs << MdRun{ text: ' ', style: style }
			}
		} else {
			word << ch
		}
	}
	if word.len > 0 {
		r.add_word(word.string(), style)
	}
}

fn (mut r MarkdownRenderer) add_word(word string, style MdStyle) {
	word_len := word.runes().len
	if r.line_width() > 0 && r.line_width() + word_len > r.width {
		r.flush_line()
	}
	mut current := []rune{}
	for ch in word.runes() {
		if r.line_width() + current.len >= r.width {
			r.runs << MdRun{ text: current.string(), style: style }
			r.flush_line()
			current = []rune{}
		}
		current << ch
	}
	if current.len > 0 {
		r.runs << MdRun{ text: current.string(), style: style }
	}
}

fn (mut r MarkdownRenderer) add_hard_text(text string, style MdStyle) {
	mut current := []rune{}
	for ch in text.runes() {
		if ch == `\n` {
			if current.len > 0 {
				r.runs << MdRun{ text: current.string(), style: style }
				current = []rune{}
			}
			r.flush_line()
			continue
		}
		if r.line_width() + current.len >= r.width {
			r.runs << MdRun{ text: current.string(), style: style }
			r.flush_line()
			current = []rune{}
		}
		current << ch
	}
	if current.len > 0 {
		r.runs << MdRun{ text: current.string(), style: style }
	}
}

fn (r MarkdownRenderer) line_width() int {
	mut width := 0
	for run in r.runs {
		width += run.text.runes().len
	}
	return width
}

fn (mut r MarkdownRenderer) flush_line() {
	if r.runs.len == 0 {
		return
	}
	mut merged := []MdRun{}
	for run in r.runs {
		if merged.len > 0 && merged[merged.len - 1].style == run.style {
			merged[merged.len - 1].text += run.text
		} else {
			merged << run
		}
	}
	r.lines << MdLine{ runs: merged }
	r.runs = []
}

fn (mut r MarkdownRenderer) blank_line() {
	if r.lines.len == 0 || r.lines[r.lines.len - 1].runs.len > 0 {
		r.lines << MdLine{}
	}
}

fn (mut r MarkdownRenderer) render_blockquote(node &markdown.Node) {
	r.flush_line()
	mut inner := new_markdown_renderer(r.width - 2)
	inner.opts = r.opts
	inner.ref_map = r.ref_map
	for child in node.children {
		inner.render_node(child)
	}
	inner.flush_line()
	for line in inner.lines {
		mut runs := []MdRun{}
		runs << MdRun{ text: '> ', style: .dim }
		runs << line.runs
		r.lines << MdLine{ runs: runs }
	}
	r.blank_line()
}

fn (mut r MarkdownRenderer) render_list(node &markdown.Node) {
	r.flush_line()
	for index, item in node.children {
		number := node.list_start + index
		r.render_list_item(item, node.is_ordered, number)
	}
	r.blank_line()
}

fn (mut r MarkdownRenderer) render_list_item(node &markdown.Node, ordered bool, number int) {
	marker := if ordered { '${number}. ' } else { '- ' }
	is_task := node.children.len > 0 && node.children[0].kind == .task_checkbox
	checkbox := if is_task {
		if node.children[0].checked { '☑ ' } else { '☐ ' }
	} else {
		''
	}
	prefix := marker + checkbox
	indent := prefix.runes().len
	mut inner := new_markdown_renderer(r.width - indent)
	inner.opts = r.opts
	inner.ref_map = r.ref_map
	start := if is_task { 1 } else { 0 }
	for index in start .. node.children.len {
		inner.render_node(node.children[index])
	}
	inner.flush_line()
	mut saw_line := false
	for line in inner.lines {
		mut runs := []MdRun{}
		runs << MdRun{ text: if !saw_line { prefix } else { ' '.repeat(indent) }, style: .plain }
		runs << line.runs
		r.lines << MdLine{ runs: runs }
		saw_line = true
	}
	if !saw_line {
		r.lines << MdLine{ runs: [MdRun{ text: prefix, style: .plain }] }
	}
}

fn (mut r MarkdownRenderer) render_code_block(text string) {
	r.flush_line()
	mut raw_lines := text.split('\n')
	if raw_lines.len > 0 && raw_lines[raw_lines.len - 1] == '' {
		raw_lines.delete(raw_lines.len - 1)
	}
	for raw in raw_lines {
		if raw == '' {
			r.lines << MdLine{ runs: [MdRun{ text: '', style: .code }] }
			continue
		}
		mut remaining := raw
		mut chunk := []rune{}
		for ch in remaining.runes() {
			if chunk.len >= r.width {
				r.lines << MdLine{ runs: [MdRun{ text: chunk.string(), style: .code }] }
				chunk = []rune{}
			}
			chunk << ch
		}
		if chunk.len > 0 {
			r.lines << MdLine{ runs: [MdRun{ text: chunk.string(), style: .code }] }
		}
	}
	r.blank_line()
}

fn (mut r MarkdownRenderer) render_literal_lines(text string) {
	r.flush_line()
	for raw in text.split('\n') {
		r.lines << MdLine{ runs: [MdRun{ text: raw, style: .plain }] }
	}
}

fn (mut r MarkdownRenderer) render_table(node &markdown.Node) {
	r.flush_line()
	mut header := [][]string{}
	mut body := [][]string{}
	mut alignments := []markdown.Alignment{}
	for section in node.children {
		if section.kind == .table_head {
			for row in section.children {
				mut cells := []string{}
				for cell in row.children {
					cells << cell.literal
					alignments << cell.align
				}
				header << cells
			}
		} else if section.kind == .table_body {
			for row in section.children {
				mut cells := []string{}
				for cell in row.children {
					cells << cell.literal
				}
				body << cells
			}
		}
	}
	if header.len == 0 || header[0].len == 0 {
		return
	}
	cols := header[0].len
	mut widths := []int{len: cols, init: 1}
	for c in 0 .. cols {
		for row in header {
			if c < row.len && row[c].runes().len > widths[c] { widths[c] = row[c].runes().len }
		}
		for row in body {
			if c < row.len && row[c].runes().len > widths[c] { widths[c] = row[c].runes().len }
		}
	}
	joiner := if cols < 2 || r.width >= cols * 4 { ' | ' } else { '|' }
	joiner_width := joiner.runes().len * (cols - 1)
	available := md_int_max(cols, r.width - joiner_width)
	for {
		mut total := 0
		for width in widths { total += width }
		if total <= available { break }
		mut shrunk := false
		for c in 0 .. cols {
			if widths[c] > 1 {
				widths[c]--
				shrunk = true
				if total - 1 <= available { break }
			}
		}
		if !shrunk { break }
	}
	mut rows := []MdLine{}
	for row in header {
		for rendered in r.render_table_row(row, widths, alignments, false, joiner) {
			rows << rendered
		}
	}
	mut divider := []MdRun{}
	for c in 0 .. cols {
		align := alignments[c]
		mut cell := '-'.repeat(widths[c])
		if align == markdown.Alignment.left || align == markdown.Alignment.center {
			cell = ':' + '-'.repeat(md_int_max(0, widths[c] - 1))
		}
		if align == markdown.Alignment.right || align == markdown.Alignment.center {
			if widths[c] > 1 { cell = cell[..cell.len - 1] + ':' } else { cell = ':' }
		}
		divider << MdRun{ text: cell, style: .dim }
		if c < cols - 1 { divider << MdRun{ text: joiner, style: .dim } }
	}
	rows << MdLine{ runs: divider }
	for row in body {
		for rendered in r.render_table_row(row, widths, alignments, true, joiner) {
			rows << rendered
		}
	}
	for row in rows { r.lines << row }
	r.blank_line()
}

fn (mut r MarkdownRenderer) render_table_row(cells []string, widths []int, alignments []markdown.Alignment, body bool, joiner string) []MdLine {
	mut cell_lines := [][]MdLine{}
	mut max_lines := 1
	for c in 0 .. widths.len {
		text := if c < cells.len { cells[c] } else { '' }
		mut cell_renderer := new_markdown_renderer(widths[c])
		cell_renderer.opts = r.opts
		cell_renderer.ref_map = r.ref_map
		cell_renderer.render_inline_text(text, if body { .plain } else { .strong })
		cell_renderer.flush_line()
		if cell_renderer.lines.len == 0 {
			cell_renderer.lines << MdLine{}
		}
		cell_lines << cell_renderer.lines
		if cell_renderer.lines.len > max_lines {
			max_lines = cell_renderer.lines.len
		}
	}
	mut output := []MdLine{}
	for line_index in 0 .. max_lines {
		mut runs := []MdRun{}
		for c in 0 .. widths.len {
			if c > 0 {
				runs << MdRun{ text: joiner, style: .dim }
			}
			line := if line_index < cell_lines[c].len {
				cell_lines[c][line_index]
			} else {
				MdLine{}
			}
			mut cell_width := 0
			for run in line.runs {
				cell_width += run.text.runes().len
			}
			align := if c < alignments.len { alignments[c] } else { markdown.Alignment.none_ }
			pad := md_int_max(0, widths[c] - cell_width)
			left_pad := if align == markdown.Alignment.right {
				pad
			} else if align == markdown.Alignment.center {
				pad / 2
			} else {
				0
			}
			right_pad := pad - left_pad
			pad_style := if body { MdStyle.plain } else { MdStyle.strong }
			if left_pad > 0 {
				runs << MdRun{ text: ' '.repeat(left_pad), style: pad_style }
			}
			runs << line.runs
			if right_pad > 0 {
				runs << MdRun{ text: ' '.repeat(right_pad), style: pad_style }
			}
		}
		output << MdLine{ runs: runs }
	}
	return output
}

fn (mut r MarkdownRenderer) render_link(node &markdown.Node) {
	for child in node.children {
		r.render_inline_node(child, .link)
	}
	if node.dest != '' {
		r.add_text(' (${node.dest})', .plain)
	}
}

fn (mut r MarkdownRenderer) render_image(node &markdown.Node) {
	alt := node.text_content().trim_space()
	r.add_text(if alt == '' { '[image]' } else { '[image: ${alt}]' }, .plain)
	if node.dest != '' { r.add_text(' (${node.dest})', .plain) }
}

fn md_int_max(a int, b int) int {
	return if a > b { a } else { b }
}

fn md_style_color(style MdStyle) bobatea.Color {
	return match style {
		.heading, .strong { bobatea.Color{ r: 255, g: 255, b: 255 } }
		.emphasis { bobatea.Color{ r: 200, g: 200, b: 200 } }
		.code { bobatea.Color{ r: 230, g: 200, b: 100 } }
		.link { bobatea.Color{ r: 100, g: 180, b: 255 } }
		.struck, .dim { bobatea.Color{ r: 130, g: 130, b: 130 } }
		.plain { bobatea.Color{ r: 230, g: 230, b: 230 } }
	}
}

fn md_style_has_underline(style MdStyle) bool {
	return style == .link
}

fn md_style_has_strikethrough(style MdStyle) bool {
	return style == .struck
}
