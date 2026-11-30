module main

enum Mode {
	plan
	build
}

interface Chatter {
mut:
	chat(messages []ChatMessage, tools []ToolDef) !ChatMessage
}

struct Agent {
mut:
	cfg      Config
	chatter  Chatter
	messages []ChatMessage
}

fn new_agent(cfg Config) Agent {
	mut provider := new_provider(cfg)
	return Agent{
		cfg:     cfg
		chatter: provider
	}
}

fn system_prompt(mode Mode) string {
	return match mode {
		.plan {
			'You are vale, a tiny coding agent running in PLAN mode. ' +
				'Inspect the project with the read tool and produce a clear, step-by-step plan. ' +
				'You cannot write files or run commands in plan mode. ' +
				'Do not claim you made changes. Keep the plan short and concrete.'
		}
		.build {
			'You are vale, a tiny coding agent running in BUILD mode. ' +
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

fn (mut a Agent) run_turn(user_input string, mode Mode) TurnResult {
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
	a.messages << ChatMessage{
		role:    'user'
		content: user_input
	}

	mut steps := []TurnStep{}
	for _ in 0 .. a.cfg.max_steps {
		reply := a.chatter.chat(a.messages, tool_defs_for(mode)) or {
			return TurnResult{
				steps: steps
				error: '${err}'
			}
		}
		a.messages << reply
		if reply.tool_calls.len == 0 {
			return TurnResult{
				steps: steps
				text:  reply.content
			}
		}
		for call in reply.tool_calls {
			result := if mode == .plan && call.function.name != 'read' {
				ToolResult{
					name:    call.function.name
					content: 'error: tool ${call.function.name} is not available in plan mode'
				}
			} else {
				execute_tool(call)
			}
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
		}
	}
	return TurnResult{
		steps: steps
		error: 'stopped after ${a.cfg.max_steps} steps'
	}
}
