module server

import agent
import config
import json2
import net
import net.http
import os
import provider
import session
import time
import turn
import wire

struct FakeChatter {
	reply string
}

fn (mut f FakeChatter) chat(_ []provider.ChatMessage, _ []provider.ToolDef, events chan turn.TurnEvent, _ &turn.CancelToken) !provider.ChatMessage {
	events <- turn.TurnEvent{
		kind: .text_delta
		text: f.reply
	}
	return provider.ChatMessage{
		role:    'assistant'
		content: f.reply
	}
}

fn free_port() int {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	addr := listener.addr() or { panic(err) }
	port := int(addr.port() or { panic(err) })
	listener.close()
	return port
}

fn temp_workspace(name string) string {
	dir := os.join_path(os.temp_dir(), 'vale-server-${name}-${time.now().unix_nano()}')
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn authed_get(url string, token string) http.Response {
	mut req := http.new_request(.get, url, '')
	if token != '' {
		req.header.add_custom('Authorization', 'Bearer ${token}') or { panic(err) }
	}
	return req.do() or { panic(err) }
}

fn authed_post(url string, token string, body string) http.Response {
	mut req := http.new_request(.post, url, body)
	req.header.add_custom('Content-Type', 'application/json') or { panic(err) }
	if token != '' {
		req.header.add_custom('Authorization', 'Bearer ${token}') or { panic(err) }
	}
	return req.do() or { panic(err) }
}

fn wait_health(base string) {
	deadline := time.now().unix_milli() + 10000
	for time.now().unix_milli() < deadline {
		res := http.get('${base}/healthz') or {
			time.sleep(50 * time.millisecond)
			continue
		}
		if res.status_code == 200 {
			return
		}
		time.sleep(50 * time.millisecond)
	}
	panic('server did not become healthy at ${base}')
}

fn test_daemon_http_session_lifecycle() {
	dir := temp_workspace('lifecycle')
	defer {
		os.rmdir_all(dir) or {}
	}
	port := free_port()
	base := 'http://127.0.0.1:${port}'
	cfg := config.Config{
		max_steps: 10
	}
	factory := fn (c config.Config, ws string) agent.Agent {
		return agent.new_agent_with_chatter(c, ws, FakeChatter{
			reply: 'hello from fake'
		})
	}
	mut mgr := session.new_manager_with_factory(cfg, factory)
	token := 'test-token'
	mut srv := new_server(mgr, token, '127.0.0.1:${port}')
	spawn srv.listen()
	wait_health(base)

	// unauthenticated request is rejected; /healthz stays open
	denied := http.get('${base}/v1/sessions') or { panic(err) }
	assert denied.status_code == 401

	created := authed_post('${base}/v1/sessions', token,
		json2.encode(wire.CreateSessionRequest{
			workspace: dir
		}))
	assert created.status_code == 201
	info := json2.decode[wire.SessionInfo](created.body) or { panic(err) }
	assert info.workspace == os.real_path(dir)
	assert info.state == 'idle'

	turned := authed_post('${base}/v1/sessions/${info.id}/turns', token,
		json2.encode(wire.TurnRequest{
			text: 'hello daemon'
		}))
	assert turned.status_code == 202
	accepted := json2.decode[wire.TurnAccepted](turned.body) or { panic(err) }
	assert accepted.turn_id != ''

	// poll events (after=0 with a long wait) until the turn completes
	mut completed := false
	mut after := i64(0)
	deadline := time.now().unix_milli() + 10000
	for time.now().unix_milli() < deadline && !completed {
		res := authed_get('${base}/v1/sessions/${info.id}/events?after=${after}&wait_ms=2000',
			token)
		assert res.status_code == 200
		events_resp := json2.decode[wire.EventsResponse](res.body) or { panic(err) }
		for ev in events_resp.events {
			after = ev.seq
			if ev.kind == wire.kind_turn_completed {
				completed = true
			}
			if ev.kind == wire.kind_text_delta {
				assert ev.text == 'hello from fake'
			}
		}
	}
	assert completed

	state_res := authed_get('${base}/v1/sessions/${info.id}', token)
	assert state_res.status_code == 200
	state := json2.decode[wire.SessionInfo](state_res.body) or { panic(err) }
	assert state.state == 'idle'

	// replay from an old seq yields only newer events, in order
	replay := authed_get('${base}/v1/sessions/${info.id}/events?after=1', token)
	assert replay.status_code == 200
	replay_resp := json2.decode[wire.EventsResponse](replay.body) or { panic(err) }
	assert replay_resp.events.len > 0
	assert replay_resp.events[0].seq == 2

	unknown := authed_get('${base}/v1/sessions/ses_missing', token)
	assert unknown.status_code == 404

	mut del_req := http.new_request(.delete, '${base}/v1/sessions/${info.id}', '')
	del_req.header.add_custom('Authorization', 'Bearer ${token}') or { panic(err) }
	deleted := del_req.do() or { panic(err) }
	assert deleted.status_code == 200

	gone := authed_get('${base}/v1/sessions/${info.id}', token)
	assert gone.status_code == 404

	srv.stop()
}
