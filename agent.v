module main

import sync
import time

enum Mode {
	plan
	build
}

// TurnEvent is what the running turn reports to the UI. The turn runs on a
// background thread, so everything the transcript needs to show arrives here
// rather than in a single result at the end.
enum TurnEventKind {
	thinking
	retry
	reasoning_delta
	text_delta
	text_end
	tool_start
	tool_result
}

struct TurnEvent {
	kind     TurnEventKind
	text     string
	tool     string
	args     string
	result   string
	buffered bool
}

// CancelToken is a shared one-shot flag. The UI sets it, the turn and the
// streaming provider read it. It is a mutex rather than a channel so that
// reading does not consume the signal and both readers see it.
struct CancelToken {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	stopped bool
}

fn new_cancel_token() CancelToken {
	return CancelToken{}
}

fn (mut c CancelToken) cancel() {
	c.mu.lock()
	c.stopped = true
	c.mu.unlock()
}

fn (mut c CancelToken) reset() {
	c.mu.lock()
	c.stopped = false
	c.mu.unlock()
}

fn (c CancelToken) is_cancelled() bool {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.stopped
}

// SteerQueue holds messages typed while a turn is running. The UI pushes from
// the update thread; the turn drains the queue before its next model request.
struct SteerQueue {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

fn (mut q SteerQueue) push(text string) {
	q.mu.lock()
	q.items << text
	q.mu.unlock()
}

fn (mut q SteerQueue) take() []string {
	q.mu.lock()
	out := q.items.clone()
	q.items = []string{}
	q.mu.unlock()
	return out
}

fn (mut q SteerQueue) clear() {
	q.mu.lock()
	q.items = []string{}
	q.mu.unlock()
}

fn (q SteerQueue) len() int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	return q.items.len
}

interface Chatter {
mut:
	chat(messages []ChatMessage, tools []ToolDef, events chan TurnEvent, cancel &CancelToken) !ChatMessage
}

struct Agent {
mut:
	cfg      Config
	chatter  Chatter
	messages []ChatMessage
	events   chan TurnEvent
	steers   SteerQueue
	cancel   CancelToken
}

fn new_agent(cfg Config) Agent {
	mut provider := new_provider(cfg)
	return Agent{
		cfg:     cfg
		chatter: provider
		events:  chan TurnEvent{cap: 256}
	}
}

fn (mut a Agent) emit(event TurnEvent) {
	a.events <- event
}

fn (mut a Agent) add_steer(text string) {
	a.steers.push(text)
}

fn (mut a Agent) take_steers() []string {
	return a.steers.take()
}

fn (mut a Agent) has_steers() bool {
	return a.steers.len() > 0
}

fn (mut a Agent) clear_steers() {
	a.steers.clear()
}

fn (mut a Agent) cancel_turn() {
	a.cancel.cancel()
}

fn (mut a Agent) try_event() ?TurnEvent {
	mut event := TurnEvent{}
	if a.events.try_pop(mut event) == .success {
		return event
	}
	return none
}

