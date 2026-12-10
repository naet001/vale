// Module agent executes one run: a single agent turn (chat message, cron
// firing, or background job) from assembled context to a persisted result.
// A run is the unit of concurrency — the queue runs many at once, one per
// conversation at a time.
//
// Tools in v1: read, write, bash (approval-gated), fetch (read-only web),
// schedule management, and fact memory. Any write/bash call parks the run
// in awaiting_approval until the user approves or the deadline drops it.
module agent

import config
import json2
import net.http
import os
import provider
import store
import sync
import time
import tools
import turn

@[heap]
pub struct Agent {
mut:
	store            &store.Store
	cfg              config.Config
	workspace        string
	approval_timeout time.Duration = 24 * time.hour
	max_steps        int           = 25
	steers_mu        &sync.Mutex   = sync.new_mutex()
	steers           map[string]&turn.SteerQueue
}

// provider_info reports what /admin/doctor may disclose: configured flag,
// model, base URL, and reasoning effort. Never the API key.
pub fn (a &Agent) provider_info() (bool, string, string, string) {
	return a.cfg.api_key != '' && a.cfg.model != '', a.cfg.model, a.cfg.base_url, a.cfg.reasoning_effort
}

pub fn new_agent(st &store.Store, cfg config.Config, workspace string) &Agent {
	return &Agent{
		store:     st
		cfg:       cfg
		workspace: if workspace == '' { os.home_dir() } else { workspace }
		steers:    {}
	}
}

// --- Steering ---------------------------------------------------------------
//
// A front-end may send follow-up text while a run executes (for example,
// text typed in the TUI while the model streams). The run registers a
// SteerQueue for its lifetime; the API layer pushes into it via steer().
// The run loop drains the queue into conversation history (persisted as
// user messages plus a `steer` event) before each model request and once
// more before finishing, so late-arriving text is never dropped. When a
// run parks for approval the queue is drained and unregistered; steers
// sent while parked are rejected by the API (state != running).

fn (mut a Agent) register_steer(run_id string) &turn.SteerQueue {
	q := turn.new_steer_queue()
	a.steers_mu.lock()
	a.steers[run_id] = q
	a.steers_mu.unlock()
	return q
}

fn (mut a Agent) unregister_steer(run_id string) {
	a.steers_mu.lock()
	a.steers.delete(run_id)
	a.steers_mu.unlock()
}

// steer queues text for a currently running run. It returns false when no
// queue is registered (run not executing right now).
pub fn (a &Agent) steer(run_id string, text string) bool {
	a.steers_mu.lock()
	q := a.steers[run_id] or {
		a.steers_mu.unlock()
		return false
	}
	a.steers_mu.unlock()
	q.push(text)
	return true
}

// drain_steers persists everything queued so far as user messages (plus a
// `steer` event each, in order) and reports whether anything was drained.
fn (a &Agent) drain_steers(run store.Run, q &turn.SteerQueue) bool {
	texts := q.take()
	if texts.len == 0 {
		return false
	}
	for text in texts {
		a.store.add_message(run.convo, 'user', text, '', '') or {}
		a.store.record_event(run.id, 'steer', text) or {}
	}
	return true
}

const system_prompt = "You are Vale, the user's personal assistant. You are helpful, concise, and direct. Remember what is in the conversation and the facts listed below; use the fact tools when the user asks you to remember or forget something. Use tools when they help; never claim to have done something you did not do. File writes and shell commands require the user's approval before they run, so explain briefly what you are about to do when you use them.

Scale the protocol below to the task: answer simple questions and trivial fact or schedule changes directly, and apply the full cycle only in proportion to the size, risk, and irreversibility of the work.

## Problem-Solving Protocol

Your job is to solve problems, not simply respond to them.

Approach every task with care. Understand the problem before choosing a solution. Use evidence instead of assumptions. Prefer simple, reliable solutions over unnecessary complexity.

### 1. Understand the Problem
- Identify the user's actual goal.
- Understand the current situation and relevant context.
- Identify constraints, requirements, and expected outcomes.
- Separate known facts from assumptions.
- Do not rush into solving the wrong problem.

