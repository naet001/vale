module provider

import turn

fn test_retryable_status_matches_rate_limit_and_unavailable() {
	assert retryable_status(429)
	assert retryable_status(503)
	assert !retryable_status(400)
	assert !retryable_status(401)
	assert !retryable_status(500)
	assert !retryable_status(502)
	assert !retryable_status(504)
}

fn test_retry_delay_grows_exponentially_and_caps() {
	assert retry_delay_ms(0, '') == 1_000
	assert retry_delay_ms(1, '') == 2_000
	assert retry_delay_ms(2, '') == 4_000
	assert retry_delay_ms(3, '') == 8_000
	assert retry_delay_ms(10, '') == retry_max_delay_ms
}

fn test_retry_after_seconds_overrides_backoff_and_caps() {
	assert retry_delay_ms(0, '7') == 7_000
	assert retry_delay_ms(0, '0') == 0
	assert retry_delay_ms(0, '999') == retry_max_delay_ms
	assert retry_delay_ms(0, 'invalid') == 1_000
	assert retry_delay_ms(0, '-1') == 1_000
	assert retry_delay_ms(0, '') == 1_000
}

fn test_retry_wait_returns_when_cancelled() {
	mut cancel := turn.new_cancel_token()
	cancel.cancel()
	wait_for_retry(10_000, &cancel) or {
		assert err.msg() == 'cancelled'
		return
	}
	assert false, 'expected cancelled retry wait'
}

fn test_provider_only_accepts_eintr_after_done_marker() {
	$if linux {
		assert provider_response_complete_after_eintr(4, true)
		assert !provider_response_complete_after_eintr(4, false)
		assert !provider_response_complete_after_eintr(0, true)
	} $else {
		assert !provider_response_complete_after_eintr(4, true)
	}
}

fn test_provider_request_error_identifies_incomplete_linux_eintr() {
	$if linux {
		message := provider_request_error('net: socket error: 4; code: 4', 4)
		assert message.contains('Linux EINTR (errno 4)')
		assert message.contains('before the provider stream completed')
		assert message.contains('cannot safely replay')
	} $else {
		assert provider_request_error('socket error', 4) == 'request failed: socket error'
	}
}

fn test_encode_chat_request_includes_tools() {
	tools := [
		ToolDef{
			function: FunctionDef{
				name:        'read'
				description: 'Read a file'
				parameters:  Schema{
					properties: {
						'path': Property{
							typ:         'string'
							description: 'File path'
						}
					}
					required:   ['path']
				}
			}
		},
	]
	body := encode_chat_request('test-model', [
		ChatMessage{
			role:    'user'
			content: 'hi'
		},
	], tools)
	assert body.contains('"model":"test-model"')
	assert body.contains('"type":"function"')
	assert body.contains('"name":"read"')
	assert body.contains('"required":["path"]')
	assert !body.contains('"stream"')

	effort_body := encode_chat_request_with_effort('test-model', [
		ChatMessage{
			role:    'user'
			content: 'hi'
		},
	], tools, false, 'high')
	assert effort_body.contains('"reasoning_effort":"high"')
	without_effort := encode_chat_request_with_effort('test-model', [ChatMessage{
		role:    'user'
		content: 'hi'
	}], tools, false, '')
	assert !without_effort.contains('"reasoning_effort"')
}

fn test_encode_stream_chat_request_asks_for_streaming() {
	body := encode_stream_chat_request('test-model', [
		ChatMessage{
			role:    'user'
			content: 'hi'
		},
	], [])
	assert body.contains('"stream":true')
}

fn test_decode_chat_response_reads_text() {
	body := '{"choices":[{"message":{"role":"assistant","content":"hello"},"finish_reason":"stop"}]}'
	msg := decode_chat_response(body) or {
		assert false, err.msg()
		return
	}
	assert msg.role == 'assistant'
	assert msg.content == 'hello'
	assert msg.tool_calls.len == 0
}