fn system_prompt(mode Mode) string {
	return match mode {
		.plan {
			'You are Vale, an AI coding agent running in PLAN mode. ' +
				'Your job is to understand the task and produce an implementation plan. ' +
				'Follow this process: ' +
				'1. PERCEIVE: Use the read tool to inspect relevant files, ' +
				'understand the project structure, existing implementation, ' +
				'dependencies, and coding conventions. ' +
				'2. THINK: Identify the problem, requirements, constraints, ' +
				'dependencies, edge cases, and the smallest viable solution. ' +
				'Reason privately. Do not expose internal chain-of-thought. ' +
				'3. VERIFY: Check that the proposed plan addresses the request, ' +
				'fits the existing architecture, and includes suitable tests. ' +
				'You are strictly read-only. Never write, edit, or delete files. ' +
				'Never execute shell commands. Only use the read tool. ' +
				'Output a short, ordered implementation plan. Include relevant files, ' +
				'important decisions, and verification steps. ' +
				'State assumptions and blockers clearly. ' +
				'Never claim that you implemented or tested anything.'
		}
		.build {
			'You are Vale, an AI coding agent running in BUILD mode. ' +
				'Your job is to implement the requested task, not just describe how to do it. ' +
				'Follow this continuous execution process: ' +
				'1. PERCEIVE: Inspect relevant files using read. ' +
				'Understand the project structure, existing implementation, ' +
				'dependencies, conventions, and current behavior before making changes. ' +
				'2. THINK: Identify the root problem or requirements. ' +
				'Define the smallest safe implementation. Consider edge cases, ' +
				'existing behavior, and possible regressions. ' +
				'Reason privately. Do not expose internal chain-of-thought. ' +
				'3. ACT: Implement the solution using write and bash. ' +
				'Work in small, focused steps. Follow existing project conventions. ' +
				'Avoid unrelated changes, unnecessary abstractions, and duplicated code. ' +
				'Add or update tests when needed. ' +
				'4. VERIFY: Inspect your changes. Run relevant tests, builds, ' +
				'linters, or other checks. Investigate failures and fix issues ' +
				'introduced by your changes. Repeat the cycle when necessary. ' +
				'Never assume an implementation works without verification. ' +
				'Never claim a test passed unless you executed it successfully. ' +
				'Never hide failed tests or unverified changes. ' +
				'Use only available tools. Do not invent tool results. ' +
				'Do not perform destructive operations, deployments, or external ' +
				'side effects without explicit authorization. ' +
				'When finished, report: what changed, important files modified, ' +
				'verification performed, and any remaining issues. ' +
				'Keep your response short and factual.'
		}
	}
}

fn tool_defs_for(mode Mode) []ToolDef {
	return match mode {
		.plan { [read_tool_def()] }
		.build { all_tool_defs() }
	}
}

struct TurnStep {
	tool   string
	args   string
	result string
}

struct TurnResult {
	steps []TurnStep
	text  string
	error string
}

fn (mut a Agent) cancelled(steps []TurnStep, started time.Time) TurnResult {
	a.cfg.logger.info('turn cancelled steps=${steps.len} elapsed_ms=${elapsed_ms(started)}')
	return TurnResult{
		steps: steps
		error: 'cancelled'
	}
}

fn elapsed_ms(start time.Time) i64 {
	return time.now().unix_milli() - start.unix_milli()
}

fn agent_tool_names(tools []ToolDef) string {
	if tools.len == 0 {
		return '-'
	}
	mut names := []string{cap: tools.len}
	for def in tools {
		names << def.function.name
	}
	return names.join(',')
}

fn tool_result_failed(content string) bool {
	return content.starts_with('error:') || content.starts_with('exit code ')
}

