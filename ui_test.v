module main

import agent
import bobatea
import config
import os
import render
import shell
import skills
import time
import turn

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

fn make_app() App {
	return App{
		state:      &AgentState{
			agent: agent.new_agent(config.Config{
				max_steps: 1
			})
		}
		win_width:  80
		win_height: 24
	}
}

fn test_skill_references_select_exact_skills_and_ignore_unknown_names() {
	registry := skills.Registry{
		skills: [
			skills.Skill{
				name: 'debugging'
			},
			skills.Skill{
				name: 'git'
			},
		]
	}
	selected := skill_references_from('Use @debugging and @git, not @missing.', registry)
	assert selected == ['debugging', 'git']
}

fn test_mention_palette_query_tracks_token_at_cursor() {
	mut app := App{
		input:  'fix @de now'.runes()
		cursor: 7
	}
	assert app.mention_palette_query() or { '' } == 'de'
	app.cursor = 5
	assert app.mention_palette_query() or { '' } == ''
}

fn test_mention_palette_ranks_files_and_completes_paths() {
	mut app := App{
		input:        '@agent/agent'.runes()
		cursor:       12
		palette_kind: 'mention'
		file_index:   ['agent/agent.v', 'AGENTS.md']
	}
	matches := app.mention_palette_matches()
	assert matches.len > 0
	assert matches[0].kind == .file
	assert matches[0].value == 'agent/agent.v'
	app.complete_palette()
	assert app.input.string() == '@agent/agent.v'
}

fn test_mention_palette_lists_files_before_skills_on_empty_query() {
	app := App{
		input:      '@'.runes()
		cursor:     1
		file_index: ['main.v']
	}
	matches := app.mention_palette_matches()
	assert matches.len >= 2
	assert matches[0].kind == .file
	assert matches[0].value == 'main.v'
	last := matches[matches.len - 1]
	assert last.kind == .skill
}

fn test_mention_completion_quotes_paths_with_spaces() {
	mut app := App{
		input:        '@my'.runes()
		cursor:       3
		palette_kind: 'mention'
		file_index:   ['docs/my notes.md']
	}
	app.complete_palette()
	assert app.input.string() == '@"docs/my notes.md"'
}

fn test_file_references_resolve_paths_and_ignore_skills_email_and_escapes() {
	root := os.join_path(os.temp_dir(), 'vale-ui-refs-${time.now().unix_nano()}')
	os.mkdir_all(os.join_path(root, 'docs')) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(root, 'a.v'), 'a') or { panic(err) }
	os.write_file(os.join_path(root, 'docs', 'b.md'), 'b') or { panic(err) }
	os.write_file(os.join_path(root, 'my notes.txt'), 'notes') or { panic(err) }
	registry := skills.Registry{
		skills: [skills.Skill{
			name: 'debugging'
		}]
	}

	selected := file_references_from('@a.v @docs/b.md, @missing @debugging foo@bar.com @"my notes.txt" @../secret',
		registry, root)
	assert selected == ['a.v', 'docs/b.md', 'my notes.txt']
}

fn test_file_reference_skill_name_takes_precedence_over_file() {
	root := os.join_path(os.temp_dir(), 'vale-ui-ref-skill-${time.now().unix_nano()}')
	os.mkdir_all(root) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(root, 'debugging'), 'file') or { panic(err) }
	registry := skills.Registry{
		skills: [skills.Skill{
			name: 'debugging'
		}]
	}
	assert file_references_from('@debugging', registry, root).len == 0
}

fn test_tab_toggles_mode() {
	mut app := App{}
	assert app.mode == .build
	app.handle_key(key('tab'))
	assert app.mode == .plan
	app.handle_key(key('tab'))
	assert app.mode == .build
}

