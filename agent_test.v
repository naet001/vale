module main

import os
import time

struct FakeState {
mut:
	calls int
	tools [][]string
}

struct FakeChatter {
mut:
	state          &FakeState
	replies        []ChatMessage
	steers         &SteerQueue = unsafe { nil }
	steer_on_call  int
	cancel         &CancelToken = unsafe { nil }
	cancel_on_call int
	emit_text      bool
	reasoning      string
}

fn (mut f FakeChatter) chat(_ []ChatMessage, tools []ToolDef, events chan TurnEvent, _ &CancelToken) !ChatMessage {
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
		events <- TurnEvent{
			kind: .reasoning_delta
			text: f.reasoning
		}
	}
	if f.emit_text && reply.content != '' {
		events <- TurnEvent{
			kind: .text_delta
			text: reply.content
		}
	}
	return reply
}

fn make_agent(cfg Config, chatter Chatter) Agent {
	return Agent{
		cfg:     cfg
		chatter: chatter
		events:  chan TurnEvent{cap: 256}
	}
}

fn agent_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-agent-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn text_reply(content string) ChatMessage {
	return ChatMessage{
		role:    'assistant'
		content: content
	}
}

fn tool_reply(id string, name string, arguments string) ChatMessage {
	return ChatMessage{
		role:       'assistant'
		tool_calls: [
			ToolCall{
				id:       id
				typ:      'function'
				function: FunctionCall{
					name:      name
					arguments: arguments
				}
			},
		]
	}
}

fn test_agent_returns_plain_reply() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('hello back')]
	}
	mut agent := make_agent(Config{
		max_steps: 3
	}, fake)

	result := agent.run_turn('hi', .plan)
	assert result.error == ''
	assert result.text == 'hello back'
	assert result.steps.len == 0
	assert agent.messages.len == 3
	assert agent.messages[0].role == 'system'
	assert agent.messages[1].role == 'user'
	assert agent.messages[2].role == 'assistant'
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
	mut agent := make_agent(Config{
		max_steps: 3
	}, fake)

	result := agent.run_turn('read it', .build)
	assert result.error == ''
	assert result.steps.len == 1
	assert result.steps[0].tool == 'read'
	assert result.steps[0].result == 'file body'
	assert result.text.contains('file body')
	assert state.calls == 2
	assert agent.messages.len == 5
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
	mut agent := make_agent(Config{
		max_steps: 2
	}, fake)

	result := agent.run_turn('loop forever', .build)
	assert result.error.contains('stopped after 2 steps')
	assert state.calls == 2
}

fn test_plan_mode_offers_only_read() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('a plan')]
	}
	mut agent := make_agent(Config{
		max_steps: 1
	}, fake)

	_ := agent.run_turn('plan it', .plan)
	assert state.tools.len == 1
	assert state.tools[0] == ['read']
}

fn test_build_mode_offers_all_tools() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('done')]
	}
	mut agent := make_agent(Config{
		max_steps: 1
	}, fake)

	_ := agent.run_turn('build it', .build)
	assert state.tools.len == 1
	assert state.tools[0] == ['read', 'write', 'bash']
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
	mut agent := make_agent(Config{
		max_steps: 3
	}, fake)

	result := agent.run_turn('write a file', .plan)
	assert result.steps.len == 1
	assert result.steps[0].result.contains('not available in plan mode')
	assert !os.exists(path)
}

fn test_agent_rewrites_system_prompt_when_mode_changes() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:   state
		replies: [text_reply('planned'), text_reply('built')]
	}
	mut agent := make_agent(Config{
		max_steps: 1
	}, fake)

	_ := agent.run_turn('first', .plan)
	assert agent.messages[0].content.contains('PLAN mode')
	_ := agent.run_turn('second', .build)
	assert agent.messages[0].content.contains('BUILD mode')
}

fn test_agent_emits_incremental_events() {
	mut state := &FakeState{}
	mut fake := FakeChatter{
		state:     state
		replies:   [text_reply('hello')]
		emit_text: true
	}
	mut agent := make_agent(Config{
		max_steps: 1
	}, fake)

	result := agent.run_turn('hi', .plan)
	assert result.text == 'hello'
	mut kinds := []TurnEventKind{}
	for {
		event := agent.try_event() or { break }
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
	mut agent := make_agent(Config{
		max_steps: 1
	}, fake)

	result := agent.run_turn('hi', .plan)
	assert result.text == 'hello'
	mut kinds := []TurnEventKind{}
	mut reasoning := []string{}
	for {
		event := agent.try_event() or { break }
		kinds << event.kind
		if event.kind == .reasoning_delta {
			reasoning << event.text
		}
	}
	assert kinds == [.thinking, .reasoning_delta, .text_delta, .text_end]
	assert reasoning == ['weighing the options']
	// Reasoning stays out of the resendable history.
	assert agent.messages.len == 3
	assert agent.messages[2].content == 'hello'
}

fn test_agent_sees_a_steer_before_the_next_request() {
	mut state := &FakeState{}
	mut agent := make_agent(Config{
		max_steps: 3
	}, FakeChatter{
		state: state
	})
	mut fake := FakeChatter{
		state:         state
		replies:       [text_reply('first'), text_reply('second')]
		steers:        &agent.steers
		steer_on_call: 1
	}
	agent.chatter = fake

	result := agent.run_turn('hi', .build)
	assert result.error == ''
	assert state.calls == 2
	assert agent.messages.len == 5
	assert agent.messages[3].role == 'user'
	assert agent.messages[3].content == 'please stop'
}

fn test_agent_cancels_after_the_model_call() {
	mut state := &FakeState{}
	mut agent := make_agent(Config{
		max_steps: 3
	}, FakeChatter{
		state: state
	})
	mut fake := FakeChatter{
		state:          state
		replies:        [text_reply('never used')]
		cancel:         &agent.cancel
		cancel_on_call: 1
	}
	agent.chatter = fake

	result := agent.run_turn('hi', .build)
	assert result.error == 'cancelled'
	assert state.calls == 1
}

fn test_agent_has_and_clears_steers() {
	mut agent := make_agent(Config{
		max_steps: 1
	}, FakeChatter{
		state: &FakeState{}
	})
	assert !agent.has_steers()
	agent.add_steer('hello')
	assert agent.has_steers()
	agent.clear_steers()
	assert !agent.has_steers()
}
