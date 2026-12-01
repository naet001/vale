module main

import sync

enum Mode {
	plan
	build
}

// TurnEvent is what the running turn reports to the UI. The turn runs on a
// background thread, so everything the transcript needs to show arrives here
// rather than in a single result at the end.
enum TurnEventKind {
	thinking
	text_delta
	text_end
	tool_start
	tool_result
}

struct TurnEvent {
	kind   TurnEventKind
	text   string
	tool   string
	args   string
	result string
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
			'You are vale, a coding agent running in PLAN mode. ' +
				'Inspect the project with the read tool and produce a clear, step-by-step plan. ' +
				'You cannot write files or run commands in plan mode. ' +
				'Do not claim you made changes. Keep the plan short and concrete.'
		}
		.build {
			'You are vale, a coding agent running in BUILD mode. ' +
				'Use read to inspect files, write to create or edit files, and bash to run commands. ' +
				'Work in small steps and verify your changes. Keep replies short.'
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

fn (mut a Agent) cancelled(steps []TurnStep) TurnResult {
	return TurnResult{
		steps: steps
		error: 'cancelled'
	}
}

fn (mut a Agent) run_turn(user_input string, mode Mode) TurnResult {
	a.cancel.reset()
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
	for _ in 0 .. a.cfg.max_steps {
		if a.cancel.is_cancelled() {
			return a.cancelled(steps)
		}
		for steer in a.take_steers() {
			a.messages << ChatMessage{
				role:    'user'
				content: steer
			}
		}
		a.emit(TurnEvent{
			kind: .thinking
		})
		reply := a.chatter.chat(a.messages, tool_defs_for(mode), a.events, &a.cancel) or {
			a.emit(TurnEvent{
				kind: .text_end
			})
			if a.cancel.is_cancelled() || err.msg().contains('cancelled') {
				return a.cancelled(steps)
			}
			return TurnResult{
				steps: steps
				error: '${err}'
			}
		}
		a.emit(TurnEvent{
			kind: .text_end
		})
		if a.cancel.is_cancelled() {
			return a.cancelled(steps)
		}
		a.messages << reply
		if reply.tool_calls.len == 0 {
			late := a.take_steers()
			if late.len == 0 {
				return TurnResult{
					steps: steps
					text:  reply.content
				}
			}
			for steer in late {
				a.messages << ChatMessage{
					role:    'user'
					content: steer
				}
			}
			continue
		}
		for call in reply.tool_calls {
			if a.cancel.is_cancelled() {
				return a.cancelled(steps)
			}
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
				return a.cancelled(steps)
			}
		}
	}
	return TurnResult{
		steps: steps
		error: 'stopped after ${a.cfg.max_steps} steps'
	}
}