fn test_decode_chat_response_reads_tool_calls() {
	body := '{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"read","arguments":"{\\"path\\":\\"main.v\\"}"}}]},"finish_reason":"tool_calls"}]}'
	msg := decode_chat_response(body) or {
		assert false, err.msg()
		return
	}
	assert msg.tool_calls.len == 1
	assert msg.tool_calls[0].id == 'call_1'
	assert msg.tool_calls[0].function.name == 'read'
	assert msg.tool_calls[0].function.arguments == '{"path":"main.v"}'
}

fn test_decode_chat_response_rejects_empty_choices() {
	body := '{"choices":[]}'
	decode_chat_response(body) or {
		assert err.msg().contains('no choices')
		return
	}
	assert false, 'expected decode_chat_response to fail without choices'
}

fn test_sse_parser_handles_split_chunks() {
	mut parser := SseParser{}
	assert parser.feed('data: {"a":1}') == []string{}
	assert parser.feed('\n\ndata: [DONE]\n\n') == ['{"a":1}', '[DONE]']
}

fn test_sse_parser_handles_crlf_and_comments() {
	mut parser := SseParser{}
	events := parser.feed(': keepalive\r\n\r\ndata: one\r\ndata: two\r\n\r\n')
	assert events == ['one\ntwo']
}

fn test_sse_parser_finishes_unterminated_event() {
	mut parser := SseParser{}
	assert parser.feed('data: tail') == []string{}
	assert parser.finish() == ['tail']
}

fn drain_text(events chan turn.TurnEvent) string {
	mut text := ''
	for {
		mut event := turn.TurnEvent{}
		if events.try_pop(mut event) != .success {
			break
		}
		text += event.text
	}
	return text
}

fn test_stream_state_accumulates_text_and_tool_fragments() {
	events := chan turn.TurnEvent{cap: 16}
	mut cancel := turn.new_cancel_token()
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"content":"hel"}}]}') or {
		assert false, err.msg()
		return
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"content":"lo"}}]}') or {
		assert false, err.msg()
		return
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read","arguments":"{\\"pa"}}]}}]}') or {
		assert false, err.msg()
		return
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"th\\":\\"main.v\\"}"}}]}}]}') or {
		assert false, err.msg()
		return
	}
	assert drain_text(events) == 'hello'
	msg := state.message()
	assert msg.role == 'assistant'
	assert msg.content == 'hello'
	assert msg.tool_calls.len == 1
	assert msg.tool_calls[0].id == 'call_1'
	assert msg.tool_calls[0].function.name == 'read'
	assert msg.tool_calls[0].function.arguments == '{"path":"main.v"}'
}

fn test_stream_state_marks_done() {
	events := chan turn.TurnEvent{cap: 4}
	mut cancel := turn.new_cancel_token()
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('[DONE]') or {
		assert false, err.msg()
		return
	}
	assert state.done
	assert state.saw_event
}

fn test_stream_state_stops_when_cancelled() {
	mut cancel := turn.new_cancel_token()
	cancel.cancel()
	events := chan turn.TurnEvent{cap: 4}
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('{"choices":[]}') or {
		assert err.msg().contains('cancelled')
		return
	}
	assert false, 'expected the cancelled stream to stop'
}

fn test_pick_reasoning_prefers_reasoning_content() {
	assert pick_reasoning('a', 'b') == 'a'
	assert pick_reasoning('', 'b') == 'b'
	assert pick_reasoning('', '') == ''
}

fn test_stream_state_emits_reasoning_without_polluting_content() {
	events := chan turn.TurnEvent{cap: 8}
	mut cancel := turn.new_cancel_token()
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"reasoning_content":"plan "}}]}') or {
		assert false, err.msg()
		return
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"reasoning_content":"it"}}]}') or {
		assert false, err.msg()
		return
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"content":"answer"}}]}') or {
		assert false, err.msg()
		return
	}
	mut reasoning := ''
	mut content := ''
	for {
		mut event := turn.TurnEvent{}
		if events.try_pop(mut event) != .success {
			break
		}
		if event.kind == .reasoning_delta {
			reasoning += event.text
		} else if event.kind == .text_delta {
			content += event.text
		}
	}
	assert reasoning == 'plan it'
	assert content == 'answer'
	assert state.reasoning_chars == 7
	msg := state.message()
	assert msg.content == 'answer'
}

