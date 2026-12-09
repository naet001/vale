module session

import agent
import config
import os
import provider
import time
import turn
import wire

struct FakeChatter {
	reply string
}

fn (mut f FakeChatter) chat(_ []provider.ChatMessage, _ []provider.ToolDef, events chan turn.TurnEvent, _ &turn.CancelToken) !provider.ChatMessage {
	events <- turn.TurnEvent{
		kind: .thinking
	}
	events <- turn.TurnEvent{
		kind: .text_delta
		text: f.reply
	}
	events <- turn.TurnEvent{
		kind: .text_end
	}
	return provider.ChatMessage{
		role:    'assistant'
		content: f.reply
	}
}

fn fake_factory() AgentFactory {
	return fn (cfg config.Config, ws string) agent.Agent {
		return agent.new_agent_with_chatter(cfg, ws, FakeChatter{
			reply: 'fake reply'
		})
	}
}

fn fake_cfg() config.Config {
	return config.Config{
		max_steps: 10
	}
}

fn temp_workspace(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-session-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn wait_for_head(mut m Manager, id string, want_seq i64, timeout_ms int) wire.EventsResponse {
	deadline := time.now().unix_milli() + timeout_ms
	for time.now().unix_milli() < deadline {
		resp := m.events_after(id, 0, 0) or { panic(err) }
		if resp.head_seq >= want_seq {
			return resp
		}
		time.sleep(10 * time.millisecond)
	}
	resp := m.events_after(id, 0, 0) or { panic(err) }
	return resp
}

fn test_create_and_run_turn_streams_sequenced_events() {
	dir := temp_workspace('turn')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut m := new_manager_with_factory(fake_cfg(), fake_factory())
	info := m.create(wire.CreateSessionRequest{
		workspace: dir
	}) or { panic(err) }
	assert info.state == 'idle'
	assert info.workspace == os.real_path(dir)

	accepted := m.start_turn(info.id, wire.TurnRequest{
		text: 'hello'
	}) or { panic(err) }
	assert accepted.ok
	assert accepted.turn_id != ''

	resp := wait_for_head(mut m, info.id, 5, 5000)
	mut kinds := []string{}
	for ev in resp.events {
		kinds << ev.kind
		assert ev.seq == resp.events.index(ev) + 1
		assert ev.session_id == info.id
	}
	assert kinds.contains(wire.kind_user_message)
	assert kinds.contains(wire.kind_turn_started)
	assert kinds.contains(wire.kind_text_delta)
	assert kinds.contains(wire.kind_turn_completed)
	// lifecycle completion is the final event, after streamed deltas
	assert resp.events.last().kind == wire.kind_turn_completed

	after := m.events_after(info.id, 2, 0) or { panic(err) }
	assert after.events.len > 0
	assert after.events[0].seq == 3

	state := m.get(info.id) or { panic(err) }
	assert state.state == 'idle'
	assert state.active_turn_id == ''
}

fn test_second_turn_and_steer_guards() {
	dir := temp_workspace('guards')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut m := new_manager_with_factory(fake_cfg(), fake_factory())
	info := m.create(wire.CreateSessionRequest{
		workspace: dir
	}) or { panic(err) }

	mut steer_msg := ''
	m.steer(info.id, 'too soon') or { steer_msg = err.msg() }
	assert steer_msg.starts_with('conflict:')

	m.start_turn(info.id, wire.TurnRequest{
		text: 'hi'
	}) or { panic(err) }
	mut second_msg := ''
	m.start_turn(info.id, wire.TurnRequest{
		text: 'again'
	}) or { second_msg = err.msg() }
	// may or may not still be running depending on timing; if accepted the
	// first turn must have completed, so wait for idle either way
	assert second_msg == '' || second_msg.starts_with('conflict:')
	_ := wait_for_head(mut m, info.id, 5, 5000)
}

fn test_shell_context_and_clear() {
	dir := temp_workspace('shell')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut m := new_manager_with_factory(fake_cfg(), fake_factory())
	info := m.create(wire.CreateSessionRequest{
		workspace: dir
	}) or { panic(err) }

	shell_acc := m.start_shell(info.id, wire.ShellRequest{
		command:         'echo from-shell'
		include_context: true
	}) or { panic(err) }
	assert shell_acc.ok

	resp := wait_for_head(mut m, info.id, 3, 5000)
	mut saw_result := false
	for ev in resp.events {
		if ev.kind == wire.kind_shell_result {
			saw_result = true
			assert ev.exit_code == 0
			assert ev.result.contains('from-shell')
		}
	}
	assert saw_result

	// shell context was queued into the agent for the next turn
	accepted := m.start_turn(info.id, wire.TurnRequest{
		text: 'next'
	}) or { panic(err) }
	assert accepted.ok
	final := wait_for_head(mut m, info.id, 8, 5000)
	assert final.events.last().kind == wire.kind_turn_completed
		|| final.head_seq >= 8

	clear := m.clear(info.id) or { panic(err) }
	assert clear.ok
}

fn test_unknown_session_and_bad_workspace_errors() {
	dir := temp_workspace('errors')
	defer {
		os.rmdir_all(dir) or {}
	}
	mut m := new_manager_with_factory(fake_cfg(), fake_factory())
	mut get_msg := ''
	m.get('ses_nope') or { get_msg = err.msg() }
	assert get_msg.starts_with('not_found:')
	mut bad_msg := ''
	m.create(wire.CreateSessionRequest{
		workspace: os.join_path(dir, 'missing-subdir')
	}) or { bad_msg = err.msg() }
	assert bad_msg.starts_with('invalid:')
}

fn test_resolve_text_refs_against_workspace() {
	dir := temp_workspace('refs')
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'note.txt'), 'n') or { panic(err) }
	mut m := new_manager_with_factory(fake_cfg(), fake_factory())
	_, file_refs := resolve_text_refs('look at @note.txt and @../escape.txt',
		m.registry, dir)
	assert file_refs == ['note.txt']
}
