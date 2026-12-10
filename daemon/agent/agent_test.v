module agent

import config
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