fn test_alt_tab_does_not_change_mode_or_effort() {
	mut app := App{
		cfg: config.Config{
			reasoning_effort:        'medium'
			reasoning_effort_levels: ['low', 'medium', 'high']
			effort:                  config.new_effort_selection('medium')
		}
	}
	app.handle_key(bobatea.KeyMsg{
		alt:    true
		runes:  'tab'.runes()
		k_type: .special
	})
	assert app.cfg.effort.get() == 'medium'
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

fn test_ctrl_d_quits_only_when_input_is_empty() {
	mut app := App{}
	cmd := app.handle_key(key('ctrl+d'))
	assert cmd is bobatea.MsgCmd
	if cmd is bobatea.MsgCmd {
		assert cmd.msg is bobatea.QuitMsg
	}

	app.handle_key(typed('still here'))
	cmd2 := app.handle_key(key('ctrl+d'))
	assert cmd2 is bobatea.NoCmd
	assert app.input.string() == 'still here'
}

fn test_ctrl_c_clears_the_draft() {
	mut app := App{}
	app.handle_key(typed('draft'))
	cmd := app.handle_key(key('ctrl+c'))
	assert cmd is bobatea.NoCmd
	assert app.input.len == 0
}

fn test_ctrl_c_cancels_a_busy_turn() {
	mut app := make_app()
	app.busy = true
	cmd := app.handle_key(key('ctrl+c'))
	assert cmd is bobatea.NoCmd
	assert app.state.agent.is_cancelled()
}

fn test_ctrl_c_while_idle_does_nothing() {
	mut app := make_app()
	cmd := app.handle_key(key('ctrl+c'))
	assert cmd is bobatea.NoCmd
	assert !app.state.agent.is_cancelled()
}

fn test_enter_with_empty_input_does_nothing() {
	mut app := make_app()
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.busy == false
	assert app.transcript.len == 0
}

fn test_enter_submits_input_and_starts_a_batch() {
	mut app := make_app()
	app.handle_key(typed('hello'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.BatchCmd
	assert app.busy == true
	assert app.input.len == 0
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .user
	assert app.transcript[0].text == 'hello'
}

fn test_enter_while_busy_queues_a_steer() {
	mut app := make_app()
	app.busy = true
	app.handle_key(typed('stop after this'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.input.len == 0
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .user
	assert app.transcript[0].text == 'stop after this'
	assert app.state.agent.has_steers()
}

fn test_shift_enter_inserts_a_newline() {
	mut app := App{}
	app.handle_key(typed('one'))
	app.handle_key(key('shift+enter'))
	app.handle_key(typed('two'))
	assert app.input.string() == 'one\ntwo'
	assert app.cursor == 7
}

fn test_shift_enter_inserts_a_newline_while_busy() {
	mut app := make_app()
	app.busy = true
	app.handle_key(typed('one'))
	app.handle_key(key('shift+enter'))
	app.handle_key(typed('two'))
	assert app.input.string() == 'one\ntwo'
	assert app.cursor == 7
	assert !app.state.agent.has_steers()
}

fn test_ctrl_o_no_longer_inserts_a_newline() {
	mut app := App{}
	app.handle_key(typed('one'))
	app.handle_key(key('ctrl+o'))
	app.handle_key(typed('two'))
	assert app.input.string() == 'onetwo'
	assert app.cursor == 6
}

fn test_alt_enter_also_inserts_a_newline_when_reported() {
	mut app := App{}
	app.handle_key(typed('one'))
	app.handle_key(key('alt+enter'))
	app.handle_key(typed('two'))
	assert app.input.string() == 'one\ntwo'
	assert app.cursor == 7
}

fn test_reply_appends_steps_and_text() {
	mut app := App{
		busy: true
	}
	app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{
			steps: [
				agent.TurnStep{
					tool:   'read'
					args:   '{"path":"main.v"}'
					result: 'error: read failed'
					failed: true
				},
			]
			text:  'done'
		}
	})
	assert app.busy == false
	assert app.transcript.len == 3
	assert app.transcript[0].kind == .tool
	assert app.transcript[0].tool_status == .failure
	assert app.render_lines(80)[0].text == '✗ Read (main.v)'
	assert app.transcript[1].kind == .tool_output
	assert app.transcript[2].kind == .assistant
}

fn test_reply_error_is_shown() {
	mut app := App{
		busy: true
	}
	app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{
			error: 'network down'
		}
	})
	assert app.busy == false
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .error
}

fn test_reply_cancel_is_an_info_line() {
	mut app := App{
		busy: true
	}
	app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{
			error: 'cancelled'
		}
	})
	assert app.busy == false
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .info
	assert app.transcript[0].text == 'turn cancelled'
}

fn test_cancelled_partial_assistant_message_is_markdown() {
	mut app := App{ busy: true }
	app.handle_turn_event(turn.TurnEvent{ kind: .text_delta, text: '# Partial' })
	app.handle_reply(AgentReplyMsg{ result: agent.TurnResult{ error: 'cancelled' } })
	assert app.transcript.len == 2
	assert app.transcript[0].text == '# Partial'
	assert app.transcript[0].markdown
	lines := app.render_lines(40)
	assert lines[0].runs.len > 0
	assert lines[0].runs[0].text == 'Partial'
}

fn test_retry_event_updates_activity() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .retry
		text: 'rate limited; retrying in 2s (1/4)'
	})
	assert app.activity == 'rate limited; retrying in 2s (1/4)'
}

fn test_streaming_text_updates_one_assistant_line() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_delta
		text: 'hel'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_delta
		text: 'lo'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_end
	})
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .assistant
	assert app.transcript[0].text == 'hello'
	assert app.transcript[0].markdown == true
	assert app.streamed_text == 'hello'
}

