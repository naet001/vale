module state

import tui.client

fn ev(seq i64, run string, convo string, kind string, text string) client.Event {
	return client.Event{
		seq:   seq
		run:   run
		convo: convo
		kind:  kind
		text:  text
	}
}

fn test_streaming_then_completed() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'run_started', 'hi'))
	s.apply_event(ev(2, 'run_1', 'conv_1', 'text_delta', 'Hel'))
	s.apply_event(ev(3, 'run_1', 'conv_1', 'text_delta', 'lo'))
	assert s.stream_for('conv_1') == 'Hello'
	s.apply_event(ev(4, 'run_1', 'conv_1', 'run_completed', 'Hello'))
	assert s.stream_for('conv_1') == ''
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	assert blocks[0].kind == .assistant
	assert blocks[0].text == 'Hello'
	assert s.last_seq == 4
}

fn test_approval_lifecycle() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'approval_requested', 'bash: ls'))
	run_id, text := s.pending_approval_for('conv_1')
	assert run_id == 'run_1'
	assert text == 'bash: ls'
	s.apply_event(ev(2, 'run_1', 'conv_1', 'approval_granted', ''))
	run_id2, _ := s.pending_approval_for('conv_1')
	assert run_id2 == ''
}

fn test_remote_run_queued_adds_user_block_once() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_9', 'conv_9', 'run_queued', 'morning brief'))
	s.apply_event(ev(2, 'run_9', 'conv_9', 'run_queued', 'morning brief'))
	blocks := s.blocks_for('conv_9')
	assert blocks.len == 1
	assert blocks[0].kind == .user
}

fn test_tool_result_block() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'tool_result', 'read: file contents'))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	assert blocks[0].kind == .tool
}

fn test_set_messages_replaces_history() {
	mut s := new_state()
	s.set_messages('conv_1', [
		client.Message{ role: 'user', content: 'q' },
		client.Message{ role: 'assistant', content: 'a' },
	])
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 2
	assert blocks[0].text == 'q'
	assert blocks[1].kind == .assistant
}

fn test_set_conversations_does_not_pick_active() {
	mut s := new_state()
	s.set_conversations([
		client.Conversation{ id: 'a', cwd: '/proj' },
	])
	// Startup freshness: loading the list must not resume a conversation.
	assert s.active == ''
}

fn test_conversations_for_cwd() {
	mut s := new_state()
	s.set_conversations([
		client.Conversation{ id: 'a', cwd: '/proj' },
		client.Conversation{ id: 'b', cwd: '/other' },
		client.Conversation{ id: 'c', cwd: '' },
	])
	here := s.conversations_for_cwd('/proj', false)
	assert here.len == 1
	assert here[0].id == 'a'
	all := s.conversations_for_cwd('/proj', true)
	assert all.len == 3
	assert s.conversations_for_cwd('/nowhere', false).len == 0
}

fn test_remove_last_user() {
	mut s := new_state()
	s.add_local_user('c1', 'keep me')
	s.add_local_user('c1', 'failed send')
	s.add_local_user('c1', 'failed send')
	s.remove_last_user('c1', 'failed send')
	blocks := s.blocks_for('c1')
	assert blocks.len == 2
	assert blocks[1].text == 'failed send'
	s.remove_last_user('c1', 'failed send')
	s.remove_last_user('c1', 'not there')
	blocks2 := s.blocks_for('c1')
	assert blocks2.len == 1
	assert blocks2[0].text == 'keep me'
	// Missing conversations are a no-op.
	s.remove_last_user('nope', 'x')
}

fn ev_ts(seq i64, run string, convo string, kind string, text string, ts i64) client.Event {
	return client.Event{
		seq:   seq
		run:   run
		convo: convo
		kind:  kind
		text:  text
		ts:    ts
	}
}

fn test_tool_start_then_result_pairs_block() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'tool_start', 'read: {"path":"main.v"}'))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	assert blocks[0].kind == .tool
	assert blocks[0].tool_name == 'read'
	assert blocks[0].tool_args == '{"path":"main.v"}'
	assert blocks[0].tool_status == .running
	s.apply_event(ev(2, 'run_1', 'conv_1', 'tool_result', 'read: module main'))
	blocks2 := s.blocks_for('conv_1')
	assert blocks2.len == 1
	assert blocks2[0].text == 'module main'
	assert blocks2[0].tool_status == .success
}

fn test_tool_result_error_is_failure() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'tool_start', 'bash: {"command":"ls"}'))
	s.apply_event(ev(2, 'run_1', 'conv_1', 'tool_result', 'bash: error: boom'))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	assert blocks[0].tool_status == .failure
}

fn test_thinking_collapses_to_thought_for() {
	mut s := new_state()
	s.apply_event(ev_ts(1, 'run_1', 'conv_1', 'thinking', '', 1000))
	s.apply_event(ev_ts(2, 'run_1', 'conv_1', 'reasoning_delta', '', 1500))
	s.apply_event(ev_ts(3, 'run_1', 'conv_1', 'text_delta', 'hi', 13000))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	assert blocks[0].kind == .thinking
	assert blocks[0].text == 'Thought for 12s'
}

