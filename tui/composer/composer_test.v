module composer

fn test_empty_input() {
	l := layout([]rune{}, 0, 10)
	assert l.rows.len == 1 && l.rows[0] == ''
	assert l.cursor_row == 0 && l.cursor_col == 0
	assert l.starts == [0] && l.ends == [0]
}

fn test_single_line() {
	l := layout('hello'.runes(), 5, 80)
	assert l.rows == ['hello']
	assert l.cursor_row == 0 && l.cursor_col == 5
}

fn test_hard_wrap() {
	l := layout('abcdefghij'.runes(), 10, 4)
	assert l.rows == ['abcd', 'efgh', 'ij']
	assert l.starts == [0, 4, 8]
	assert l.ends == [4, 8, 10]
	assert l.cursor_row == 2 && l.cursor_col == 2
}

fn test_cursor_on_wrap_boundary_belongs_to_next_row() {
	l := layout('abcdefgh'.runes(), 4, 4)
	// Cursor at the first rune of the second visual row.
	assert l.cursor_row == 1 && l.cursor_col == 0
}

fn test_explicit_newlines() {
	l := layout('ab\ncd\n'.runes(), 6, 80)
	assert l.rows == ['ab', 'cd', '']
	assert l.starts == [0, 3, 6]
	assert l.ends == [2, 5, 6]
	assert l.cursor_row == 2
}

fn test_cursor_clamped() {
	l := layout('ab'.runes(), 99, 80)
	assert l.cursor_col == 2
	l2 := layout('ab'.runes(), -3, 80)
	assert l2.cursor_row == 0 && l2.cursor_col == 0
}

fn test_view_scrolls_to_cursor() {
	mut input := []rune{}
	for i in 0 .. 6 {
		if i > 0 {
			input << `\n`
		}
		input << `x`
	}
	l := layout(input, input.len, 80)
	rows, offset := view(l, 2)
	assert rows.len == 2 && offset == 4
	rows2, offset2 := view(l, 80)
	assert rows2.len == 6 && offset2 == 0
}

fn test_move_vertical() {
	input := 'abcd\nef\nghij'.runes()
	l := layout(input, 6, 80) // row 1 (ef), col 1
	assert l.cursor_row == 1 && l.cursor_col == 1
	assert move_vertical(l, 6, -1) == 1 // row 0, col 1
	assert move_vertical(l, 6, 1) == 9 // row 2 starts 8, col 1 -> 9
	// Column beyond the target row's length clamps to its end.
	l2 := layout(input, 3, 80) // row 0 col 3
	assert move_vertical(l2, 3, 1) == 7 // row 1 'ef' ends at rune 7
	// No row above/below: unchanged.
	assert move_vertical(l2, 3, -1) == 3
	l3 := layout(input, input.len, 80)
	assert move_vertical(l3, input.len, 1) == input.len
}

fn test_wrapped_cursor_motion() {
	input := 'abcdefghij'.runes() // width 4: rows abcd/efgh/ij
	l := layout(input, 5, 4) // row 1 col 1
	assert move_vertical(l, 5, -1) == 1
	assert move_vertical(l, 5, 1) == 9
}