fn test_tool_events_are_rendered() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .tool_start
		tool: 'read'
		args: '{"path":"main.v"}'
	})
	assert app.transcript[0].tool_status == .running
	assert app.render_lines(80)[0].text == '□ Read (main.v)'
	assert !app.render_lines(80)[0].batch_gutter
	app.handle_turn_event(turn.TurnEvent{
		kind:   .tool_result
		tool:   'read'
		result: 'module main'
	})

	assert app.transcript.len == 2
	assert app.transcript[0].kind == .tool
	assert app.transcript[0].text == 'Read (main.v)'
	assert app.transcript[0].tool_call_id == 1
	assert app.transcript[0].tool_status == .success
	assert app.render_lines(80)[0].text == '✓ Read (main.v)'
	assert app.transcript[0].expanded == false
	assert app.transcript[1].kind == .tool_output
	assert app.transcript[1].text == 'module main'
	assert app.transcript[1].tool_call_id == 1
	assert app.turn_tools == 1
	// By default, tool output is collapsed - only header renders
	lines := app.render_lines(80)
	assert lines.len == 1
	assert lines[0].kind == .tool
	assert lines[0].text == '✓ Read (main.v)'
}

fn test_tool_batch_draws_subtle_gutter_for_calls_and_output() {
	mut app := App{ busy: true }
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .tool_start
		tool: 'read'
		args: '{"path":"first.txt"}'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind:   .tool_result
		tool:   'read'
		result: 'first result'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .tool_start
		tool: 'read'
		args: '{"path":"second.txt"}'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind:   .tool_result
		tool:   'read'
		result: 'second result'
	})

	assert app.transcript[0].kind == .thinking
	assert app.transcript[1].tool_group_id > 0
	assert app.transcript[3].tool_group_id == app.transcript[1].tool_group_id
	app.transcript[1].expanded = true
	app.transcript[3].expanded = true
	lines := app.render_lines(80)
	assert lines[1].batch_gutter
	assert lines[2].batch_gutter
	assert lines[3].batch_gutter
	assert lines[4].batch_gutter
}

fn test_failed_tool_event_marks_header_and_renders_cross() {
	mut app := App{ busy: true }
	app.handle_turn_event(turn.TurnEvent{
		kind: .tool_start
		tool: 'bash'
		args: '{"command":"false"}'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind:   .tool_result
		tool:   'bash'
		result: 'exit code 1\n'
		failed: true
	})
	assert app.transcript[0].tool_status == .failure
	assert app.render_lines(80)[0].text == '✗ Bash (false)'
}

fn test_format_tool_call_uses_primary_argument() {
	assert format_tool_call('read', '{"path":"main.v"}') == 'Read (main.v)'
	assert format_tool_call('write', '{"path":"out.txt","content":"hello"}') == 'Write (out.txt)'
	assert format_tool_call('edit', '{"path":"main.v","old_string":"a","new_string":"b"}') == 'Edit (main.v)'
	assert format_tool_call('bash', '{"command":"git status --short"}') == 'Bash (git status --short)'
	assert format_tool_call('read_skill', '{"name":"debugging"}') == 'Skill (debugging)'
}

fn test_format_tool_call_handles_missing_or_invalid_args() {
	assert format_tool_call('read', '') == 'Read'
	assert format_tool_call('read', 'not json') == 'Read (not json)'
	assert format_tool_call('read', '{}') == 'Read'
	assert format_tool_call('', '') == 'Tool'
}

fn test_format_tool_call_truncates_long_summary() {
	command := 'echo ' + 'a'.repeat(100)
	formatted := format_tool_call('bash', '{"command":"${command}"}')
	assert formatted.starts_with('Bash (echo aaaa')
	assert formatted.ends_with('…)')
	assert formatted.runes().len == 67
}

fn test_format_tool_call_flattens_newlines() {
	assert format_tool_call('bash', '{"command":"echo one\\necho two"}') == 'Bash (echo one echo two)'
}

fn test_reply_does_not_duplicate_streamed_text() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_delta
		text: 'hello'
	})
	app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{
			text: 'hello'
		}
	})
	assert app.transcript.len == 1
	assert app.transcript[0].text == 'hello'
	assert app.transcript[0].markdown
}

fn test_fallback_response_is_markdown() {
	mut app := App{ busy: true }
	app.handle_reply(AgentReplyMsg{ result: agent.TurnResult{ text: '**ready**' } })
	assert app.transcript.len == 1
	assert app.transcript[0].markdown
	lines := app.render_lines(40)
	assert lines[0].runs.len > 0
	assert lines[0].runs[0].text == 'ready'
	assert lines[0].runs[0].style == .strong
}

fn test_reply_starts_a_follow_up_for_a_late_steer() {
	mut app := make_app()
	app.busy = true
	app.state.agent.add_steer('one more thing')
	cmd := app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{}
	})
	assert cmd is bobatea.BatchCmd
	assert app.busy == true
}

fn test_tool_output_collapsed_by_default() {
	mut app := App{}
	app.transcript << Line{
		kind:     .tool
		text:     'Read (main.v)'
		markdown: false
	}
	app.transcript << Line{
		kind: .tool_output
		text: 'line 1\nline 2\nline 3'
	}
	lines := app.render_lines(80)
	// Legacy tool lines without IDs remain collapsed as well.
	assert lines.len == 1
	assert lines[0].kind == .tool
	assert lines[0].text == '□ Read (main.v)'
}