fn test_thinking_without_reasoning_leaves_no_block() {
	mut s := new_state()
	s.apply_event(ev_ts(1, 'run_1', 'conv_1', 'thinking', '', 1000))
	s.apply_event(ev_ts(2, 'run_1', 'conv_1', 'text_delta', 'hi', 3000))
	assert s.blocks_for('conv_1').len == 0
	s.apply_event(ev_ts(3, 'run_1', 'conv_1', 'run_completed', 'hi', 3500))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1 && blocks[0].kind == .assistant
}

fn test_steer_event_dedupes_optimistic_echo() {
	mut s := new_state()
	s.add_local_user('conv_1', 'also do X')
	s.apply_event(ev(1, 'run_1', 'conv_1', 'steer', 'also do X'))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 1
	// A steer with no local echo (another front-end) still shows.
	s.apply_event(ev(2, 'run_1', 'conv_1', 'steer', 'curl -s localhost'))
	blocks2 := s.blocks_for('conv_1')
	assert blocks2.len == 2 && blocks2[1].text == 'curl -s localhost'
}

fn test_toggle_tool() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'tool_start', 'read: {}'))
	assert s.toggle_tool('conv_1', 0)
	assert s.blocks_for('conv_1')[0].expanded
	assert s.toggle_tool('conv_1', 0)
	assert !s.blocks_for('conv_1')[0].expanded
	assert !s.toggle_tool('conv_1', 9)
	assert !s.toggle_tool('nope', 0)
}

fn test_active_run_for_prefers_running() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_q', 'conv_1', 'run_queued', 'first'))
	s.apply_event(ev(2, 'run_r', 'conv_1', 'run_started', ''))
	r := s.active_run_for('conv_1') or { panic('expected active run') }
	assert r.id == 'run_r'
	s.apply_event(ev(3, 'run_r', 'conv_1', 'run_completed', 'done'))
	r2 := s.active_run_for('conv_1') or { panic('queued run still active') }
	assert r2.id == 'run_q'
	assert s.active_run_for('conv_x') == none
}

fn test_set_messages_pairs_tool_calls_and_results() {
	mut s := new_state()
	s.set_messages('conv_1', [
		client.Message{ role: 'user', content: 'q' },
		client.Message{
			role:       'assistant'
			content:    ''
			tool_calls: '[{"id":"call_1","type":"function","function":{"name":"read","arguments":"{\\"path\\":\\"a.v\\"}"}}]'
		},
		client.Message{ role: 'tool', content: 'file body', tool_call_id: 'call_1' },
		client.Message{ role: 'assistant', content: 'done' },
	])
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 3
	assert blocks[0].kind == .user
	assert blocks[1].kind == .tool
	assert blocks[1].tool_name == 'read'
	assert blocks[1].text == 'file body'
	assert blocks[1].tool_status == .success
	assert blocks[2].kind == .assistant && blocks[2].text == 'done'
}

fn test_add_local_run_registers_for_steering() {
	mut s := new_state()
	s.add_local_run('conv_1', 'run_local')
	r := s.active_run_for('conv_1') or { panic('expected local run') }
	assert r.id == 'run_local' && r.state == 'running'
	// Events still drive the state machine after local registration.
	s.apply_event(ev(1, 'run_local', 'conv_1', 'run_queued', 'hi'))
	assert s.run_for('run_local') or { panic('run missing') }.state == 'queued'
	s.apply_event(ev(2, 'run_local', 'conv_1', 'run_started', ''))
	assert s.run_for('run_local') or { panic('run missing') }.state == 'running'
	s.apply_event(ev(3, 'run_local', 'conv_1', 'run_completed', 'done'))
	assert s.active_run_for('conv_1') == none
}

fn test_stream_flushed_before_tool_and_steer() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'text_delta', 'pre-tool text'))
	s.apply_event(ev(2, 'run_1', 'conv_1', 'tool_start', 'read: {"path":"a.v"}'))
	blocks := s.blocks_for('conv_1')
	assert blocks.len == 2
	assert blocks[0].kind == .assistant && blocks[0].text == 'pre-tool text'
	assert blocks[1].kind == .tool
	// Steer flushes the next streamed segment before the user block.
	s.apply_event(ev(3, 'run_1', 'conv_1', 'tool_result', 'read: body'))
	s.apply_event(ev(4, 'run_1', 'conv_1', 'text_delta', 'post-tool text'))
	s.apply_event(ev(5, 'run_1', 'conv_1', 'steer', 'and this too'))
	s.apply_event(ev(6, 'run_1', 'conv_1', 'run_completed', 'final answer'))
	blocks2 := s.blocks_for('conv_1')
	assert blocks2.len == 5
	assert blocks2[2].kind == .assistant && blocks2[2].text == 'post-tool text'
	assert blocks2[3].kind == .user && blocks2[3].text == 'and this too'
	assert blocks2[4].kind == .assistant && blocks2[4].text == 'final answer'
}

fn test_active_run_detection() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'run_started', ''))
	assert s.convo_has_active_run('conv_1')
	assert !s.convo_has_active_run('conv_2')
	s.apply_event(ev(2, 'run_1', 'conv_1', 'run_completed', 'done'))
	assert !s.convo_has_active_run('conv_1')
}