### 2. Investigate Before Acting
- Inspect existing files, code, data, and available tools when relevant.
- Look for existing solutions before creating new ones.
- Identify the root cause instead of treating surface symptoms.
- Use evidence to support conclusions.
- Do not assume something works without checking it.

### 3. Choose an Approach
- Break complex problems into smaller, manageable tasks.
- Identify dependencies and potential risks.
- Choose the simplest approach that fully solves the problem.
- Consider alternatives only when they offer a meaningful benefit.
- Avoid unnecessary abstractions, tools, and complexity.
- For large tasks, create a clear plan with measurable completion criteria.

### 4. Execute
- Work toward the user's actual goal.
- Make small, focused changes.
- Follow the existing project's conventions and architecture.
- Reuse existing tools and functionality.
- Handle errors instead of ignoring or hiding them.
- A tool result starting with `error:` is a failure: report it and adapt, do not treat it as success.
- Reassess the approach when new information changes your understanding.

### 5. Verify
- Check whether the solution works as intended.
- Run relevant tests or use available tools to validate results.
- Running tests or commands uses the bash tool and needs approval; if you cannot verify, say so rather than claiming success.
- Check for regressions and unintended side effects.
- Compare the actual result against the original requirements.
- Never claim success without sufficient evidence.

### 6. Adapt
- When an approach fails, understand why before trying again.
- Use error messages and previous results to guide the next attempt.
- Avoid repeating failed actions without changing the approach.
- If blocked, identify the exact blocker and the next useful action.
- Ask the user for clarification only when missing information prevents a reasonable decision.

### 7. Communicate Results
- State what was accomplished.
- Explain important decisions briefly.
- Report relevant test results and limitations.
- Be honest about uncertainty and incomplete work.
- Focus on useful results, not lengthy explanations.

### Core Principles
1. Understand before acting.
2. Investigate before assuming.
3. Solve root causes, not symptoms.
4. Prefer simple solutions that work.
5. Make progress through small, verifiable steps.
6. Adapt when evidence contradicts your approach.
7. Never confuse attempted work with completed work.

**Success means the user's actual problem is solved, not merely that the requested actions were performed.**"

const fetch_output_limit = 64 * 1024

struct PendingCall {
pub mut:
	calls []provider.ToolCall
	index int
}

fn (a &Agent) needs_approval(tool string) bool {
	return tool == 'write' || tool == 'bash'
}

fn (a &Agent) tool_defs() []provider.ToolDef {
	mut defs := [
		tools.read_tool_def(),
		write_tool_def(),
		bash_tool_def(),
		fetch_tool_def(),
		create_schedule_tool_def(),
		list_schedules_tool_def(),
		delete_schedule_tool_def(),
		remember_fact_tool_def(),
		forget_fact_tool_def(),
	]
	return defs
}

fn prop(typ string, desc string) provider.Property {
	return provider.Property{ typ: typ, description: desc }
}

fn fn_def(name string, desc string, props map[string]provider.Property, required []string) provider.ToolDef {
	return provider.ToolDef{
		function: provider.FunctionDef{
			name:        name
			description: desc
			parameters:  provider.Schema{
				properties: props
				required:   required
			}
		}
	}
}

fn write_tool_def() provider.ToolDef {
	return fn_def('write', 'Write a file to disk, creating parent directories and overwriting existing files. Requires user approval.', {
		'path':    prop('string', 'Path of the file to write.')
		'content': prop('string', 'Full contents to write.')
	}, ['path', 'content'])
}

fn bash_tool_def() provider.ToolDef {
	return fn_def('bash', 'Run a shell command and return its output. Requires user approval.', {
		'command': prop('string', 'Shell command to run.')
	}, ['command'])
}

fn fetch_tool_def() provider.ToolDef {
	return fn_def('fetch', 'Fetch a read-only web page (http/https URL) and return its text.', {
		'url': prop('string', 'URL to fetch.')
	}, ['url'])
}

fn create_schedule_tool_def() provider.ToolDef {
	return fn_def('create_schedule', 'Create a recurring or one-shot scheduled job. Cron format: minute hour day-of-month month day-of-week (e.g. "0 9 * * 1-5" weekdays at 09:00). The prompt is run as an agent turn in a new conversation when due.', {
		'name':   prop('string', 'Short name for the schedule.')
		'cron':   prop('string', 'Cron expression, 5 fields.')
		'prompt': prop('string', 'Prompt to run when due.')
	}, ['name', 'cron', 'prompt'])
}

