module provider

import config
import json2
import logging
import net.http
import strings
import strconv
import time
import turn

const stream_read_timeout = 2 * time.minute
const models_read_timeout = 30 * time.second
const stream_copy_limit = 1024 * 1024
const retry_max_retries = 4
const retry_base_delay_ms = i64(1_000)
const retry_max_delay_ms = i64(30_000)
const retry_cancel_poll_ms = i64(100)

struct ProviderAttempt {
	status      int
	body        string
	retry_after string
	message     ChatMessage
}

fn retryable_status(status int) bool {
	return status == 429 || status == 503
}

fn retry_after_seconds(value string) ?i64 {
	seconds := strconv.atoi64(value.trim_space()) or { return none }
	if seconds < 0 {
		return none
	}
	return seconds
}

fn retry_delay_ms(attempt int, retry_after string) i64 {
	if seconds := retry_after_seconds(retry_after) {
		return if seconds > retry_max_delay_ms / 1_000 {
			retry_max_delay_ms
		} else {
			seconds * 1_000
		}
	}
	mut delay := retry_base_delay_ms
	for _ in 0 .. attempt {
		if delay >= retry_max_delay_ms / 2 {
			return retry_max_delay_ms
		}
		delay *= 2
	}
	return delay
}

fn wait_for_retry(delay_ms i64, cancel &turn.CancelToken) ! {
	mut waited_ms := i64(0)
	for waited_ms < delay_ms {
		if cancel.is_cancelled() {
			return error('cancelled')
		}
		slice_ms := if delay_ms - waited_ms < retry_cancel_poll_ms {
			delay_ms - waited_ms
		} else {
			retry_cancel_poll_ms
		}
		time.sleep(time.Duration(slice_ms) * time.millisecond)
		waited_ms += slice_ms
	}
	if cancel.is_cancelled() {
		return error('cancelled')
	}
}

pub struct Provider {
	base_url string
	api_key  string
	model    string
	logger   logging.Logger
	effort   &config.EffortSelection = unsafe { nil }
}

pub fn new_provider(cfg config.Config) Provider {
	return Provider{
		base_url: cfg.base_url
		api_key:  cfg.api_key
		model:    cfg.model
		logger:   cfg.logger
		effort:   cfg.effort
	}
}

struct ModelsResponse {
	data []config.ProviderModel
}

struct LegacyModelsResponse {
	models []config.ProviderModel
}

pub fn models_endpoint(base_url string) string {
	return '${base_url.trim_space().trim_right('/')}/models'
}

fn normalize_models(models []config.ProviderModel) ![]config.ProviderModel {
	mut out := []config.ProviderModel{}
	mut seen := map[string]bool{}
	for model in models {
		id := model.id.trim_space()
		if id == '' || seen[id] {
			continue
		}
		seen[id] = true
		out << config.ProviderModel{
			id:                   id
			created:              model.created
			owned_by:             model.owned_by.trim_space()
			supported_parameters: model.supported_parameters.clone()
			reasoning:            config.normalize_reasoning_metadata(model.reasoning)
		}
	}
	if out.len == 0 {
		return error('provider returned no models')
	}
	return out
}

// decode_models_body reads the OpenAI /models shape and tolerates servers that
// use a top-level `models` array instead of `data`.
pub fn decode_models_body(body string) ![]config.ProviderModel {
	resp := json2.decode[ModelsResponse](body) or {
		return error('invalid models response: ${err}')
	}
	mut models := resp.data.clone()
	if models.len == 0 {
		legacy := json2.decode[LegacyModelsResponse](body) or { LegacyModelsResponse{} }
		models = legacy.models.clone()
	}
	return normalize_models(models)
}