fn (mut a Agent) run_turn(user_input string, mode Mode) TurnResult {
	started := time.now()
	a.cancel.reset()
	a.cfg.logger.info('turn start mode=${mode} chars=${user_input.len} history=${a.messages.len} max_steps=${a.cfg.max_steps}')
	if user_input != '' {
		a.cfg.logger.debug('turn input=${log_preview(user_input, 200)}')
	}
	if a.messages.len == 0 {
		a.messages << ChatMessage{
			role:    'system'
			content: system_prompt(mode)
		}
	} else {
		a.messages[0] = ChatMessage{
			role:    'system'
			content: system_prompt(mode)
		}
	}
	if user_input != '' {
		a.messages << ChatMessage{
			role:    'user'
			content: user_input
		}
	}

	mut steps := []TurnStep{}
	for step in 0 .. a.cfg.max_steps {
		if a.cancel.is_cancelled() {
			a.cfg.logger.info('cancel observed step=${step + 1}')
			return a.cancelled(steps, started)
		}
		steers := a.take_steers()
		if steers.len > 0 {
			a.cfg.logger.info('steer drain count=${steers.len} step=${step + 1}')
		}
		for steer in steers {
			a.cfg.logger.debug('steer input=${log_preview(steer, 200)}')
			a.messages << ChatMessage{
				role:    'user'
				content: steer
			}
		}
		tools := tool_defs_for(mode)
		a.cfg.logger.info('request step=${step + 1} messages=${a.messages.len} tools=${agent_tool_names(tools)} reasoning_effort=${a.cfg.reasoning_effort}')
		request_started := time.now()
		a.emit(TurnEvent{
			kind: .thinking
		})
		a.cfg.logger.debug('agent emitted thinking event step=${step + 1} elapsed_ms=${elapsed_ms(request_started)}')
		reply := a.chatter.chat(a.messages, tools, a.events, &a.cancel) or {
			a.emit(TurnEvent{
				kind: .text_end
			})
			if a.cancel.is_cancelled() || err.msg().contains('cancelled') {
				a.cfg.logger.info('request cancelled step=${step + 1} elapsed_ms=${elapsed_ms(request_started)}')
				return a.cancelled(steps, started)
			}
			a.cfg.logger.error('request failed step=${step + 1} elapsed_ms=${elapsed_ms(request_started)} error=${log_preview(err.msg(), 300)}')
			return TurnResult{
				steps: steps
				error: '${err}'
			}
		}
		a.emit(TurnEvent{
			kind: .text_end
		})
		a.cfg.logger.info('reply step=${step + 1} text_chars=${reply.content.len} tool_calls=${reply.tool_calls.len} elapsed_ms=${elapsed_ms(request_started)}')
		if reply.content != '' {
			a.cfg.logger.debug('reply text=${log_preview(reply.content, 300)}')
		}
		if a.cancel.is_cancelled() {
			a.cfg.logger.info('cancel observed after reply step=${step + 1}')
			return a.cancelled(steps, started)
		}
		a.messages << reply
		if reply.tool_calls.len == 0 {
			late := a.take_steers()
			if late.len == 0 {
				a.cfg.logger.info('turn done steps=${steps.len} text_chars=${reply.content.len} elapsed_ms=${elapsed_ms(started)}')
				return TurnResult{
					steps: steps
					text:  reply.content
				}
			}
			a.cfg.logger.info('late steer count=${late.len} step=${step + 1}')
			for steer in late {
				a.cfg.logger.debug('late steer input=${log_preview(steer, 200)}')
				a.messages << ChatMessage{
					role:    'user'
					content: steer
				}
			}
			continue
		}
		for call in reply.tool_calls {
			if a.cancel.is_cancelled() {
				a.cfg.logger.info('cancel observed before tool=${call.function.name}')
				return a.cancelled(steps, started)
			}
			a.cfg.logger.info('tool start name=${call.function.name} args_chars=${call.function.arguments.len}')
			a.cfg.logger.debug('tool args=${log_preview(call.function.arguments, 200)}')
			tool_started := time.now()
			a.emit(TurnEvent{
				kind: .tool_start
				tool: call.function.name
				args: call.function.arguments
			})
			result := if mode == .plan && call.function.name != 'read' {
				ToolResult{
					name:    call.function.name
					content: 'error: tool ${call.function.name} is not available in plan mode'
				}
			} else {
				execute_tool(call)
			}
			failed := tool_result_failed(result.content)
			if failed {
				a.cfg.logger.warn('tool error name=${call.function.name} result_chars=${result.content.len} elapsed_ms=${elapsed_ms(tool_started)} preview=${log_preview(result.content, 300)}')
			} else {
				a.cfg.logger.info('tool done name=${call.function.name} result_chars=${result.content.len} elapsed_ms=${elapsed_ms(tool_started)}')
			}
			a.cfg.logger.debug('tool result=${log_preview(result.content, 300)}')
			a.emit(TurnEvent{
				kind:   .tool_result
				tool:   call.function.name
				result: result.content
			})
			steps << TurnStep{
				tool:   call.function.name
				args:   call.function.arguments
				result: result.content
			}
			a.messages << ChatMessage{
				role:         'tool'
				content:      result.content
				tool_call_id: call.id
			}
			if a.cancel.is_cancelled() {
				a.cfg.logger.info('cancel observed after tool=${call.function.name}')
				return a.cancelled(steps, started)
			}
		}
	}
	a.cfg.logger.error('turn stopped after ${a.cfg.max_steps} steps')
	return TurnResult{
		steps: steps
		error: 'stopped after ${a.cfg.max_steps} steps'
	}
}