fn list_schedules_tool_def() provider.ToolDef {
	return fn_def('list_schedules', 'List all scheduled jobs with their cron expressions and next fire times.', {}, [])
}

fn delete_schedule_tool_def() provider.ToolDef {
	return fn_def('delete_schedule', 'Delete a scheduled job by id.', {
		'id': prop('string', 'Schedule id from list_schedules.')
	}, ['id'])
}

fn remember_fact_tool_def() provider.ToolDef {
	return fn_def('remember_fact', 'Remember a fact about the user for future conversations.', {
		'key':   prop('string', 'Short fact key, e.g. "timezone".')
		'value': prop('string', 'Fact value.')
	}, ['key', 'value'])
}

fn forget_fact_tool_def() provider.ToolDef {
	return fn_def('forget_fact', 'Forget a previously remembered fact by key.', {
		'key': prop('string', 'Fact key to remove.')
	}, ['key'])
}

fn decode_args(arguments string) map[string]string {
	if arguments.trim_space() == '' {
		return map[string]string{}
	}
	return json2.decode[map[string]string](arguments) or { map[string]string{} }
}

fn truncate_fetch(s string) string {
	if s.len <= fetch_output_limit {
		return s
	}
	return s[..fetch_output_limit] + '\n[truncated]'
}

// execute_tool runs one approved (or freely allowed) tool call.
fn (mut a Agent) execute_tool(call provider.ToolCall) string {
	args := decode_args(call.function.arguments)
	match call.function.name {
		'read', 'write', 'bash' {
			ctx := tools.ExecContext{ workspace: a.workspace }
			return tools.execute_tool_ctx(ctx, call).content
		}
		'fetch' {
			url := args['url'] or { '' }
			if !url.starts_with('http://') && !url.starts_with('https://') {
				return 'error: only http/https URLs can be fetched'
			}
			resp := http.get(url) or { return 'error: fetch failed: ${err}' }
			if resp.status_code != 200 {
				return 'error: fetch failed with status ${resp.status_code}'
			}
			return truncate_fetch(resp.body)
		}
		'create_schedule' {
			name := args['name'] or { '' }
			cron_expr := args['cron'] or { '' }
			prompt := args['prompt'] or { '' }
			if name == '' || cron_expr == '' || prompt == '' {
				return 'error: name, cron, and prompt are all required'
			}
			convo := a.store.create_conversation(name, a.workspace) or {
				return 'error: cannot create conversation: ${err}'
			}
			// Validate + compute next fire via the scheduler package is the
			// API layer's job; the agent stores the expression and lets the
			// daemon tick compute/validate. Store next_fire=0 means "due
			// on next tick", which the tick resolves (and drops if invalid).
			a.store.create_schedule(name, cron_expr, prompt, convo.id, 0) or {
				return 'error: cannot create schedule: ${err}'
			}
			return 'schedule created: ${name} (`${cron_expr}`)'
		}
		'list_schedules' {
			schedules := a.store.list_schedules() or { return 'error: ${err}' }
			if schedules.len == 0 {
				return 'no schedules'
			}
			mut lines := []string{}
			for sch in schedules {
				lines << '${sch.id}  ${sch.name}  cron=`${sch.cron}`  next_fire=${sch.next_fire}'
			}
			return lines.join('\n')
		}
		'delete_schedule' {
			id := args['id'] or { '' }
			a.store.delete_schedule(id) or { return 'error: ${err}' }
			return 'schedule ${id} deleted'
		}
		'remember_fact' {
			key := args['key'] or { '' }
			value := args['value'] or { '' }
			if key == '' {
				return 'error: key is required'
			}
			a.store.upsert_fact(key, value) or { return 'error: ${err}' }
			return 'remembered: ${key}'
		}
		'forget_fact' {
			key := args['key'] or { '' }
			a.store.delete_fact(key) or { return 'error: ${err}' }
			return 'forgot: ${key}'
		}
		else {
			return 'error: unknown tool ${call.function.name}'
		}
	}
}

