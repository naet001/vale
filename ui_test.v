module main

import bobatea

fn key(name string) bobatea.KeyMsg {
	return bobatea.KeyMsg{
		runes:  name.runes()
		k_type: .special
	}
}

fn typed(text string) bobatea.KeyMsg {
	return bobatea.KeyMsg{
		runes:  text.runes()
		k_type: .runes
	}
}

fn test_tab_toggles_mode() {
	mut app := App{}
	assert app.mode == .build
	app.handle_key(key('tab'))
	assert app.mode == .plan
	app.handle_key(key('tab'))
	assert app.mode == .build
}

fn test_ctrl_i_toggles_mode_like_tab() {
	mut app := App{}
	app.handle_key(key('ctrl+i'))
	assert app.mode == .plan
	app.handle_key(key('ctrl+i'))
	assert app.mode == .build
}

fn test_typing_inserts_runes() {
	mut app := App{}
	app.handle_key(typed('hello'))
	assert app.input.string() == 'hello'
	assert app.cursor == 5
	app.handle_key(typed(' vale'))
	assert app.input.string() == 'hello vale'
}

fn test_backspace_removes_previous_rune() {
	mut app := App{}
	app.handle_key(typed('abc'))
	app.handle_key(key('backspace'))
	assert app.input.string() == 'ab'
	assert app.cursor == 2
}

fn test_left_and_right_move_the_cursor() {
	mut app := App{}
	app.handle_key(typed('abc'))
	app.handle_key(key('left'))
	app.handle_key(typed('X'))
	assert app.input.string() == 'abXc'
	assert app.cursor == 3
	app.handle_key(key('right'))
	assert app.cursor == 4
}

fn test_escape_clears_input() {
	mut app := App{}
	app.handle_key(typed('draft'))
	app.handle_key(key('escape'))
	assert app.input.len == 0
	assert app.cursor == 0
}

fn test_enter_with_empty_input_does_nothing() {
	mut app := App{}
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.busy == false
	assert app.transcript.len == 0
}

fn test_enter_submits_input_and_marks_busy() {
	mut app := App{}
	app.handle_key(typed('hello'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.CmdFn
	assert app.busy == true
	assert app.input.len == 0
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .user
	assert app.transcript[0].text == 'hello'
}

fn test_reply_appends_steps_and_text() {
	mut app := App{
		busy: true
	}
	app.handle_reply(AgentReplyMsg{
		result: TurnResult{
			steps: [
				TurnStep{
					tool:   'read'
					args:   '{"path":"main.v"}'
					result: 'module main'
				},
			]
			text:  'done'
		}
	})
	assert app.busy == false
	assert app.transcript.len == 3
	assert app.transcript[0].kind == .tool
	assert app.transcript[1].kind == .tool_output
	assert app.transcript[2].kind == .assistant
}

fn test_reply_error_is_shown() {
	mut app := App{
		busy: true
	}
	app.handle_reply(AgentReplyMsg{
		result: TurnResult{
			error: 'network down'
		}
	})
	assert app.busy == false
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .error
}

fn test_wrap_text_splits_long_lines() {
	lines := wrap_text('abcdefghij', 4)
	assert lines == ['abcd', 'efgh', 'ij']
}

fn test_wrap_text_keeps_newlines() {
	lines := wrap_text('one\ntwo', 20)
	assert lines == ['one', 'two']
}

fn test_render_lines_adds_prefixes() {
	mut app := App{}
	app.transcript << Line{
		kind: .user
		text: 'hi'
	}
	app.transcript << Line{
		kind: .assistant
		text: 'hello'
	}
	lines := app.render_lines(40)
	assert lines.len == 2
	assert lines[0].text.starts_with('› ')
	assert lines[1].text.starts_with('● ')
}
