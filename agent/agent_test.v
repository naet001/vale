module agent

import config
import os
import provider
import skills
import time
import turn

struct FakeState {
mut:
	calls int
	tools [][]string
}

struct FakeChatter {
mut:
	state          &FakeState
	replies        []provider.ChatMessage
	steers         &turn.SteerQueue = unsafe { nil }
	steer_on_call  int
	cancel         &turn.CancelToken = unsafe { nil }
	cancel_on_call int
	emit_text      bool
	reasoning      string
}

fn (mut f FakeChatter) chat(_ []provider.ChatMessage, tools []provider.ToolDef, events chan turn.TurnEvent, _ &turn.CancelToken) !provider.ChatMessage {
	if f.state.calls >= f.replies.len {
		return error('fake ran out of replies')
	}
	mut names := []string{}
	for def in tools {
		names << def.function.name
	}
	f.state.tools << names
	reply := f.replies[f.state.calls]
	f.state.calls++
	if f.state.calls == f.steer_on_call && f.steers != unsafe { nil } {
		f.steers.push('please stop')
	}
	if f.state.calls == f.cancel_on_call && f.cancel != unsafe { nil } {
		f.cancel.cancel()
	}
	if f.reasoning != '' {
		events <- turn.TurnEvent{
			kind: .reasoning_delta
			text: f.reasoning
		}
	}
	if f.emit_text && reply.content != '' {
		events <- turn.TurnEvent{
			kind: .text_delta
			text: reply.content
		}
	}
	return reply
}

fn make_agent(cfg config.Config, chatter Chatter) Agent {
	return Agent{
		cfg:     cfg
		chatter: chatter
		events:  chan turn.TurnEvent{cap: 256}
	}
}

fn agent_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-agent-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn text_reply(content string) provider.ChatMessage {
	return provider.ChatMessage{
		role:    'assistant'
		content: content
	}
}

fn tool_reply(id string, name string, arguments string) provider.ChatMessage {
	return provider.ChatMessage{
		role:       'assistant'
		tool_calls: [
			provider.ToolCall{
				id:       id
				typ:      'function'
				function: provider.FunctionCall{
					name:      name
					arguments: arguments
				}
			},
		]
	}
}

fn test_load_instructions_reads_existing_file() {
	dir := agent_temp_dir('instructions')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'AGENTS.md')
	os.write_file(path, 'Follow the project conventions.') or { panic(err) }

	instructions := load_instructions(path) or { panic(err) }
	assert instructions == 'Follow the project conventions.'
}

fn test_load_instructions_allows_missing_file() {
	dir := agent_temp_dir('missing-instructions')
	defer {
		os.rmdir_all(dir) or {}
	}

	instructions := load_instructions(os.join_path(dir, 'AGENTS.md')) or { panic(err) }
	assert instructions == ''
}

fn test_prompt_includes_project_instructions() {
	instructions := 'Use the project test command.'
	prompt := prompt_with_instructions(.build, instructions)
	assert prompt.contains('BUILD mode')
	assert prompt.contains('repository-specific guidance')
	assert prompt.contains(instructions)
	assert !prompt_with_instructions(.plan, '').contains('<project-instructions>')
}

fn test_agent_preloads_explicit_skill_as_hidden_tool_history() {
	root := os.join_path(os.temp_dir(), 'vale-agent-skills-${time.now().unix_nano()}')
	dir := os.join_path(root, 'debugging')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	path := os.join_path(dir, 'SKILL.md')
	os.write_file(path, 'Debug using logs first.') or { panic(err) }
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{ max_steps: 1 }, fake)
	registry := skills.Registry{
		root:   root
		skills: [skills.Skill{
			name: 'debugging'
			path: path
		}]
	}
	// Use the registry through the explicit selected-skill preloader helper.
	result := a.run_turn_with_registry('fix issue', .build, ['debugging'], registry)
	assert result.error == ''
	assert a.messages[1].content == 'fix issue'
	assert a.messages[2].role == 'assistant'
	assert a.messages[2].tool_calls[0].function.name == 'read_skill'
	assert a.messages[3].role == 'tool'
	assert a.messages[3].content == 'Debug using logs first.'
	assert result.steps.len == 1
}

fn test_agent_preloads_file_references_as_read_tool_history() {
	dir := agent_temp_dir('file-refs')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'notes.v')
	os.write_file(path, 'file contents') or { panic(err) }
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{ max_steps: 1 }, fake)

	result := a.run_turn_with_refs('summarize @notes.v', .build, [], [path, path])
	assert result.error == ''
	assert a.messages[1].content == 'summarize @notes.v'
	assert a.messages[2].role == 'assistant'
	assert a.messages[2].tool_calls[0].function.name == 'read'
	assert a.messages[2].tool_calls[0].function.arguments.contains(path)
	assert a.messages[3].role == 'tool'
	assert a.messages[3].content == 'file contents'
	assert result.steps.len == 1
	assert result.steps[0].tool == 'read'
}

