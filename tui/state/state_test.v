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

fn test_active_run_detection() {
	mut s := new_state()
	s.apply_event(ev(1, 'run_1', 'conv_1', 'run_started', ''))
	assert s.convo_has_active_run('conv_1')
	assert !s.convo_has_active_run('conv_2')
	s.apply_event(ev(2, 'run_1', 'conv_1', 'run_completed', 'done'))
	assert !s.convo_has_active_run('conv_1')
}
