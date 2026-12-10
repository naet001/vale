// Module composer is the TUI composer's pure text layout: it wraps the
// input runes into visual rows (hard wrap at display width, explicit
// newlines from Shift+Enter), tracks the cursor row/column, and answers
// vertical cursor motion against what the user actually sees. No bobatea
// dependency, so it is unit-testable without a terminal.
module composer

import render

// Layout is the wrapped geometry of the composer for one frame.
// starts[i]/ends[i] are rune indices into the input bounding row i
// (ends is exclusive; for a row ended by a newline it is the index of
// the '\n'; for the last row it is input.len). cursor_col is a display
// width (cells) within cursor_row, matching seg_width in the view.
pub struct Layout {
pub mut:
	rows       []string
	starts     []int
	ends       []int
	cursor_row int
	cursor_col int
}

fn rune_width(r rune) int {
	return render.text_width(r.str())
}

// layout wraps input at width cells (width < 1 is treated as 1) and
// locates cursor (clamped to [0, len(input)] in runes).
pub fn layout(input []rune, cursor int, width int) Layout {
	row_width := if width < 1 { 1 } else { width }
	mut cur := []rune{}
	mut cur_w := 0
	mut rows := []string{}
	mut starts := [0]
	mut ends := []int{}
	mut cursor_row := -1
	mut cursor_col := 0
	mut clamped := cursor
	if clamped < 0 {
		clamped = 0
	}
	if clamped > input.len {
		clamped = input.len
	}
	for i, r in input {
		if r != `\n` && cur.len > 0 && cur_w >= row_width {
			rows << cur.string()
			ends << i
			starts << i
			cur = []
			cur_w = 0
		}
		if i == clamped {
			cursor_row = rows.len
			cursor_col = cur_w
		}
		if r == `\n` {
			rows << cur.string()
			ends << i
			starts << i + 1
			cur = []
			cur_w = 0
			continue
		}
		cur << r
		cur_w += rune_width(r)
	}
	if clamped == input.len {
		cursor_row = rows.len
		cursor_col = cur_w
	}
	rows << cur.string()
	ends << input.len
	if cursor_row < 0 {
		cursor_row = rows.len - 1
		cursor_col = cur_w
	}
	return Layout{
		rows:       rows
		starts:     starts
		ends:       ends
		cursor_row: cursor_row
		cursor_col: cursor_col
	}
}

// view returns the visible slice of rows (at most max_rows) scrolled so
// the cursor row is visible, plus the offset of the first visible row.
pub fn view(l Layout, max_rows int) ([]string, int) {
	limit := if max_rows < 1 { 1 } else { max_rows }
	if l.rows.len <= limit {
		return l.rows, 0
	}
	mut offset := l.cursor_row - limit + 1
	if offset < 0 {
		offset = 0
	}
	max_offset := l.rows.len - limit
	if offset > max_offset {
		offset = max_offset
	}
	return l.rows[offset..offset + limit], offset
}

// move_vertical returns the cursor rune index one visual row up/down
// (delta -1/+1), keeping the display column where the target row allows.
// When the target row does not exist the cursor is returned unchanged.
pub fn move_vertical(l Layout, cursor int, delta int) int {
	target := l.cursor_row + delta
	if target < 0 || target >= l.rows.len {
		return cursor
	}
	row := l.rows[target]
	mut idx := 0
	mut w := 0
	for r in row.runes() {
		rw := rune_width(r)
		if w + rw > l.cursor_col {
			break
		}
		w += rw
		idx++
	}
	return l.starts[target] + idx
}
