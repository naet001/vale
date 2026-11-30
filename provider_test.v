module main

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