fn test_tool_output_expands_on_click() {
	mut app := App{
		win_width:  80
		win_height: 24
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Read (main.v)'
		tool_call_id: 1
		tool_status:  .success
		expanded:     false
	}
	app.transcript << Line{
		kind:         .tool_output
		text:         'line 1\nline 2\nline 3'
		tool_call_id: 1
	}
	// Simulate click on the header (mouse row 3 is the first transcript line)
	app.handle_mouse(bobatea.MouseMsg{
		action: .press
		button: .left
		x:      2
		y:      3
	})
	// Header should now be expanded
	assert app.transcript[0].expanded == true
	// Output should now render
	lines := app.render_lines(80)
	assert lines.len == 4 // header + 3 output lines
	assert lines[0].kind == .tool
	assert lines[0].text == '✓ Read (main.v)'
	assert lines[1].kind == .tool_output
	assert lines[1].text == '  line 1'
	assert lines[2].kind == .tool_output
	assert lines[2].text == '  line 2'
	assert lines[3].kind == .tool_output
	assert lines[3].text == '  line 3'
}

fn test_tool_output_collapse_on_second_click() {
	mut app := App{
		win_width:  80
		win_height: 24
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Read (main.v)'
		tool_call_id: 1
		tool_status:  .success
		expanded:     true
	}
	app.transcript << Line{
		kind:         .tool_output
		text:         'line 1\nline 2'
		tool_call_id: 1
	}
	// Click again to collapse (mouse row 3)
	app.handle_mouse(bobatea.MouseMsg{
		action: .press
		button: .left
		x:      2
		y:      3
	})
	assert app.transcript[0].expanded == false
	lines := app.render_lines(80)
	assert lines.len == 1
	assert lines[0].kind == .tool
}

fn test_tool_output_expanded_cap() {
	mut app := App{}
	// Create output that would wrap to more rows than the global cap.
	mut parts := []string{}
	for i in 0 .. 2500 {
		parts << 'line ${i}'
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Bash (huge)'
		tool_call_id: 1
		expanded:     true
	}
	app.transcript << Line{
		kind:         .tool_output
		text:         parts.join('\n')
		tool_call_id: 1
	}
	lines := app.render_lines(80)
	assert lines.len == expanded_tool_output_cap + 2 // header + output + marker
	assert lines[0].kind == .tool
	assert lines[expanded_tool_output_cap + 1].kind == .tool_output
	assert lines[expanded_tool_output_cap + 1].text.contains('lines truncated (cap)')
}

fn test_hover_highlights_tool_header() {
	mut app := App{
		win_width:  80
		win_height: 24
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Read (main.v)'
		tool_call_id: 1
		expanded:     false
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Write (out.txt)'
		tool_call_id: 2
		expanded:     false
	}
	// Hover over first tool header (mouse row 3)
	app.handle_mouse(bobatea.MouseMsg{
		action: .move
		button: .unknown
		x:      2
		y:      3
	})
	assert app.hover_tool_idx == 0
	// Hover over second tool header (mouse row 4)
	app.handle_mouse(bobatea.MouseMsg{
		action: .move
		button: .unknown
		x:      2
		y:      4
	})
	assert app.hover_tool_idx == 1
}

fn test_hover_clears_when_moving_away() {
	mut app := App{
		win_width:  80
		win_height: 24
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Read (main.v)'
		tool_call_id: 1
		expanded:     false
	}
	// Hover over header
	app.handle_mouse(bobatea.MouseMsg{
		action: .move
		button: .unknown
		x:      2
		y:      3
	})
	assert app.hover_tool_idx == 0
	// Move away (y=100 is outside transcript area)
	app.handle_mouse(bobatea.MouseMsg{
		action: .move
		button: .unknown
		x:      2
		y:      100
	})
	assert app.hover_tool_idx == -1
}

fn test_multiple_tool_calls_independent_expand() {
	mut app := App{
		win_width:  80
		win_height: 24
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Read (main.v)'
		tool_call_id: 1
		expanded:     false
	}
	app.transcript << Line{
		kind:         .tool_output
		text:         'output 1'
		tool_call_id: 1
	}
	app.transcript << Line{
		kind:         .tool
		text:         'Write (out.txt)'
		tool_call_id: 2
		expanded:     false
	}
	app.transcript << Line{
		kind:         .tool_output
		text:         'output 2'
		tool_call_id: 2
	}
	// Click first header (mouse row 3 = first transcript line)
	app.handle_mouse(bobatea.MouseMsg{
		action: .press
		button: .left
		x:      2
		y:      3
	})
	assert app.transcript[0].expanded == true
	assert app.transcript[2].expanded == false
	mut lines := app.render_lines(80)
	// Should have header1 + output1 + header2 (collapsed)
	assert lines.len == 3
	assert lines[0].kind == .tool
	assert lines[1].kind == .tool_output
	assert lines[2].kind == .tool
	// Click second header (mouse row 5 after the first output is expanded)
	app.handle_mouse(bobatea.MouseMsg{
		action: .press
		button: .left
		x:      2
		y:      5
	})
	assert app.transcript[0].expanded == true
	assert app.transcript[2].expanded == true
	lines = app.render_lines(80)
	assert lines.len == 4
}

