module render

import x.markdown

const md_max_nesting = 32

// md_measure_width is effectively unbounded: it renders cell content on one
// line so natural column widths can be measured before any wrapping.
const md_measure_width = 1 << 20

// table_min_col_width is the smallest content width a wide table column may be
// squeezed to. Below it the table falls back to a stacked layout. Columns whose
// content is already narrower keep their natural width, so short header cells
// like "Status" are not forced wider.
const table_min_col_width = 8

pub enum MdStyle {
	plain
	dim
	heading
	strong
	emphasis
	code
	link
	struck
}

pub struct MdRun {
pub mut:
	text  string
	style MdStyle
}

pub struct MdLine {
pub mut:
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

pub fn render_markdown(src string, width int) []MdLine {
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
	word_width := text_width(word)
	if r.line_width() > 0 && r.line_width() + word_width > r.width {
		r.flush_line()
	}
	mut current := ''
	mut current_width := 0
	for ch in word.runes() {
		ch_width := rune_visual_width(ch)
		if r.line_width() + current_width + ch_width > r.width {
			if current != '' {
				r.runs << MdRun{ text: current, style: style }
				r.flush_line()
				current = ''
				current_width = 0
			} else if r.line_width() > 0 {
				r.flush_line()
			}
		}
		current += ch.str()
		current_width += ch_width
	}
	if current != '' {
		r.runs << MdRun{ text: current, style: style }
	}
}

fn (mut r MarkdownRenderer) add_hard_text(text string, style MdStyle) {
	mut current := ''
	mut current_width := 0
	for ch in text.runes() {
		if ch == `\n` {
			if current != '' {
				r.runs << MdRun{ text: current, style: style }
				current = ''
				current_width = 0
			}
			r.flush_line()
			continue
		}
		ch_width := rune_visual_width(ch)
		if r.line_width() + current_width + ch_width > r.width {
			if current != '' {
				r.runs << MdRun{ text: current, style: style }
				r.flush_line()
				current = ''
				current_width = 0
			} else if r.line_width() > 0 {
				r.flush_line()
			}
		}
		current += ch.str()
		current_width += ch_width
	}
	if current != '' {
		r.runs << MdRun{ text: current, style: style }
	}
}

fn (r MarkdownRenderer) line_width() int {
	mut width := 0
	for run in r.runs {
		width += text_width(run.text)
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
	indent := text_width(prefix)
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
		mut chunk := ''
		mut chunk_width := 0
		for ch in raw.runes() {
			ch_width := rune_visual_width(ch)
			if chunk_width + ch_width > r.width {
				r.lines << MdLine{ runs: [MdRun{ text: chunk, style: .code }] }
				chunk = ''
				chunk_width = 0
			}
			chunk += ch.str()
			chunk_width += ch_width
		}
		if chunk != '' {
			r.lines << MdLine{ runs: [MdRun{ text: chunk, style: .code }] }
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
	mut header_alignments := []markdown.Alignment{}
	for section in node.children {
		if section.kind == .table_head {
			for row in section.children {
				mut cells := []string{}
				mut aligns := []markdown.Alignment{}
				for cell in row.children {
					cells << cell.literal
					aligns << cell.align
				}
				if header.len == 0 {
					header_alignments = aligns.clone()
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

	// Ragged rows are padded to the widest row, and alignments come from the
	// first header row, defaulting to left for any column it did not declare.
	mut cols := header[0].len
	for row in header {
		if row.len > cols { cols = row.len }
	}
	for row in body {
		if row.len > cols { cols = row.len }
	}
	mut alignments := []markdown.Alignment{len: cols, init: .none_}
	for c in 0 .. header_alignments.len {
		if c < cols { alignments[c] = header_alignments[c] }
	}
	mut header_rows := [][]string{cap: header.len}
	for row in header {
		mut cells := row.clone()
		for cells.len < cols { cells << '' }
		header_rows << cells
	}
	mut body_rows := [][]string{cap: body.len}
	for row in body {
		mut cells := row.clone()
		for cells.len < cols { cells << '' }
		body_rows << cells
	}

	mut natural := []int{len: cols, init: 0}
	for row in header_rows {
		for c in 0 .. cols {
			w := r.measure_cell(row[c], .strong)
			if w > natural[c] { natural[c] = w }
		}
	}
	for row in body_rows {
		for c in 0 .. cols {
			w := r.measure_cell(row[c], .plain)
			if w > natural[c] { natural[c] = w }
		}
	}

	sep := '│'
	sep_width := text_width(sep)
	pad_total := 2 * cols
	gap_total := sep_width * (cols - 1)
	available := r.width - pad_total - gap_total
	widths, fits := table_widths(natural, available)
	if !fits {
		for line in r.render_table_stacked(header_rows[0], body_rows) {
			r.lines << line
		}
		r.blank_line()
		return
	}

	mut rows := []MdLine{}
	for row in header_rows {
		for rendered in r.render_table_row(row, widths, alignments, false, sep) {
			rows << rendered
		}
	}
	rows << table_divider(widths)
	for row in body_rows {
		for rendered in r.render_table_row(row, widths, alignments, true, sep) {
			rows << rendered
		}
	}
	for row in rows { r.lines << row }
	r.blank_line()
}

// table_widths allocates column content widths. Natural widths are used when
// they fit; otherwise the space above each column's floor is shared in
// proportion to the column's surplus, so small columns are not starved.
// Returns false when even the floors cannot fit, which triggers the stacked
// fallback.
fn table_widths(natural []int, available int) ([]int, bool) {
	cols := natural.len
	mut widths := []int{len: cols, init: 1}
	if cols == 0 || available <= 0 {
		return widths, false
	}
	mut total := 0
	for width in natural { total += width }
	if total <= available {
		for c in 0 .. cols {
			widths[c] = if natural[c] > 0 { natural[c] } else { 1 }
		}
		return widths, true
	}
	mut minw := []int{len: cols, init: 1}
	mut surplus := []int{len: cols, init: 0}
	mut minsum := 0
	mut surplus_sum := 0
	for c in 0 .. cols {
		mut floor := if natural[c] < table_min_col_width { natural[c] } else { table_min_col_width }
		if floor < 1 { floor = 1 }
		minw[c] = floor
		minsum += floor
		surplus[c] = natural[c] - floor
		if surplus[c] < 0 { surplus[c] = 0 }
		surplus_sum += surplus[c]
	}
	if available < minsum || surplus_sum <= 0 {
		return widths, false
	}
	extra := available - minsum
	mut assigned := 0
	mut remainders := []int{len: cols, init: 0}
	for c in 0 .. cols {
		share := (extra * surplus[c]) / surplus_sum
		widths[c] = minw[c] + share
		assigned += widths[c]
		remainders[c] = (extra * surplus[c]) % surplus_sum
	}
	mut left := available - assigned
	for left > 0 {
		mut best := -1
		for c in 0 .. cols {
			if widths[c] >= natural[c] { continue }
			if best < 0 || remainders[c] > remainders[best] { best = c }
		}
		if best < 0 { break }
		widths[best]++
		remainders[best] = -1
		left--
	}
	return widths, true
}

fn table_divider(widths []int) MdLine {
	mut runs := []MdRun{}
	for c in 0 .. widths.len {
		if c > 0 {
			runs << MdRun{ text: '┼', style: .dim }
		}
		runs << MdRun{ text: '─'.repeat(widths[c] + 2), style: .dim }
	}
	return MdLine{ runs: runs }
}

fn (mut r MarkdownRenderer) render_table_row(cells []string, widths []int, alignments []markdown.Alignment, body bool, sep string) []MdLine {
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
				runs << MdRun{ text: sep, style: .dim }
			}
			line := if line_index < cell_lines[c].len {
				cell_lines[c][line_index]
			} else {
				MdLine{}
			}
			cell_width := md_line_width(line)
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
			runs << MdRun{ text: ' ', style: pad_style }
			if left_pad > 0 {
				runs << MdRun{ text: ' '.repeat(left_pad), style: pad_style }
			}
			runs << line.runs
			if right_pad > 0 {
				runs << MdRun{ text: ' '.repeat(right_pad), style: pad_style }
			}
			runs << MdRun{ text: ' ', style: pad_style }
		}
		output << MdLine{ runs: runs }
	}
	return output
}

// render_table_stacked renders one record per row as bold `Label: value`
// pairs with wrapped values, for terminals too narrow for a grid.
fn (mut r MarkdownRenderer) render_table_stacked(labels []string, rows [][]string) []MdLine {
	mut out := []MdLine{}
	mut first := true
	for row in rows {
		if !first {
			out << MdLine{}
		}
		first = false
		for c in 0 .. labels.len {
			label := labels[c]
			value := if c < row.len { row[c] } else { '' }
			if label.trim_space() == '' && value.trim_space() == '' {
				continue
			}
			prefix := if label.trim_space() == '' {
				[]MdRun{}
			} else {
				r.inline_runs(label + ':', .strong)
			}
			mut prefix_width := 0
			for run in prefix {
				prefix_width += text_width(run.text)
			}
			if prefix.len > 0 {
				prefix_width++
			}
			value_width := r.width - prefix_width
			if value_width < 10 {
				// The label eats most of the line: put the value below it.
				if prefix.len > 0 {
					out << MdLine{ runs: prefix }
				}
				indent := if prefix.len > 0 { 2 } else { 0 }
				inner_width := r.width - indent
				mut value_renderer := new_markdown_renderer(if inner_width < 1 {
					1
				} else {
					inner_width
				})
				value_renderer.opts = r.opts
				value_renderer.ref_map = r.ref_map
				value_renderer.render_inline_text(value, .plain)
				value_renderer.flush_line()
				if value_renderer.lines.len == 0 {
					value_renderer.lines << MdLine{}
				}
				for line in value_renderer.lines {
					mut runs := []MdRun{}
					if indent > 0 {
						runs << MdRun{ text: ' '.repeat(indent), style: .plain }
					}
					runs << line.runs
					out << MdLine{ runs: runs }
				}
				continue
			}
			mut value_renderer := new_markdown_renderer(value_width)
			value_renderer.opts = r.opts
			value_renderer.ref_map = r.ref_map
			value_renderer.render_inline_text(value, .plain)
			value_renderer.flush_line()
			if value_renderer.lines.len == 0 {
				value_renderer.lines << MdLine{}
			}
			for i, line in value_renderer.lines {
				mut runs := []MdRun{}
				if i == 0 {
					runs << prefix
					if prefix.len > 0 {
						runs << MdRun{ text: ' ', style: .plain }
					}
				} else if prefix.len > 0 {
					runs << MdRun{ text: ' '.repeat(prefix_width), style: .plain }
				}
				runs << line.runs
				out << MdLine{ runs: runs }
			}
		}
	}
	if out.len == 0 {
		// Header-only table: keep the labels visible.
		for label in labels {
			if label.trim_space() == '' {
				continue
			}
			out << MdLine{ runs: r.inline_runs(label, .strong) }
		}
	}
	return out
}

// measure_cell returns the unwrapped display width of a cell's rendered content.
fn (r &MarkdownRenderer) measure_cell(text string, style MdStyle) int {
	if text == '' {
		return 0
	}
	mut cell_renderer := new_markdown_renderer(md_measure_width)
	cell_renderer.opts = r.opts
	cell_renderer.ref_map = r.ref_map
	cell_renderer.render_inline_text(text, style)
	cell_renderer.flush_line()
	mut width := 0
	for line in cell_renderer.lines {
		w := md_line_width(line)
		if w > width { width = w }
	}
	return width
}

fn (r &MarkdownRenderer) inline_runs(text string, style MdStyle) []MdRun {
	mut renderer := new_markdown_renderer(md_measure_width)
	renderer.opts = r.opts
	renderer.ref_map = r.ref_map
	renderer.render_inline_text(text, style)
	renderer.flush_line()
	mut runs := []MdRun{}
	for line in renderer.lines {
		runs << line.runs
	}
	return runs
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

// rune_visual_width mirrors bobatea's internal rune_visual_width so the
// renderer measures text in the same grid columns the TUI draws it in. Keep the
// two in sync; ui_test.v cross-checks them.
fn rune_visual_width(r rune) int {
	// ASCII fast path — covers the vast majority of source code characters.
	if r < 0x300 {
		return 1
	}
	// Zero-width: combining marks, ZWJ, variation selectors, etc. These attach
	// to the preceding grapheme rather than advancing the cursor.
	if (r >= 0x0300 && r <= 0x036f) // combining diacritical marks
		|| r == 0x200d // ZWJ
		|| (r >= 0xfe00 && r <= 0xfe0f) // variation selectors
		|| (r >= 0xfe20 && r <= 0xfe2f) // combining half marks
		|| (r >= 0x1f3fb && r <= 0x1f3ff) // emoji skin tone modifiers
		|| (r >= 0xe0100 && r <= 0xe01ef) { // variation selectors supplement
		return 0
	}
	// East Asian wide characters and emoji — return width 2.
	if r >= 0x1100
		&& (r <= 0x115f || r == 0x2329 || r == 0x232a || (r >= 0x2e80 && r <= 0xa4cf && r != 0x303f)
			|| (r >= 0xac00 && r <= 0xd7a3) || (r >= 0xf900 && r <= 0xfaff)
			|| (r >= 0xfe10 && r <= 0xfe19) || (r >= 0xfe30 && r <= 0xfe6f)
			|| (r >= 0xff00 && r <= 0xff60) || (r >= 0xffe0 && r <= 0xffe6)
			|| (r >= 0x1f300 && r <= 0x1f64f) || (r >= 0x1f680 && r <= 0x1f6ff)
			|| (r >= 0x1f900 && r <= 0x1f9ff) || (r >= 0x1fa70 && r <= 0x1faff)
			|| (r >= 0x20000 && r <= 0x3fffd)) {
		return 2
	}
	return 1
}

// text_width returns the display-column width of s.
pub fn text_width(s string) int {
	mut width := 0
	for r in s.runes() {
		width += rune_visual_width(r)
	}
	return width
}

fn md_line_width(line MdLine) int {
	mut width := 0
	for run in line.runs {
		width += text_width(run.text)
	}
	return width
}

fn md_int_max(a int, b int) int {
	return if a > b { a } else { b }
}