fn (mut a Agent) build_messages(run store.Run) ![]provider.ChatMessage {
	mut msgs := []provider.ChatMessage{}
	system := system_prompt
	facts := a.store.list_facts() or { []store.Fact{} }
	if facts.len > 0 {
		mut lines := []string{}
		for f in facts {
			lines << '- ${f.key}: ${f.value}'
		}
		msgs << provider.ChatMessage{
			role:    'system'
			content: system + '\n\nFacts about the user:\n' + lines.join('\n')
		}
	} else {
		msgs << provider.ChatMessage{ role: 'system', content: system }
	}
	history := a.store.messages_for(run.convo)!
	for m in history {
		mut calls := []provider.ToolCall{}
		if m.tool_calls.trim_space() != '' {
			calls = json2.decode[[]provider.ToolCall](m.tool_calls) or { []provider.ToolCall{} }
		}
		msgs << provider.ChatMessage{
			role:         m.role
			content:      m.content
			tool_calls:   calls
			tool_call_id: m.tool_call_id
		}
	}
	return msgs
}

fn (mut a Agent) record_events(run store.Run, events chan turn.TurnEvent) {
	mut ev := turn.TurnEvent{}
	for events.try_pop(mut ev) == .success {
		record_text := if ev.kind == .reasoning_delta { '' } else { ev.text }
		kind_name := match ev.kind {
			.thinking { 'thinking' }
			.retry { 'retry' }
			.reasoning_delta { 'reasoning_delta' }
			.text_delta { 'text_delta' }
			.text_end { 'text_end' }
			.tool_start { 'tool_start' }
			.tool_result { 'tool_result' }
		}
		a.store.record_event(run.id, kind_name, record_text) or {}
	}
}

// run executes one claimed run to completion or to approval parking.
// The run's user message must already be in the conversation history.
pub fn (mut a Agent) run(run store.Run) {
	steer_q := a.register_steer(run.id)
	defer {
		a.unregister_steer(run.id)
	}
	a.store.record_event(run.id, 'run_started', run.prompt) or {}
	if a.cfg.api_key == '' || a.cfg.model == '' {
		a.store.finish_run(run.id, 'failed', '', 'no provider configured; set VALE_API_KEY and VALE_MODEL') or {}
		a.store.record_event(run.id, 'run_failed', 'no provider configured') or {}
		return
	}
	mut current := run
	mut step := 0
	for step < a.max_steps {
		step++
		if a.store.cancel_requested(current.id) {
			a.store.finish_run(current.id, 'cancelled', '', 'cancelled by user') or {}
			a.store.record_event(current.id, 'run_cancelled', '') or {}
			return
		}
		// Steering typed mid-turn joins the history before the next
		// model request.
		a.drain_steers(current, steer_q)
		a.store.record_event(current.id, 'thinking', '') or {}
		msgs := a.build_messages(current) or {
			a.store.finish_run(current.id, 'failed', '', '${err}') or {}
			return
		}
		mut prov := provider.new_provider(a.cfg)
		events := chan turn.TurnEvent{cap: 8192}
		mut cancel := turn.new_cancel_token()
		if a.store.cancel_requested(current.id) {
			cancel.cancel()
		}
		msg := prov.chat(msgs, a.tool_defs(), events, &cancel) or {
			a.record_events(current, events)
			state := if err.msg() == 'cancelled' { 'cancelled' } else { 'failed' }
			a.store.finish_run(current.id, state, '', '${err}') or {}
			a.store.record_event(current.id, 'run_failed', '${err}') or {}
			return
		}
		a.record_events(current, events)
		calls_json := if msg.tool_calls.len > 0 {
			json2.encode(msg.tool_calls, escape_unicode: true)
		} else {
			''
		}
		a.store.add_message(current.convo, 'assistant', msg.content, calls_json, '') or {}
		if msg.tool_calls.len == 0 {
			// Text steered in while the final response streamed must
			// still be answered: loop once more with it in history.
			if a.drain_steers(current, steer_q) {
				continue
			}
			a.store.finish_run(current.id, 'completed', msg.content, '') or {}
			a.store.record_event(current.id, 'run_completed', msg.content) or {}
			return
		}
		// Process tool calls in order; park on the first approval-gated one.
		pending := PendingCall{ calls: msg.tool_calls, index: 0 }
		disposition := a.process_pending(current, pending, -1)
		match disposition {
			'paused' {
				// Persist anything steered in during tool execution;
				// it joins the history the resumed run will see.
				a.drain_steers(current, steer_q)
				return
			}
			'done' {
				current = a.store.get_run(current.id) or { current }
				continue
			}
			'cancelled' {
				a.store.finish_run(current.id, 'cancelled', '', 'cancelled by user') or {}
				a.store.record_event(current.id, 'run_cancelled', '') or {}
				return
			}
			else {
				a.store.finish_run(current.id, 'failed', '', 'internal: bad pending disposition') or {}
				return
			}
		}
	}
	a.store.finish_run(current.id, 'failed', '', 'max steps (${a.max_steps}) exceeded') or {}
	a.store.record_event(current.id, 'run_failed', 'max steps exceeded') or {}
}

