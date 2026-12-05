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

fn test_render_table() {
	src := '| Left | Center | Right |\n|:--|:--:|--:|\n| A | B | C |'
	lines := render_markdown(src, 40)
	assert lines.len >= 3
	// Check header row
	assert lines[0].runs.len > 0
	// Check separator row
	mut found_sep := false
	for line in lines {
		for run in line.runs {
			if run.style == .dim && run.text.contains('-') {
				found_sep = true
			}
		}
	}
	assert found_sep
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
	src := '| A | B |\n|---|---|\n| Long content here | More content |'
	lines20 := render_markdown(src, 20)
	lines40 := render_markdown(src, 40)
	// Different widths should produce different layouts (different number of lines)
	for line in lines20 {
		println('narrow=' + line.runs.map(it.text).join(''))
	}
	for line in lines40 {
		println('wide=' + line.runs.map(it.text).join(''))
	}
	assert lines20.len != lines40.len
}
