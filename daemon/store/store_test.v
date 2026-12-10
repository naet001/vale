module store

fn test_conversation_messages_facts() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	c := st.create_conversation('hello', '/home/u/proj') or {
		assert false, err.msg()
		return
	}
	assert c.id.len > 0
	assert c.cwd == '/home/u/proj'
	st.add_message(c.id, 'user', 'hi there', '', '') or {
		assert false, err.msg()
		return
	}
	msgs := st.messages_for(c.id) or {
		assert false, err.msg()
		return
	}
	assert msgs.len == 1
	assert msgs[0].role == 'user'
	assert msgs[0].content == 'hi there'
	assert st.conversation_exists(c.id)
	assert !st.conversation_exists('nope')

	st.upsert_fact('timezone', 'Europe/Berlin') or {
		assert false, err.msg()
		return
	}
	st.upsert_fact('timezone', 'UTC') or {
		assert false, err.msg()
		return
	}
	facts := st.list_facts() or {
		assert false, err.msg()
		return
	}
	assert facts.len == 1
	assert facts[0].value == 'UTC'
	st.delete_fact('timezone') or {
		assert false, err.msg()
		return
	}
	assert (st.list_facts() or {
		assert false, err.msg()
		return
	}).len == 0
	st.close() or {}
}

fn test_run_lifecycle_and_claim_order() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	c := st.create_conversation('t', '') or {
		assert false, err.msg()
		return
	}
	r1 := st.create_run('', c.id, 'chat', 'one') or {
		assert false, err.msg()
		return
	}
	r2 := st.create_run('', c.id, 'chat', 'two') or {
		assert false, err.msg()
		return
	}
	claimed := st.claim_next_run() or {
		assert false, err.msg()
		return
	}
	assert claimed.id == r1.id
	assert claimed.state == 'running'
	claimed2 := st.claim_next_run() or {
		assert false, err.msg()
		return
	}
	assert claimed2.id == r2.id
	if _ := st.claim_next_run() {
		assert false, 'expected empty claim'
	}
	st.finish_run(r1.id, 'completed', 'done', '') or {
		assert false, err.msg()
		return
	}
	got := st.get_run(r1.id) or {
		assert false, err.msg()
		return
	}
	assert got.state == 'completed'
	assert got.result == 'done'
	st.close() or {}
}

fn test_approval_expiry() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	c := st.create_conversation('t', '') or {
		assert false, err.msg()
		return
	}
	r := st.create_run('', c.id, 'chat', 'p') or {
		assert false, err.msg()
		return
	}
	st.park_run(r.id, '{"calls":[],"index":0}', 1000) or {
		assert false, err.msg()
		return
	}
	expired := st.expire_approvals(2000) or {
		assert false, err.msg()
		return
	}
	assert expired.len == 1
	got := st.get_run(r.id) or {
		assert false, err.msg()
		return
	}
	assert got.state == 'approval_timeout'
	assert got.pending == ''
	// Already expired runs are not returned again.
	again := st.expire_approvals(3000) or {
		assert false, err.msg()
		return
	}
	assert again.len == 0
	st.close() or {}
}

fn test_schedules_due() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	c := st.create_conversation('t', '') or {
		assert false, err.msg()
		return
	}
	sch := st.create_schedule('n', '0 9 * * *', 'p', c.id, 5000) or {
		assert false, err.msg()
		return
	}
	assert (st.due_schedules(4999) or {
		assert false, err.msg()
		return
	}).len == 0
	due := st.due_schedules(5000) or {
		assert false, err.msg()
		return
	}
	assert due.len == 1
	assert due[0].id == sch.id
	st.advance_schedule(sch.id, 9000, 5000) or {
		assert false, err.msg()
		return
	}
	assert (st.due_schedules(5000) or {
		assert false, err.msg()
		return
	}).len == 0
	st.close() or {}
}

fn test_events_after() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	st.record_event('run_1', 'run_queued', 'a') or {
		assert false, err.msg()
		return
	}
	st.record_event('run_1', 'text_delta', 'b') or {
		assert false, err.msg()
		return
	}
	events, head := st.events_after(0, 10) or {
		assert false, err.msg()
		return
	}
	assert events.len == 2
	assert head == 2
	events2, _ := st.events_after(2, 10) or {
		assert false, err.msg()
		return
	}
	assert events2.len == 0
	st.close() or {}
}

fn test_doctor_stats_counts() {
	mut st := open_store(':memory:') or {
		assert false, err.msg()
		return
	}
	st.create_conversation('a', '/x') or {
		assert false, err.msg()
		return
	}
	stats := st.doctor_stats() or {
		assert false, err.msg()
		return
	}
	assert stats.conversations == 1
	assert stats.schema_version == 2
	st.close() or {}
}
