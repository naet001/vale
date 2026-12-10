module client

import os
import time

fn test_live_events_long_poll() {
	if os.getenv('VALE_LIVE_TEST') == '' {
		return
	}
	cl := new_client_at(os.getenv('VALE_DAEMON_ADDR'), os.getenv('VALE_DAEMON_TOKEN'))
	started := time.now()
	events, head := cl.events(999999999, 200, 2000) or {
		assert false, err.msg()
		return
	}
	assert events.len == 0
	elapsed := time.now().unix_milli() - started.unix_milli()
	assert elapsed >= 1500
	assert head >= 0
	_ = events
}