fn test_agent_turns_missing_file_reference_into_error_tool_result() {
	dir := agent_temp_dir('file-refs-missing')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'missing.v')
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{ max_steps: 1 }, fake)

	result := a.run_turn_with_refs('read @missing.v', .build, [], [path])
	assert result.error == ''
	assert a.messages[3].content.starts_with('error:')
	assert result.steps.len == 1
	assert result.steps[0].failed
}

fn test_agent_caps_file_references_per_turn() {
	dir := agent_temp_dir('file-refs-cap')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut paths := []string{}
	for i in 0 .. max_file_references + 2 {
		paths << os.join_path(dir, 'missing_${i}.v')
	}
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{ max_steps: 1 }, fake)

	result := a.run_turn_with_refs('read them', .build, [], paths)
	assert result.error == ''
	assert result.steps.len == max_file_references
	for step in result.steps {
		assert step.tool == 'read'
		assert step.failed
	}
}

fn test_shell_context_message_includes_command_output_and_status() {
	text := shell_context_message('ls -la', 'a.txt', 0, false)
	assert text.contains('$ ls -la')
	assert text.contains('exit code: 0')
	assert text.contains('Output:')
	assert text.contains('a.txt')
	assert shell_context_message('false', '', 1, false).contains('(no output)')
	assert shell_context_message('sleep', '', 124, true).contains('timed out')
}

fn test_agent_includes_shell_context_before_next_user_message() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)
	a.add_shell_context('printf hi', 'hi', 0, false)
	assert a.pending_context_len() == 1

	_ := a.run_turn('what did it print?', .build)
	assert a.messages.len == 4
	assert a.messages[0].role == 'system'
	assert a.messages[1].role == 'user'
	assert a.messages[1].content.contains('$ printf hi')
	assert a.messages[2].role == 'user'
	assert a.messages[2].content == 'what did it print?'
	assert a.messages[3].role == 'assistant'
	assert a.pending_context_len() == 0
}

fn test_agent_returns_plain_reply() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('hello back')]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('hi', .plan)
	assert result.error == ''
	assert result.text == 'hello back'
	assert result.steps.len == 0
	assert a.messages.len == 3
	assert a.messages[0].role == 'system'
	assert a.messages[0].content.contains('PLAN mode')
	assert a.messages[1].role == 'user'
	assert a.messages[2].role == 'assistant'
}

fn test_agent_executes_tool_calls_and_continues() {
	dir := agent_temp_dir('tool')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'note.txt')
	os.write_file(path, 'file body') or { panic(err) }

	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_1', 'read', '{"path":"${path}"}'),
			text_reply('the file says file body'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('read it', .build)
	assert result.error == ''
	assert result.steps.len == 1
	assert result.steps[0].tool == 'read'
	assert result.steps[0].result == 'file body'
	assert result.text.contains('file body')
	assert state.calls == 2
	assert a.messages.len == 5
}

fn test_agent_reports_failed_tool_results() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_failed', 'bash', '{"command":"exit 3"}'),
			text_reply('command failed as expected'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 2
	}, fake)

	result := a.run_turn('run a failing command', .build)
	assert result.error == ''
	assert result.steps.len == 1
	assert result.steps[0].result.starts_with('exit code ')
	mut result_event := turn.TurnEvent{}
	for {
		event := a.try_event() or { break }
		if event.kind == .tool_result {
			result_event = event
		}
	}
	assert result_event.failed
	assert result_event.result.starts_with('exit code ')
}

fn test_agent_stops_after_max_steps() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_1', 'bash', '{"command":"echo one"}'),
			tool_reply('call_2', 'bash', '{"command":"echo two"}'),
			tool_reply('call_3', 'bash', '{"command":"echo three"}'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 2
	}, fake)

	result := a.run_turn('loop forever', .build)
	assert result.error.contains('stopped after 2 steps')
	assert state.calls == 2
}

fn test_plan_mode_offers_read_and_bash() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('a plan')]
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)

	_ := a.run_turn('plan it', .plan)
	assert state.tools.len == 1
	assert state.tools[0] == ['read', 'read_skill', 'bash']
}

fn test_plan_mode_executes_read_only_bash() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_plan_bash', 'bash', '{"command":"echo plan-safe"}'),
			text_reply('done'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('inspect it', .plan)
	assert result.error == ''
	assert result.steps.len == 1
	assert result.steps[0].result.trim_space() == 'plan-safe'
}

