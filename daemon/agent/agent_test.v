module agent

import config
import provider
import store

fn test_system_prompt_contains_protocol() {
	assert system_prompt.starts_with("You are Vale, the user's personal assistant.")
	assert system_prompt.contains('Scale the protocol below to the task')
	assert system_prompt.contains('## Problem-Solving Protocol')
	assert system_prompt.contains('### 1. Understand the Problem')
	assert system_prompt.contains('### 2. Investigate Before Acting')
	assert system_prompt.contains('### 3. Choose an Approach')
	assert system_prompt.contains('### 4. Execute')
	assert system_prompt.contains('### 5. Verify')
	assert system_prompt.contains('### 6. Adapt')
	assert system_prompt.contains('### 7. Communicate Results')
	assert system_prompt.contains('### Core Principles')
	assert system_prompt.contains("Success means the user's actual problem is solved")
}

fn test_system_prompt_keeps_vale_constraints() {
	assert system_prompt.contains("require the user's approval before they run")
	assert system_prompt.contains('`error:` is a failure')
	assert system_prompt.contains('needs approval; if you cannot verify, say so')
	assert system_prompt.contains('never claim to have done something you did not do')
}

fn test_build_messages_prepends_protocol_and_appends_facts() {
	st := store.open_store(':memory:') or { panic('store: ${err.msg()}') }
	c := st.create_conversation('hello', '/tmp') or { panic('conversation: ${err.msg()}') }
	st.upsert_fact('timezone', 'Europe/Berlin') or { panic('fact: ${err.msg()}') }
	mut a := new_agent(st, config.Config{}, '')
	msgs := a.build_messages(store.Run{ convo: c.id }) or { panic('messages: ${err.msg()}') }
	assert msgs.len >= 1
	assert msgs[0].role == 'system'
	assert msgs[0].content.starts_with("You are Vale, the user's personal assistant.")
	assert msgs[0].content.contains('## Problem-Solving Protocol')
	assert msgs[0].content.contains('Facts about the user:')
	assert msgs[0].content.contains('- timezone: Europe/Berlin')
}

fn test_steer_queue_roundtrip() {
	st := store.open_store(':memory:') or { panic('store: ${err.msg()}') }
	defer { st.close() or {} }
	c := st.create_conversation('steer', '/tmp') or { panic('conversation: ${err.msg()}') }
	run := st.create_run('', c.id, 'chat', 'hello') or { panic('run: ${err.msg()}') }
	mut a := new_agent(st, config.Config{}, '')
	// Unregistered runs cannot be steered.
	assert !a.steer(run.id, 'too early')
	q := a.register_steer(run.id)
	assert a.steer(run.id, 'first steer')
	assert a.steer(run.id, 'second steer')
	assert q.len() == 2
	assert a.drain_steers(run, q)
	msgs := st.messages_for(c.id) or { panic('messages: ${err.msg()}') }
	assert msgs.len == 2
	assert msgs[0].role == 'user' && msgs[0].content == 'first steer'
	assert msgs[1].role == 'user' && msgs[1].content == 'second steer'
	events, _ := st.events_after(0, 10) or { panic('events: ${err.msg()}') }
	assert events.len == 2 && events[0].kind == 'steer' && events[1].text == 'second steer'
	// Empty drain reports nothing new.
	assert !a.drain_steers(run, q)
	a.unregister_steer(run.id)
	assert !a.steer(run.id, 'too late')
}

fn test_process_pending_records_tool_start_and_result() {
	st := store.open_store(':memory:') or { panic('store: ${err.msg()}') }
	defer { st.close() or {} }
	c := st.create_conversation('tools', '/tmp') or { panic('conversation: ${err.msg()}') }
	run := st.create_run('', c.id, 'chat', 'remember this') or { panic('run: ${err.msg()}') }
	mut a := new_agent(st, config.Config{}, '')
	pending := PendingCall{
		calls: [
			provider.ToolCall{
				id:       'call_1'
				function: provider.FunctionCall{
					name:      'remember_fact'
					arguments: '{"key":"color","value":"blue"}'
				}
			},
		]
		index: 0
	}
	disposition := a.process_pending(run, pending, -1)
	assert disposition == 'done'
	events, _ := st.events_after(0, 10) or { panic('events: ${err.msg()}') }
	assert events.len == 2
	assert events[0].kind == 'tool_start'
	assert events[0].text.starts_with('remember_fact: ')
	assert events[1].kind == 'tool_result'
	assert events[1].text.starts_with('remember_fact: remembered: color')
	facts := st.list_facts() or { panic('facts: ${err.msg()}') }
	assert facts.len == 1 && facts[0].value == 'blue'
}