fn test_wrap_text_splits_long_lines() {
	lines := wrap_text('abcdefghij', 4)
	assert lines == ['abcd', 'efgh', 'ij']
}

fn test_wrap_text_keeps_newlines() {
	lines := wrap_text('one\ntwo', 20)
	assert lines == ['one', 'two']
}

fn test_wrap_text_exact_width_has_no_trailing_empty_row() {
	lines := wrap_text('abcd', 4)
	assert lines == ['abcd']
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

fn test_input_layout_wraps_and_maps_cursor() {
	layout := input_layout('abcdef'.runes(), 6, 4)
	assert layout.rows == ['abcd', 'ef']
	assert layout.starts == [0, 4]
	assert layout.ends == [4, 6]
	assert layout.cursor_row == 1
	assert layout.cursor_col == 2

	start := input_layout('abcdef'.runes(), 4, 4)
	assert start.cursor_row == 1
	assert start.cursor_col == 0

	middle := input_layout('abcdef'.runes(), 2, 4)
	assert middle.cursor_row == 0
	assert middle.cursor_col == 2
}

fn test_input_layout_handles_newlines() {
	layout := input_layout('ab\ncd'.runes(), 5, 10)
	assert layout.rows == ['ab', 'cd']
	assert layout.starts == [0, 3]
	assert layout.ends == [2, 5]
	assert layout.cursor_row == 1
	assert layout.cursor_col == 2
}

fn test_input_view_scrolls_to_keep_cursor_visible() {
	layout := InputLayout{
		rows:       ['0', '1', '2', '3', '4']
		starts:     [0, 1, 2, 3, 4]
		ends:       [1, 2, 3, 4, 5]
		cursor_row: 4
		cursor_col: 0
	}
	rows, offset := input_view(layout, 3)
	assert offset == 2
	assert rows == ['2', '3', '4']
}

fn test_input_rows_are_capped_on_short_terminals() {
	mut app := App{
		win_width:  40
		win_height: 8
	}
	app.input = 'a\nb\nc\nd\ne\nf\ng\nh'.runes()
	assert app.input_layout().rows.len == 8
	assert app.input_row_count() == 4
}

fn test_home_and_end_follow_visual_rows() {
	mut app := App{
		win_width: 8
	}
	app.input = 'abcdef'.runes()
	app.cursor = 6
	app.handle_key(key('home'))
	assert app.cursor == 4
	app.handle_key(key('end'))
	assert app.cursor == 6
}

fn test_up_and_down_move_between_visual_rows() {
	mut app := App{
		win_width: 8
	}
	app.input = 'abcdef'.runes()
	app.cursor = 6
	app.handle_key(key('up'))
	assert app.cursor == 2
	app.handle_key(key('down'))
	assert app.cursor == 6
}

fn test_page_up_and_down_follow_the_transcript() {
	mut app := App{
		win_width:  40
		win_height: 12
	}
	for i in 0 .. 20 {
		app.transcript << Line{
			kind: .user
			text: 'line ${i}'
		}
	}
	app.handle_key(key('page_up'))
	assert app.follow == false
	assert app.scroll_pos == 3
	app.handle_key(key('page_down'))
	assert app.follow == true
}

fn test_mouse_wheel_scrolls_the_transcript_by_three_lines() {
	mut app := App{
		win_width:  40
		win_height: 12
	}
	for i in 0 .. 20 {
		app.transcript << Line{
			kind: .user
			text: 'line ${i}'
		}
	}
	app.handle_mouse(bobatea.MouseMsg{
		action: .scroll_up
		button: .unknown
		x:      0
		y:      0
	})
	assert app.follow == false
	assert app.scroll_pos == 10
	app.handle_mouse(bobatea.MouseMsg{
		action: .scroll_down
		button: .unknown
		x:      0
		y:      0
	})
	assert app.follow == true
	assert app.scroll_pos == 13
}

fn test_tick_advances_the_spinner_and_rearms() {
	mut app := App{
		busy: true
	}
	cmd := app.handle_tick()
	assert app.spinner == 1
	assert cmd is bobatea.TickCmd
}

fn test_tick_stops_when_idle() {
	mut app := App{}
	cmd := app.handle_tick()
	assert cmd is bobatea.NoCmd
}

fn test_tick_rearms_while_only_a_shell_command_runs() {
	mut app := App{
		shell_running: true
		activity:      'running shell…'
	}
	cmd := app.handle_tick()
	assert app.spinner == 1
	assert app.activity == 'running shell…'
	assert cmd is bobatea.TickCmd
}

fn test_tick_drains_turn_events() {
	mut app := make_app()
	app.busy = true
	app.state.agent.emit(turn.TurnEvent{
		kind: .text_delta
		text: 'hi'
	})
	app.handle_tick()
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .assistant
	assert app.transcript[0].text == 'hi'
}

fn test_thinking_block_streams_and_collapses() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .reasoning_delta
		text: 'first step'
	})
	assert app.transcript.len == 2
	assert app.transcript[0].kind == .thinking
	assert app.transcript[0].text == 'Thinking…'
	assert app.transcript[1].kind == .reasoning
	assert app.transcript[1].text == 'first step'
	assert app.activity == 'thinking…'

	app.think_first_ms = 5_000
	app.think_last_ms = 17_000
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_delta
		text: 'answer'
	})
	assert app.transcript.len == 2
	assert app.transcript[0].kind == .thinking
	assert app.transcript[0].text == 'Thought for 12s'
	assert app.transcript[1].kind == .assistant
	assert app.transcript[1].text == 'answer'
	assert app.activity == 'working…'
	assert app.think_line == -1
}