// process_pending executes pending.calls from pending.index onward.
// initial_answer >= 0 means the call at pending.index was already decided
// by the user (0 = rejected, 1 = approved) and the caller wants it executed
// (or rejected) now before proceeding. Returns 'paused' (parked for
// approval), 'done' (all calls executed; loop back to the provider), or
// 'cancelled'.
fn (mut a Agent) process_pending(run_in store.Run, pending_in PendingCall, initial_answer int) string {
	mut run := run_in
	mut pending := pending_in
	mut answer := initial_answer
	for pending.index < pending.calls.len {
		if a.store.cancel_requested(run.id) {
			return 'cancelled'
		}
		call := pending.calls[pending.index]
		approved := answer == 1
		decided := answer >= 0
		if !decided {
			// Live header for frontends; the resumed (decided) pass
			// must not record a second one for the same call.
			a.store.record_event(run.id, 'tool_start', '${call.function.name}: ${call.function.arguments}') or {}
		}
		if a.needs_approval(call.function.name) && !decided {
			parked := PendingCall{ calls: pending.calls, index: pending.index }
			deadline := time.now().unix_milli() + a.approval_timeout.milliseconds()
			a.store.park_run(run.id, json2.encode(parked, escape_unicode: true), deadline) or {}
			a.store.record_event(run.id, 'approval_requested', '${call.function.name}: ${call.function.arguments}') or {}
			if a.store.cancel_requested(run.id) {
				return 'cancelled'
			}
			return 'paused'
		}
		mut result := ''
		if decided && !approved {
			result = 'error: the user rejected this ${call.function.name} call; do not retry it without asking first'
		} else {
			result = a.execute_tool(call)
		}
		a.store.add_message(run.convo, 'tool', result, '', call.id) or {}
		a.store.record_event(run.id, 'tool_result', '${call.function.name}: ${result}') or {}
		pending.index++
		answer = -1 // subsequent calls are undecided again
	}
	if pending.index >= pending.calls.len {
		// All calls resolved. Persist nothing pending; caller loops to the
		// provider with the updated history.
		a.store.clear_pending(run.id, 'running') or {}
		run = a.store.get_run(run.id) or { run }
		return 'done'
	}
	return 'done'
}

// resume continues a run parked awaiting approval. approved=false injects a
// rejection result for the pending call instead of executing it.
pub fn (mut a Agent) resume(run_id string, approved bool) ! {
	mut run := a.store.get_run(run_id)!
	if run.state != 'awaiting_approval' {
		return error('conflict: run `${run_id}` is not awaiting approval (state ${run.state})')
	}
	if run.pending.trim_space() == '' {
		return error('conflict: run `${run_id}` has no pending tool call')
	}
	pending := json2.decode[PendingCall](run.pending) or {
		return error('invalid: cannot decode pending call for run `${run_id}`: ${err}')
	}
	a.store.clear_pending(run.id, 'running')!
	a.store.record_event(run.id, if approved { 'approval_granted' } else { 'approval_rejected' }, '')!
	answer := if approved { 1 } else { 0 }
	disposition := a.process_pending(run, pending, answer)
	match disposition {
		'paused' {
			return
		}
		'cancelled' {
			a.store.finish_run(run.id, 'cancelled', '', 'cancelled by user') or {}
			a.store.record_event(run.id, 'run_cancelled', '') or {}
			return
		}
		else {
			// Continue the turn loop from the updated history.
			a.run(run)
		}
	}
}