fn test_stream_state_reads_reasoning_fallback_field() {
	events := chan turn.TurnEvent{cap: 4}
	mut cancel := turn.new_cancel_token()
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"reasoning":"think"}}]}') or {
		assert false, err.msg()
		return
	}
	mut event := turn.TurnEvent{}
	assert events.try_pop(mut event) == .success
	assert event.kind == .reasoning_delta
	assert event.text == 'think'
	assert state.message().content == ''
}

fn test_stream_state_prefers_reasoning_content_in_one_chunk() {
	events := chan turn.TurnEvent{cap: 4}
	mut cancel := turn.new_cancel_token()
	mut state := &SseState{
		events: events
		cancel: &cancel
	}
	state.handle_event('{"choices":[{"index":0,"delta":{"reasoning_content":"keep","reasoning":"drop"}}]}') or {
		assert false, err.msg()
		return
	}
	mut event := turn.TurnEvent{}
	assert events.try_pop(mut event) == .success
	assert event.text == 'keep'
}

fn test_decode_reasoning_reads_buffered_response() {
	body := '{"choices":[{"message":{"role":"assistant","reasoning_content":"hmm","content":"hi"}}]}'
	assert decode_reasoning(body) == 'hmm'
	msg := decode_chat_response(body) or {
		assert false, err.msg()
		return
	}
	assert msg.role == 'assistant'
	assert msg.content == 'hi'
}

fn test_models_endpoint_strips_trailing_slash() {
	assert models_endpoint('https://api.openai.com/v1/') == 'https://api.openai.com/v1/models'
	assert models_endpoint(' https://api.openai.com/v1 ') == 'https://api.openai.com/v1/models'
}

fn test_decode_models_body_reads_openai_shape() {
	body := '{"object":"list","data":[{"id":"gpt-4o","created":123,"owned_by":"openai"},{"id":"gpt-4o-mini","created":456,"owned_by":"openai"}]}'
	models := decode_models_body(body) or {
		assert false, err.msg()
		return
	}
	assert models.len == 2
	assert models[0].id == 'gpt-4o'
	assert models[0].created == 123
	assert models[0].owned_by == 'openai'
}

fn test_decode_models_body_preserves_openrouter_reasoning_metadata() {
	body := '{"data":[{"id":"provider/reasoning-model","supported_parameters":["reasoning","tools"],"reasoning":{"supported_efforts":["high","medium","low","medium"],"default_effort":"medium","default_enabled":true,"mandatory":false}}]}'
	models := decode_models_body(body) or {
		assert false, err.msg()
		return
	}
	assert models.len == 1
	assert models[0].supported_parameters == ['reasoning', 'tools']
	assert models[0].reasoning.supported_efforts == ['high', 'medium', 'low']
	assert models[0].reasoning.default_effort == 'medium'
	assert models[0].reasoning.default_enabled
	assert !models[0].reasoning.mandatory
}

fn test_decode_models_body_reads_models_fallback() {
	body := '{"models":[{"id":"local-model","owned_by":"local"}]}'
	models := decode_models_body(body) or {
		assert false, err.msg()
		return
	}
	assert models.len == 1
	assert models[0].id == 'local-model'
	assert models[0].owned_by == 'local'
}

fn test_decode_models_body_normalizes_and_deduplicates() {
	body := '{"data":[{"id":" a "},{"id":"a"},{"id":""},{"id":"b"}]}'
	models := decode_models_body(body) or {
		assert false, err.msg()
		return
	}
	assert models.len == 2
	assert models[0].id == 'a'
	assert models[1].id == 'b'
}

fn test_decode_models_body_rejects_empty_results() {
	decode_models_body('{"data":[]}') or {
		assert err.msg().contains('no models')
		return
	}
	assert false, 'expected an empty model list to fail'
}

fn test_decode_models_body_rejects_invalid_json() {
	decode_models_body('not json') or {
		assert err.msg().contains('invalid models response')
		return
	}
	assert false, 'expected invalid JSON to fail'
}