// list_models fetches the provider's model list. It runs before a provider is
// configured, so it takes the URL and key directly and never logs the key.
pub fn list_models(base_url string, api_key string, logger logging.Logger) ![]config.ProviderModel {
	url := models_endpoint(base_url)
	mut req := http.new_request(.get, url, '')
	req.add_header(.authorization, 'Bearer ${api_key}')
	req.add_header(.accept, 'application/json')
	req.enable_http2 = false
	req.disable_connection_reuse = true
	req.read_timeout = models_read_timeout
	logger.info('models request start url=${url}')
	resp := req.do() or {
		logger.warn('models request failed url=${url} error=${logging.log_preview(err.msg(), 200)}')
		return error('models request failed: ${err}')
	}
	if resp.status_code != 200 {
		logger.warn('models request status=${resp.status_code} url=${url} body=${logging.log_preview(resp.body, 200)}')
		return error('models request failed: status ${resp.status_code} ${logging.log_preview(resp.body, 200)}')
	}
	models := decode_models_body(resp.body) or {
		logger.warn('models decode failed url=${url} error=${logging.log_preview(err.msg(), 200)}')
		return err
	}
	logger.info('models fetched count=${models.len} url=${url}')
	return models
}

struct ChatRequest {
	model            string
	messages         []ChatMessage
	tools            []ToolDef @[omitempty]
	stream           bool      @[omitempty]
	reasoning_effort string    @[omitempty]
}

pub struct ChatMessage {
pub:
	role         string
	content      string
	tool_calls   []ToolCall @[omitempty]
	tool_call_id string     @[omitempty]
}

pub struct ToolCall {
pub mut:
	id       string
	typ      string @[json: 'type']
	function FunctionCall
}

pub struct FunctionCall {
pub mut:
	name      string
	arguments string
}

pub struct ToolDef {
pub:
	typ      string = 'function' @[json: 'type']
	function FunctionDef
}

pub struct FunctionDef {
pub:
	name        string
	description string
	parameters  Schema
}

pub struct Schema {
pub:
	typ        string = 'object' @[json: 'type']
	properties map[string]Property
	required   []string @[omitempty]
}

pub struct Property {
pub:
	typ         string @[json: 'type']
	description string
}

