module main

import json
import net.http

struct Provider {
	base_url string
	api_key  string
	model    string
}

fn new_provider(cfg Config) Provider {
	return Provider{
		base_url: cfg.base_url
		api_key:  cfg.api_key
		model:    cfg.model
	}
}

struct ChatRequest {
	model    string
	messages []ChatMessage
	tools    []ToolDef @[omitempty]
}

struct ChatMessage {
	role         string
	content      string
	tool_calls   []ToolCall @[omitempty]
	tool_call_id string     @[omitempty]
}

struct ToolCall {
	id       string
	typ      string @[json: 'type']
	function FunctionCall
}

struct FunctionCall {
	name      string
	arguments string
}

struct ToolDef {
	typ      string = 'function' @[json: 'type']
	function FunctionDef
}

struct FunctionDef {
	name        string
	description string
	parameters  Schema
}

struct Schema {
	typ        string = 'object' @[json: 'type']
	properties map[string]Property
	required   []string @[omitempty]
}

struct Property {
	typ         string @[json: 'type']
	description string
}

struct ChatResponse {
	choices []Choice
}

struct Choice {
	message       ChatMessage
	finish_reason string @[json: 'finish_reason']
}

struct ApiErrorResponse {
	error ApiError
}

struct ApiError {
	message string
	typ     string @[json: 'type']
}

fn encode_chat_request(model string, messages []ChatMessage, tools []ToolDef) string {
	return json.encode(ChatRequest{
		model:    model
		messages: messages
		tools:    tools
	})
}

fn decode_chat_response(body string) !ChatMessage {
	resp := json.decode(ChatResponse, body) or { return error('invalid response: ${err}') }
	if resp.choices.len == 0 {
		return error('response contained no choices')
	}
	return resp.choices[0].message
}

fn (mut p Provider) chat(messages []ChatMessage, tools []ToolDef) !ChatMessage {
	body := encode_chat_request(p.model, messages, tools)
	mut req := http.new_request(.post, '${p.base_url}/chat/completions', body)
	req.add_header(.authorization, 'Bearer ${p.api_key}')
	req.add_header(.content_type, 'application/json')
	resp := req.do() or { return error('request failed: ${err}') }
	if resp.status_code != 200 {
		api_err := json.decode(ApiErrorResponse, resp.body) or {
			return error('api error ${resp.status_code}: ${resp.body}')
		}
		return error('api error ${resp.status_code}: ${api_err.error.message}')
	}
	return decode_chat_response(resp.body)
}
