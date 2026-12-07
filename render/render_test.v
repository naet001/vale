module render

fn test_render_heading() {
	lines := render_markdown('# Hello\n\nWorld', 40)
	assert lines.len >= 2
	assert lines[0].runs.len == 1
	assert lines[0].runs[0].text == 'Hello'
	assert lines[0].runs[0].style == .heading
}

fn test_render_emphasis_and_strong() {
	lines := render_markdown('*em* and **strong**', 40)
	assert lines.len >= 1
	mut found_emphasis := false
	mut found_strong := false
	for line in lines {
		for run in line.runs {
			if run.style == .emphasis && run.text == 'em' {
				found_emphasis = true
			}
			if run.style == .strong && run.text == 'strong' {
				found_strong = true
			}
		}
	}
	assert found_emphasis
	assert found_strong
}

fn test_render_strikethrough() {
	lines := render_markdown('~~struck~~', 40)
	assert lines.len >= 1
	mut found := false
	for line in lines {
		for run in line.runs {
			if run.style == .struck && run.text == 'struck' {
				found = true
			}
		}
	}
	assert found
}

fn test_render_unordered_list() {
	lines := render_markdown('- item 1\n- item 2', 40)
	assert lines.len >= 2
	// First line should start with '- '
	assert lines[0].runs.len >= 1
	assert lines[0].runs[0].text == '- '
}

fn test_render_ordered_list() {
	lines := render_markdown('1. first\n2. second', 40)
	assert lines.len >= 2
	assert lines[0].runs.len >= 1
	assert lines[0].runs[0].text == '1. '
}

fn test_render_nested_list() {
	lines := render_markdown('- outer\n  - inner', 40)
	assert lines.len >= 2
}

fn test_render_task_list() {
	lines := render_markdown('- [ ] todo\n- [x] done', 40)
	assert lines.len >= 2
	mut found_unchecked := false
	mut found_checked := false
	for line in lines {
		for run in line.runs {
			if run.text.contains('☐') {
				found_unchecked = true
			}
			if run.text.contains('☑') {
				found_checked = true
			}
		}
	}
	assert found_unchecked
	assert found_checked
}

fn test_render_link() {
	lines := render_markdown('[Vale](https://example.com)', 40)
	assert lines.len >= 1
	mut found_link := false
	mut found_url := false
	for line in lines {
		for run in line.runs {
			if run.style == .link && run.text.contains('Vale') {
				found_link = true
			}
			if run.style == .plain && run.text.contains('https://example.com') {
				found_url = true
			}
		}
	}
	assert found_link
	assert found_url
}

fn test_render_autolink() {
	lines := render_markdown('https://example.com', 40)
	assert lines.len >= 1
	mut found := false
	for line in lines {
		for run in line.runs {
			if run.style == .link && run.text == 'https://example.com' {
				found = true
			}
		}
	}
	assert found
}

fn test_render_raw_html() {
	lines := render_markdown('<script>alert(1)</script>', 40)
	assert lines.len >= 1
	mut found := false
	for line in lines {
		for run in line.runs {
			if run.text.contains('<script>') {
				found = true
			}
		}
	}
	assert found
}

fn table_line_text(line MdLine) string {
	return line.runs.map(it.text).join('')
}

fn test_text_width() {
	assert text_width('abc') == 3
	assert text_width('日本語') == 6
	assert text_width('café') == 4
	assert text_width('│─┼') == 3
	assert text_width('😀') == 2
	assert text_width('👍🏽') == 2
	assert text_width('e' + rune(0x0301).str()) == 1
}

fn test_render_table() {
	src := '| Left | Center | Right |\n|:--|:--:|--:|\n| A | B | C |'
	lines := render_markdown(src, 40)
	assert lines.len >= 3
	texts := lines.map(table_line_text(it))
	// Header, then a box-drawing rule, then the body; no markdown colons.
	assert texts[0].contains('Left')
	assert texts[0].contains('│')
	assert texts[1].contains('┼')
	assert texts[1].contains('─')
	assert !texts[1].contains(':')
	assert texts[2].contains('A')
	for line in lines {
		assert text_width(table_line_text(line)) <= 40
	}
}