fn test_open_thought_header_uses_the_spinner() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.spinner = 0
	lines := app.render_lines(40)
	assert lines[0].kind == .thinking
	assert lines[0].text.starts_with(spinner_frames[0] + ' Thinking…')
	assert app.transcript[0].text == 'Thinking…'

	app.spinner = 5
	lines2 := app.render_lines(40)
	assert lines2[0].text.starts_with(spinner_frames[5] + ' Thinking…')
	assert !lines2[0].text.starts_with('◦')
}

fn test_collapsed_thought_header_is_static() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .reasoning_delta
		text: 'step'
	})
	app.finalize_thought()
	app.spinner = 7
	lines := app.render_lines(40)
	assert lines.len == 1
	assert lines[0].kind == .thinking
	assert lines[0].text.starts_with('◦ Thought for ')
	assert !lines[0].text.starts_with(spinner_frames[7])
}

fn test_thought_without_reasoning_uses_wall_clock() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.think_started_ms = time.now().unix_milli() - 12_000
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_end
	})
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .thinking
	assert app.transcript[0].text == 'Thought for 12s'
}

fn test_buffered_reasoning_uses_request_wall_clock() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.think_started_ms = time.now().unix_milli() - 8_000
	app.handle_turn_event(turn.TurnEvent{
		kind:     .reasoning_delta
		text:     'batch'
		buffered: true
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .text_delta
		text: 'answer'
	})
	assert app.transcript[0].text == 'Thought for 8s'
}

fn test_cancelled_thought_freezes_duration() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .reasoning_delta
		text: 'half'
	})
	app.think_first_ms = 1_000
	app.think_last_ms = 9_000
	app.handle_reply(AgentReplyMsg{
		result: agent.TurnResult{
			error: 'cancelled'
		}
	})
	assert app.transcript.len == 2
	assert app.transcript[0].kind == .thinking
	assert app.transcript[0].text == 'Thought for 8s'
	assert app.transcript[1].kind == .info
	assert app.transcript[1].text == 'turn cancelled'
}

fn test_format_thought_duration() {
	assert format_thought_duration(0) == '<1s'
	assert format_thought_duration(999) == '<1s'
	assert format_thought_duration(1_000) == '1s'
	assert format_thought_duration(12_400) == '12s'
	assert format_thought_duration(63_000) == '1m 03s'
	assert format_thought_duration(3_723_000) == '1h 02m'
}

fn test_reasoning_body_renders_only_the_tail() {
	mut app := App{}
	app.transcript << Line{
		kind: .thinking
		text: 'Thinking…'
	}
	mut body := []string{}
	for i in 0 .. 20 {
		body << 'line ${i}'
	}
	app.transcript << Line{
		kind: .reasoning
		text: body.join('\n')
	}
	lines := app.render_lines(40)
	assert lines.len == 7
	assert lines[0].kind == .thinking
	assert lines[1].text.starts_with('│ … ')
	assert lines[6].text.starts_with('│ ') && lines[6].text.contains('line 19')
}

fn test_retry_keeps_one_thinking_block() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .retry
		text: 'rate limited; retrying in 2s (1/4)'
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .thinking
	assert app.activity == 'thinking…'
}

fn test_tool_start_finalizes_the_thought() {
	mut app := App{
		busy: true
	}
	app.handle_turn_event(turn.TurnEvent{
		kind: .thinking
	})
	app.handle_turn_event(turn.TurnEvent{
		kind: .reasoning_delta
		text: 'check the file'
	})
	app.think_first_ms = 2_000
	app.think_last_ms = 5_000
	app.handle_turn_event(turn.TurnEvent{
		kind: .tool_start
		tool: 'read'
		args: '{"path":"main.v"}'
	})
	assert app.transcript.len == 2
	assert app.transcript[0].kind == .thinking
	assert app.transcript[0].text == 'Thought for 3s'
	assert app.transcript[1].kind == .tool
	assert app.activity == 'working…'
}

fn palette_names(app &App) []string {
	mut out := []string{}
	for cmd in app.palette_matches() {
		out << cmd.name
	}
	return out
}

fn selected_command(app &App) string {
	cmd := app.palette_selected() or { return '' }
	return cmd.name
}