fn test_plan_mode_refuses_unsafe_bash() {
	dir := agent_temp_dir('plan-bash-gate')
	defer {
		os.rmdir_all(dir) or {}
	}
	sentinel := os.join_path(dir, 'keep.txt')
	os.write_file(sentinel, 'still here') or { panic(err) }

	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_plan_rm', 'bash', '{"command":"rm -rf ${dir}"}'),
			text_reply('I could not run that in plan mode'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('clean up', .plan)
	assert result.steps.len == 1
	assert result.steps[0].result.contains('not allowed')
	assert os.exists(sentinel)
}

fn test_build_mode_offers_all_tools() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)

	_ := a.run_turn('build it', .build)
	assert state.tools.len == 1
	assert state.tools[0] == ['read', 'read_skill', 'write', 'edit', 'bash']
}

fn test_plan_mode_refuses_write_even_if_model_requests_it() {
	dir := agent_temp_dir('plan-gate')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'forbidden.txt')

	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_1', 'write', '{"path":"${path}","content":"nope"}'),
			text_reply('I could not write in plan mode'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('write a file', .plan)
	assert result.steps.len == 1
	assert result.steps[0].result.contains('not available in plan mode')
	assert !os.exists(path)
}

fn test_plan_mode_refuses_edit_even_if_model_requests_it() {
	dir := agent_temp_dir('plan-gate-edit')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'forbidden.txt')
	os.write_file(path, 'original') or { panic(err) }

	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [
			tool_reply('call_1', 'edit', '{"path":"${path}","old_string":"original","new_string":"changed"}'),
			text_reply('I could not edit in plan mode'),
		]
	}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, fake)

	result := a.run_turn('edit a file', .plan)
	assert result.steps.len == 1
	assert result.steps[0].result.contains('not available in plan mode')
	assert os.read_file(path) or { '' } == 'original'
}

fn test_agent_rewrites_system_prompt_when_mode_changes() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('planned'), text_reply('built')]
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)

	_ := a.run_turn('first', .plan)
	assert a.messages[0].content.contains('PLAN mode')
	_ := a.run_turn('second', .build)
	assert a.messages[0].content.contains('BUILD mode')
}

fn test_agent_emits_incremental_events() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:     state
		replies:   [text_reply('hello')]
		emit_text: true
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)

	result := a.run_turn('hi', .plan)
	assert result.text == 'hello'
	mut kinds := []turn.TurnEventKind{}
	for {
		event := a.try_event() or { break }
		kinds << event.kind
	}
	assert kinds == [.thinking, .text_delta, .text_end]
}

fn test_agent_emits_reasoning_delta_before_text() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:     state
		replies:   [text_reply('hello')]
		emit_text: true
		reasoning: 'weighing the options'
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)

	result := a.run_turn('hi', .plan)
	assert result.text == 'hello'
	mut kinds := []turn.TurnEventKind{}
	mut reasoning := []string{}
	for {
		event := a.try_event() or { break }
		kinds << event.kind
		if event.kind == .reasoning_delta {
			reasoning << event.text
		}
	}
	assert kinds == [.thinking, .reasoning_delta, .text_delta, .text_end]
	assert reasoning == ['weighing the options']
	// Reasoning stays out of the resendable history.
	assert a.messages.len == 3
	assert a.messages[2].content == 'hello'
}

fn test_agent_sees_a_steer_before_the_next_request() {
	mut state := &FakeState{}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, FakeChatter{
		state: state
	})
	mut fake := FakeChatter{
		state:         state
		replies:       [text_reply('first'), text_reply('second')]
		steers:        &a.steers
		steer_on_call: 1
	}
	a.chatter = fake

	result := a.run_turn('hi', .build)
	assert result.error == ''
	assert state.calls == 2
	assert a.messages.len == 5
	assert a.messages[3].role == 'user'
	assert a.messages[3].content == 'please stop'
}

fn test_agent_cancels_after_the_model_call() {
	mut state := &FakeState{}
	mut a := make_agent(config.Config{
		max_steps: 3
	}, FakeChatter{
		state: state
	})
	mut fake := FakeChatter{
		state:          state
		replies:        [text_reply('never used')]
		cancel:         &a.cancel
		cancel_on_call: 1
	}
	a.chatter = fake

	result := a.run_turn('hi', .build)
	assert result.error == 'cancelled'
	assert state.calls == 1
}

fn test_agent_has_and_clears_steers() {
	mut a := make_agent(config.Config{
		max_steps: 1
	}, FakeChatter{
		state: &FakeState{}
	})
	assert !a.has_steers()
	a.add_steer('hello')
	assert a.has_steers()
	a.clear_steers()
	assert !a.has_steers()
}

fn test_clear_history_drops_messages_and_steers() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('hello back')]
	}
	mut a := make_agent(config.Config{
		max_steps: 1
	}, fake)
	_ := a.run_turn('hi', .build)
	assert a.messages.len > 0
	a.add_steer('late')
	assert a.has_steers()
	a.add_shell_context('ls', 'a.txt', 0, false)
	assert a.pending_context_len() == 1

	a.clear_history()
	assert a.history_len() == 0
	assert a.messages.len == 0
	assert !a.has_steers()
	assert a.pending_context_len() == 0
	assert !a.is_cancelled()
}