fn test_render_table_alignment() {
	src := '| Name | Score |\n|---|---:|\n| a | 7 |'
	texts := render_markdown(src, 30).map(table_line_text(it))
	mut found := false
	for text in texts {
		if text.contains('a') && text.contains('7') {
			assert text.ends_with('7 ')
			found = true
		}
	}
	assert found
}

fn test_render_table_wraps_cells_with_separators() {
	src := '| Key | Value |\n|---|---|\n| alpha | a fairly long value that must wrap |'
	lines := render_markdown(src, 30)
	mut body_lines := 0
	for line in lines {
		text := table_line_text(line)
		if text.contains('alpha') || text.contains('wrap') {
			assert text.contains('│')
			body_lines++
		}
	}
	assert body_lines >= 2
	for line in lines {
		assert text_width(table_line_text(line)) <= 30
	}
}

fn test_render_table_wide_chars_align() {
	src := '| Name | Value |\n|---|---|\n| 日本語 | x |'
	lines := render_markdown(src, 30)
	assert text_width('日本語') == 6
	for line in lines {
		assert text_width(table_line_text(line)) <= 30
	}
	mut found := false
	for line in lines {
		if table_line_text(line).contains('日本語') {
			found = true
		}
	}
	assert found
}

fn test_render_table_ragged_rows() {
	src := '| A | B |\n|---|---|\n| 1 | 2 | 3 |'
	texts := render_markdown(src, 40).map(table_line_text(it))
	mut found := false
	for text in texts {
		if text.contains('3') {
			found = true
		}
	}
	assert found
}

fn test_render_table_header_only() {
	lines := render_markdown('| A | B |\n|---|---|', 40)
	texts := lines.map(table_line_text(it))
	assert texts.any(it.contains('A') && it.contains('B'))
}

fn test_render_table_stacked_when_narrow() {
	src := '| Name | Description | Status |\n|---|---|---|\n| alpha | a long description | ok |'
	lines := render_markdown(src, 16)
	texts := lines.map(table_line_text(it))
	assert !texts.any(it.contains('│'))
	assert texts.any(it.contains('Name:'))
	assert texts.any(it.contains('alpha'))
	for line in lines {
		assert text_width(table_line_text(line)) <= 16
	}
}

fn test_render_code_block() {
	lines := render_markdown('```\ncode block\n```', 40)
	assert lines.len >= 2
	mut found_code := false
	for line in lines {
		for run in line.runs {
			if run.style == .code && run.text == 'code block' {
				found_code = true
			}
		}
	}
	assert found_code
}

fn test_render_code_block_wrapping() {
	long_line := 'x'.repeat(80)
	src := '```\n' + long_line + '\n```'
	lines := render_markdown(src, 40)
	assert lines.len >= 3
	// Should have wrapped the long line
	mut total_len := 0
	for line in lines {
		for run in line.runs {
			if run.style == .code {
				total_len += run.text.len
			}
		}
	}
	assert total_len >= 80
}

fn test_render_blockquote() {
	lines := render_markdown('> quote\n> line 2', 40)
	assert lines.len >= 2
	assert lines[0].runs.len >= 1
	assert lines[0].runs[0].text == '> '
	assert lines[0].runs[0].style == .dim
}

fn test_render_thematic_break() {
	lines := render_markdown('---', 40)
	assert lines.len >= 1
	mut found := false
	for line in lines {
		for run in line.runs {
			if run.style == .dim && run.text.contains('─') {
				found = true
			}
		}
	}
	assert found
}

fn test_resize_reflow() {
	src := '| Name | Description | Status |\n|---|---|---|\n| alpha | a long description | ok |'
	lines16 := render_markdown(src, 16)
	lines40 := render_markdown(src, 40)
	narrow := lines16.map(table_line_text(it))
	wide := lines40.map(table_line_text(it))
	// Narrow terminals fall back to stacked records; wider ones draw the grid.
	assert !narrow.any(it.contains('│'))
	assert wide.any(it.contains('│'))
	for line in lines16 {
		assert text_width(table_line_text(line)) <= 16
	}
	for line in lines40 {
		assert text_width(table_line_text(line)) <= 40
	}
}