// tool_names renders tool names for log lines. The provider and the agent both
// log the active tool set.
pub fn tool_names(tools []ToolDef) string {
	if tools.len == 0 {
		return '-'
	}
	mut names := []string{cap: tools.len}
	for def in tools {
		names << def.function.name
	}
	return names.join(',')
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

// Buffered (non-streaming) responses can carry reasoning next to the message.
// It is decoded separately so it can never leak into ChatMessage or the history.
struct ReasoningResponse {
	choices []ReasoningChoice
}

struct ReasoningChoice {
	message ReasoningFields
}

struct ReasoningFields {
	reasoning_content string @[json: 'reasoning_content']
	reasoning         string
}

fn pick_reasoning(reasoning_content string, reasoning string) string {
	if reasoning_content != '' {
		return reasoning_content
	}
	return reasoning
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
	role              string
	content           string
	reasoning_content string @[json: 'reasoning_content']
	reasoning         string
	tool_calls        []StreamToolCall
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
	return encode_chat_request_with_effort(model, messages, tools, false, '')
}

fn encode_stream_chat_request(model string, messages []ChatMessage, tools []ToolDef) string {
	return encode_chat_request_with_effort(model, messages, tools, true, '')
}

fn encode_chat_request_with_effort(model string, messages []ChatMessage, tools []ToolDef, stream bool, effort string) string {
	return json2.encode(ChatRequest{
		model:            model
		messages:         messages
		tools:            tools
		stream:           stream
		reasoning_effort: effort
	}, escape_unicode: true, time_as_unix: true)
}

fn decode_chat_response(body string) !ChatMessage {
	resp := json2.decode[ChatResponse](body) or { return error('invalid response: ${err}') }
	if resp.choices.len == 0 {
		return error('response contained no choices')
	}
	return resp.choices[0].message
}

fn decode_reasoning(body string) string {
	resp := json2.decode[ReasoningResponse](body) or { return '' }
	if resp.choices.len == 0 {
		return ''
	}
	fields := resp.choices[0].message
	return pick_reasoning(fields.reasoning_content, fields.reasoning)
}

fn api_error_message(status int, body string) string {
	api_err := json2.decode[ApiErrorResponse](body) or { return 'api error ${status}: ${body}' }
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
	events          chan turn.TurnEvent
	cancel          &turn.CancelToken
	logger          logging.Logger
	parser          SseParser
	content         strings.Builder
	tool_calls      map[int]ToolCall
	saw_event       bool
	done            bool
	event_count     int
	reasoning_chars int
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
	s.event_count++
	if payload == '[DONE]' {
		s.saw_event = true
		s.done = true
		s.logger.debug('sse done events=${s.event_count} total_reasoning_chars=${s.reasoning_chars}')
		return
	}
	chunk := json2.decode[StreamChunk](payload) or {
		s.logger.warn('sse invalid event=${s.event_count} payload=${logging.log_preview(payload, 300)} error=${err}')
		return error('invalid stream event: ${err}')
	}
	s.saw_event = true
	for choice in chunk.choices {
		if choice.index != 0 {
			continue
		}
		reasoning := pick_reasoning(choice.delta.reasoning_content, choice.delta.reasoning)
		if reasoning != '' {
			s.reasoning_chars += reasoning.len
			s.logger.debug('sse reasoning event=${s.event_count} chars=${reasoning.len} total_reasoning_chars=${s.reasoning_chars}')
			s.events <- turn.TurnEvent{
				kind: .reasoning_delta
				text: reasoning
			}
		}
		if choice.delta.content != '' {
			s.content.write_string(choice.delta.content)
			s.logger.debug('sse content event=${s.event_count} chars=${choice.delta.content.len} preview=${logging.log_preview(choice.delta.content, 160)}')
			s.events <- turn.TurnEvent{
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
	s.logger.debug('sse tool fragment index=${fragment.index} id=${fragment.id} name=${fragment.function.name} args_chars=${fragment.function.arguments.len}')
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

fn provider_response_complete_after_eintr(code int, done bool) bool {
	$if linux {
		return code == 4 && done
	}
	return false
}

fn provider_request_error(message string, code int) string {
	$if linux {
		if code == 4 {
			return 'request interrupted by Linux EINTR (errno 4) before the provider stream completed: ${message}. Vale cannot safely replay the request; update V to a version with EINTR-safe socket reads.'
		}
	}
	return 'request failed: ${message}'
}

pub fn (mut p Provider) chat(messages []ChatMessage, tools []ToolDef, events chan turn.TurnEvent, cancel &turn.CancelToken) !ChatMessage {
	started := time.now()
	mut retry_count := 0
	for {
		attempt := p.chat_once(messages, tools, events, cancel)!
		if attempt.status == 200 {
			p.logger.info('provider request completed elapsed_ms=${logging.elapsed_ms(started)}')
			return attempt.message
		}
		if !retryable_status(attempt.status) || retry_count >= retry_max_retries {
			p.logger.error('provider api error status=${attempt.status} body=${logging.log_preview(attempt.body, 300)}')
			return error(api_error_message(attempt.status, attempt.body))
		}
		delay_ms := retry_delay_ms(retry_count, attempt.retry_after)
		retry_count++
		label := if attempt.status == 429 { 'rate limited' } else { 'provider unavailable' }
		p.logger.warn('provider retry status=${attempt.status} attempt=${retry_count}/${retry_max_retries} delay_ms=${delay_ms} retry_after=${attempt.retry_after}')
		events <- turn.TurnEvent{
			kind: .retry
			text: '${label}; retrying in ${delay_ms / 1_000}s (${retry_count}/${retry_max_retries})'
		}
		wait_for_retry(delay_ms, cancel) or {
			p.logger.info('provider retry cancelled status=${attempt.status} attempt=${retry_count}')
			return err
		}
		events <- turn.TurnEvent{
			kind: .thinking
		}
	}
}

fn (mut p Provider) chat_once(messages []ChatMessage, tools []ToolDef, events chan turn.TurnEvent, cancel &turn.CancelToken) !ProviderAttempt {
	started := time.now()
	effort := if p.effort == unsafe { nil } { '' } else { p.effort.get() }
	body := encode_chat_request_with_effort(p.model, messages, tools, true, effort)
	p.logger.info('provider chat_once start model=${p.model} reasoning_effort=${effort} messages=${messages.len} tools=${tool_names(tools)} body_chars=${body.len} base_url=${p.base_url}')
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
		logger: p.logger
	}
	req.user_ptr = voidptr(state)
	req.on_progress_body = sse_progress
	p.logger.debug('provider http request sent elapsed_ms=${logging.elapsed_ms(started)}')
	resp := req.do() or {
		if cancel.is_cancelled() || err.msg().contains('cancelled') {
			p.logger.info('provider cancelled request elapsed_ms=${logging.elapsed_ms(started)}')
			return error('cancelled')
		}
		if provider_response_complete_after_eintr(err.code(), state.done) {
			p.logger.warn('provider stream completed before EINTR elapsed_ms=${logging.elapsed_ms(started)}')
			return ProviderAttempt{
				status:  200
				message: state.message()
			}
		}
		failure := provider_request_error(err.msg(), err.code())
		p.logger.error('provider request failed elapsed_ms=${logging.elapsed_ms(started)} error=${logging.log_preview(failure, 300)}')
		return error(failure)
	}
	p.logger.info('provider response received status=${resp.status_code} elapsed_ms=${logging.elapsed_ms(started)} headers=${resp.header.keys().join(',')}')
	if resp.status_code != 200 {
		if retryable_status(resp.status_code) {
			retry_after := resp.header.get(.retry_after) or { '' }
			p.logger.warn('provider response status=${resp.status_code} retry_after=${retry_after} elapsed_ms=${logging.elapsed_ms(started)}')
			return ProviderAttempt{
				status:      resp.status_code
				body:        resp.body
				retry_after: retry_after
			}
		}
		p.logger.error('provider api error status=${resp.status_code} body=${logging.log_preview(resp.body, 300)}')
		return error(api_error_message(resp.status_code, resp.body))
	}
	state.finish() or {
		if cancel.is_cancelled() {
			p.logger.info('provider cancelled stream elapsed_ms=${logging.elapsed_ms(started)}')
			return error('cancelled')
		}
		p.logger.error('provider stream failed elapsed_ms=${logging.elapsed_ms(started)} error=${logging.log_preview(err.msg(), 300)}')
		return err
	}
	if cancel.is_cancelled() {
		p.logger.info('provider cancelled after stream elapsed_ms=${logging.elapsed_ms(started)}')
		return error('cancelled')
	}
	if state.saw_event {
		p.logger.info('stream done events=${state.event_count} content_chars=${state.content.len} reasoning_chars=${state.reasoning_chars} tool_calls=${state.tool_calls.len} elapsed_ms=${logging.elapsed_ms(started)}')
		return ProviderAttempt{
			status:  resp.status_code
			message: state.message()
		}
	}
	// A provider that ignores `stream: true` still sends a complete JSON body.
	// Decode it and emit the text once so the UI renders it like a stream.
	p.logger.info('provider returned a buffered response elapsed_ms=${logging.elapsed_ms(started)}')
	msg := decode_chat_response(resp.body) or {
		p.logger.error('provider decode failed elapsed_ms=${logging.elapsed_ms(started)} error=${logging.log_preview(err.msg(), 300)}')
		return err
	}
	reasoning := decode_reasoning(resp.body)
	if reasoning != '' {
		p.logger.debug('fallback reasoning chars=${reasoning.len}')
		events <- turn.TurnEvent{
			kind:     .reasoning_delta
			text:     reasoning
			buffered: true
		}
	}
	if msg.content != '' {
		p.logger.debug('fallback content chars=${msg.content.len} preview=${logging.log_preview(msg.content, 300)}')
		events <- turn.TurnEvent{
			kind: .text_delta
			text: msg.content
		}
	}
	return ProviderAttempt{
		status:  resp.status_code
		message: msg
	}
}
