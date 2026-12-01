module main

import json
import net.http
import strings
import time

const stream_read_timeout = 2 * time.minute
const stream_copy_limit = 1024 * 1024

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
	stream   bool      @[omitempty]
}

struct ChatMessage {
	role         string
	content      string
	tool_calls   []ToolCall @[omitempty]
	tool_call_id string     @[omitempty]
}

struct ToolCall {
mut:
	id       string
	typ      string @[json: 'type']
	function FunctionCall
}

struct FunctionCall {
mut:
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

// StreamChunk is one server-sent event from a streaming chat completion.
struct StreamChunk {
	choices []StreamChoice
}

struct StreamChoice {
	index int
	delta StreamDelta
}

struct StreamDelta {
	role       string
	content    string
	tool_calls []StreamToolCall
}

struct StreamToolCall {
	index    int
	id       string
	typ      string @[json: 'type']
	function StreamFunction
}

struct StreamFunction {
	name      string
	arguments string
}

fn encode_chat_request(model string, messages []ChatMessage, tools []ToolDef) string {
	return encode_chat_request_with_stream(model, messages, tools, false)
}

fn encode_stream_chat_request(model string, messages []ChatMessage, tools []ToolDef) string {
	return encode_chat_request_with_stream(model, messages, tools, true)
}

fn encode_chat_request_with_stream(model string, messages []ChatMessage, tools []ToolDef, stream bool) string {
	return json.encode(ChatRequest{
		model:    model
		messages: messages
		tools:    tools
		stream:   stream
	})
}

fn decode_chat_response(body string) !ChatMessage {
	resp := json.decode(ChatResponse, body) or { return error('invalid response: ${err}') }
	if resp.choices.len == 0 {
		return error('response contained no choices')
	}
	return resp.choices[0].message
}

fn api_error_message(status int, body string) string {
	api_err := json.decode(ApiErrorResponse, body) or { return 'api error ${status}: ${body}' }
	return 'api error ${status}: ${api_err.error.message}'
}

// SseParser turns byte chunks into complete server-sent event payloads.
// A payload is the value of one or more `data:` lines, joined by newlines and
// terminated by a blank line. Comments and keepalives are ignored.
struct SseParser {
mut:
	buffer string
	data   []string
}

fn (mut p SseParser) feed(chunk string) []string {
	p.buffer += chunk
	mut out := []string{}
	for {
		nl := p.buffer.index('\n') or { break }
		line := p.buffer[..nl].trim_right('\r')
		p.buffer = p.buffer[nl + 1..]
		p.consume_line(line, mut out)
	}
	return out
}

fn (mut p SseParser) consume_line(line string, mut out []string) {
	if line == '' {
		if p.data.len > 0 {
			out << p.data.join('\n')
			p.data = []string{}
		}
		return
	}
	if line.starts_with(':') {
		return
	}
	if line.starts_with('data:') {
		mut value := line[5..]
		if value.starts_with(' ') {
			value = value[1..]
		}
		p.data << value
	}
	// event:, id: and retry: fields are not needed for chat completions.
}

// finish dispatches an unterminated final event when the stream closes.
fn (mut p SseParser) finish() []string {
	mut out := []string{}
	if p.buffer.len > 0 {
		out << p.feed('\n')
	}
	if p.data.len > 0 {
		out << p.data.join('\n')
		p.data = []string{}
	}
	return out
}

// SseState is attached to the HTTP request through user_ptr. The body callback
// updates it as chunks arrive, so the UI sees text before the request finishes.
@[heap]
struct SseState {
mut:
	events     chan TurnEvent
	cancel     &CancelToken
	parser     SseParser
	content    strings.Builder
	tool_calls map[int]ToolCall
	saw_event  bool
	done       bool
}

fn (mut s SseState) feed(chunk string) ! {
	for data in s.parser.feed(chunk) {
		if s.cancel.is_cancelled() {
			return error('cancelled')
		}
		s.handle_event(data)!
	}
}

fn (mut s SseState) finish() ! {
	for data in s.parser.finish() {
		if s.cancel.is_cancelled() {
			return error('cancelled')
		}
		s.handle_event(data)!
	}
}

fn (mut s SseState) handle_event(data string) ! {
	if s.cancel.is_cancelled() {
		return error('cancelled')
	}
	payload := data.trim_space()
	if payload == '' {
		return
	}
	if payload == '[DONE]' {
		s.saw_event = true
		s.done = true
		return
	}
	chunk := json.decode(StreamChunk, payload) or { return error('invalid stream event: ${err}') }
	s.saw_event = true
	for choice in chunk.choices {
		if choice.index != 0 {
			continue
		}
		if choice.delta.content != '' {
			s.content.write_string(choice.delta.content)
			s.events <- TurnEvent{
				kind: .text_delta
				text: choice.delta.content
			}
		}
		for fragment in choice.delta.tool_calls {
			s.apply_tool_fragment(fragment)
		}
	}
}

fn (mut s SseState) apply_tool_fragment(fragment StreamToolCall) {
	mut call := s.tool_calls[fragment.index] or { ToolCall{} }
	if fragment.id != '' {
		call.id = fragment.id
	}
	if fragment.typ != '' {
		call.typ = fragment.typ
	}
	if fragment.function.name != '' {
		call.function.name = fragment.function.name
	}
	call.function.arguments += fragment.function.arguments
	s.tool_calls[fragment.index] = call
}

fn (mut s SseState) message() ChatMessage {
	mut calls := []ToolCall{}
	mut indices := s.tool_calls.keys()
	indices.sort()
	for index in indices {
		mut call := s.tool_calls[index]
		if call.typ == '' {
			call.typ = 'function'
		}
		calls << call
	}
	return ChatMessage{
		role:       'assistant'
		content:    s.content.str()
		tool_calls: calls
	}
}

fn sse_progress(req &http.Request, chunk []u8, body_read_so_far u64, body_expected_size u64, status int) ! {
	_ = body_read_so_far
	_ = body_expected_size
	if status != 200 {
		return
	}
	mut state := unsafe { &SseState(req.user_ptr) }
	state.feed(chunk.bytestr())!
}

fn (mut p Provider) chat(messages []ChatMessage, tools []ToolDef, events chan TurnEvent, cancel &CancelToken) !ChatMessage {
	body := encode_stream_chat_request(p.model, messages, tools)
	mut req := http.new_request(.post, '${p.base_url}/chat/completions', body)
	req.add_header(.authorization, 'Bearer ${p.api_key}')
	req.add_header(.content_type, 'application/json')
	req.add_header(.accept, 'text/event-stream')
	// SSE responses are incremental. HTTP/2 also supports the progress
	// callback, but forcing HTTP/1.1 keeps the chunk delivery path simple and
	// works with every OpenAI-compatible server.
	req.enable_http2 = false
	req.disable_connection_reuse = true
	req.read_timeout = stream_read_timeout
	req.stop_copying_limit = stream_copy_limit
	mut state := &SseState{
		events: events
		cancel: cancel
	}
	req.user_ptr = voidptr(state)
	req.on_progress_body = sse_progress
	resp := req.do() or {
		if cancel.is_cancelled() || err.msg().contains('cancelled') {
			return error('cancelled')
		}
		return error('request failed: ${err}')
	}
	if resp.status_code != 200 {
		return error(api_error_message(resp.status_code, resp.body))
	}
	state.finish() or {
		if cancel.is_cancelled() {
			return error('cancelled')
		}
		return err
	}
	if cancel.is_cancelled() {
		return error('cancelled')
	}
	if state.saw_event {
		return state.message()
	}
	// A provider that ignores `stream: true` still sends a complete JSON body.
	// Decode it and emit the text once so the UI renders it like a stream.
	msg := decode_chat_response(resp.body) or { return err }
	if msg.content != '' {
		events <- TurnEvent{
			kind: .text_delta
			text: msg.content
		}
	}
	return msg
}