fn test_slash_opens_the_command_palette() {
	mut app := make_app()
	app.handle_key(typed('/'))
	assert app.palette_open()
	assert palette_names(app) == ['login', 'models', 'effort', 'new', 'init', 'help']
	assert selected_command(app) == 'login'
}

fn test_palette_fuzzy_filters_commands() {
	mut app := make_app()
	app.handle_key(typed('/nw'))
	assert app.palette_open()
	assert palette_names(app) == ['new']
	assert selected_command(app) == 'new'
}

fn test_palette_arrow_keys_move_the_selection() {
	mut app := make_app()
	app.handle_key(typed('/'))
	assert selected_command(app) == 'login'
	app.handle_key(key('down'))
	assert selected_command(app) == 'models'
	app.handle_key(key('down'))
	assert selected_command(app) == 'effort'
	app.handle_key(key('down'))
	assert selected_command(app) == 'new'
	app.handle_key(key('up'))
	assert selected_command(app) == 'effort'
}

fn test_palette_tab_completes_the_selected_command() {
	mut app := make_app()
	app.handle_key(typed('/n'))
	app.handle_key(key('tab'))
	assert app.input.string() == '/new'
	assert app.cursor == 4
	assert app.mode == .build
}

fn test_enter_on_bare_slash_completes_instead_of_running() {
	mut app := make_app()
	app.handle_key(typed('/'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.input.string() == '/login'
	assert app.palette_open()
	assert app.transcript.len == 0
}

fn test_enter_runs_help_and_clears_the_palette() {
	mut app := make_app()
	app.handle_key(typed('/help'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.input.len == 0
	assert !app.palette_open()
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .info
	assert app.transcript[0].text.contains('/new')
	assert app.transcript[0].text.contains('/init')
	assert app.transcript[0].text.contains('/help')
}

fn test_enter_on_unknown_command_reports_no_match() {
	mut app := make_app()
	app.handle_key(typed('/zzz'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.input.len == 0
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .info
	assert app.transcript[0].text == 'no matching commands'
}

fn test_new_clears_transcript_and_agent_history() {
	mut app := make_app()
	app.transcript << Line{
		kind: .user
		text: 'old turn'
	}
	app.transcript << Line{
		kind: .assistant
		text: 'old answer'
	}
	app.handle_key(typed('/new'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .info
	assert app.transcript[0].text.contains('context and history cleared')
	assert app.state.agent.history_len() == 0
	assert app.input.len == 0
	assert app.follow
}

fn test_new_is_refused_while_busy() {
	mut app := make_app()
	app.busy = true
	app.transcript << Line{
		kind: .user
		text: 'old turn'
	}
	app.handle_key(typed('/new'))
	app.handle_key(key('enter'))
	assert app.busy
	assert app.transcript.len == 2
	assert app.transcript[1].kind == .info
	assert app.transcript[1].text.contains('cannot run /new')
	assert app.input.len == 0
}

fn test_help_is_allowed_while_busy() {
	mut app := make_app()
	app.busy = true
	app.handle_key(typed('/help'))
	app.handle_key(key('enter'))
	assert app.busy
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .info
	assert app.transcript[0].text.contains('Commands')
}

fn test_init_is_refused_while_busy() {
	mut app := make_app()
	app.busy = true
	app.handle_key(typed('/init'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.NoCmd
	assert app.busy
	assert app.transcript.len == 1
	assert app.transcript[0].text.contains('cannot run /init')
}

fn test_init_runs_as_a_build_turn_from_plan_mode() {
	mut app := make_app()
	app.mode = .plan
	app.handle_key(typed('/init'))
	cmd := app.handle_key(key('enter'))
	assert cmd is bobatea.BatchCmd
	assert app.busy
	assert app.mode == .plan
	assert app.turn_mode == .build
	assert app.transcript.len == 2
	assert app.transcript[0].kind == .user
	assert app.transcript[0].text == '/init'
	assert app.transcript[1].kind == .info
	assert app.transcript[1].text.contains('build mode')
}

fn test_escape_and_backspace_close_the_palette() {
	mut app := make_app()
	app.handle_key(typed('/n'))
	assert app.palette_open()
	app.handle_key(key('escape'))
	assert !app.palette_open()

	app.handle_key(typed('/'))
	app.handle_key(key('backspace'))
	assert !app.palette_open()
}

fn test_newline_closes_the_palette() {
	mut app := make_app()
	app.handle_key(typed('/n'))
	assert app.palette_open()
	app.handle_key(key('shift+enter'))
	assert !app.palette_open()
}

fn test_mode_tab_still_works_without_the_palette() {
	mut app := make_app()
	app.handle_key(key('tab'))
	assert app.mode == .plan
}

fn test_parse_shell_command_distinguishes_bang_and_double_bang() {
	included := parse_shell_command('!ls -la') or { panic('expected a shell command') }
	assert included.command == 'ls -la'
	assert included.include_context

	silent := parse_shell_command('!!echo secret') or { panic('expected a shell command') }
	assert silent.command == 'echo secret'
	assert !silent.include_context

	spaced := parse_shell_command('! printf hi') or { panic('expected a shell command') }
	assert spaced.command == 'printf hi'
	assert spaced.include_context

	empty := parse_shell_command('!') or { panic('expected a shell command') }
	assert empty.command == ''

	if _ := parse_shell_command('hello') {
		assert false
	}
}

fn test_bang_submit_starts_a_shell_command() {
	mut app := make_app()
	app.input = '!printf hi'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	assert app.shell_running
	assert app.shell_id == 1
	assert app.input.len == 0
	assert app.activity == 'running shell…'
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .shell
	assert app.transcript[0].text == '! printf hi'
}

fn test_shell_submit_is_allowed_during_a_turn() {
	mut app := make_app()
	app.busy = true
	app.input = '!!echo hidden'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	assert app.shell_running
	assert app.transcript.len == 1
	assert app.transcript[0].kind == .shell
	assert app.transcript[0].text == '!! echo hidden'
	assert !app.state.agent.has_steers()
}

fn test_bang_without_a_command_is_ignored() {
	mut app := make_app()
	app.input = '!'.runes()
	app.cursor = 1
	_ := app.submit()
	assert !app.shell_running
	assert app.input.string() == '!'
	assert app.transcript.len == 0
}

fn test_second_shell_is_refused_while_one_runs() {
	mut app := make_app()
	app.input = '!sleep 1'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	app.input = '!ls'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	assert app.shell_running
	assert app.shell_id == 1
	assert app.input.string() == '!ls'
	assert app.transcript[app.transcript.len - 1].text.contains('already running')
}

fn test_shell_reply_queues_context_for_bang() {
	mut app := make_app()
	app.input = '!ls'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	_ := app.handle_shell_reply(ShellReplyMsg{
		id:              app.shell_id
		command:         'ls'
		include_context: true
		reply:           shell.Result{
			output:    'a.txt'
			exit_code: 0
		}
	})
	assert !app.shell_running
	assert app.activity == ''
	assert app.transcript.len == 2
	assert app.transcript[1].kind == .shell_output
	assert app.transcript[1].text == 'a.txt'
	assert app.state.agent.pending_context_len() == 1
}

fn test_shell_reply_does_not_queue_context_for_double_bang() {
	mut app := make_app()
	app.input = '!!ls'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	_ := app.handle_shell_reply(ShellReplyMsg{
		id:              app.shell_id
		command:         'ls'
		include_context: false
		reply:           shell.Result{
			output:    'secret'
			exit_code: 0
		}
	})
	assert app.state.agent.pending_context_len() == 0
	assert app.transcript[app.transcript.len - 1].text == 'output not added to context'
}

fn test_shell_reply_during_a_turn_queues_context_for_the_next_turn() {
	mut app := make_app()
	app.busy = true
	app.input = '!ls'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	_ := app.handle_shell_reply(ShellReplyMsg{
		id:              app.shell_id
		command:         'ls'
		include_context: true
		reply:           shell.Result{
			output:    'a.txt'
			exit_code: 0
		}
	})
	assert app.state.agent.pending_context_len() == 1
	assert app.transcript[app.transcript.len - 1].text.contains('queued for the next turn')
}

fn test_ctrl_c_detaches_an_idle_shell_command() {
	mut app := make_app()
	app.input = '!sleep 5'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	app.handle_key(key('ctrl+c'))
	assert !app.shell_running
	assert app.shell_id == 2
	assert app.transcript[app.transcript.len - 1].text.contains('stopped waiting')
	_ := app.handle_shell_reply(ShellReplyMsg{
		id:              1
		command:         'sleep 5'
		include_context: true
		reply:           shell.Result{}
	})
	assert app.state.agent.pending_context_len() == 0
	assert app.transcript[app.transcript.len - 1].text.contains('stopped waiting')
}

fn test_new_is_refused_while_a_shell_command_runs() {
	mut app := make_app()
	app.input = '!sleep 1'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	app.input = '/new'.runes()
	app.cursor = app.input.len
	_ := app.submit()
	assert app.shell_running
	assert app.transcript[app.transcript.len - 1].text.contains('shell command is running')
}

fn test_shell_input_suppresses_the_mention_palette() {
	mut app := make_app()
	app.input = '!echo @foo'.runes()
	app.cursor = app.input.len
	assert !app.palette_open()
}

fn test_render_text_width_matches_bobatea() {
	samples := [
		'abc',
		'日本語',
		'café',
		'😀',
		'👍🏽',
		'│─┼',
		'e' + rune(0x0301).str(),
	]
	for sample in samples {
		assert render.text_width(sample) == bobatea.text_width(sample)
	}
}

fn test_render_lines_table_stays_within_width() {
	mut app := App{}
	app.transcript << Line{
		kind:     .assistant
		text:     '| Name | Value |\n|---|---|\n| 日本語 | カタカナ |'
		markdown: true
		md_width: -1
	}
	for line in app.render_lines(40) {
		mut width := render.text_width(line.text)
		for run in line.runs {
			width += render.text_width(run.text)
		}
		assert width <= 40
	}
}
