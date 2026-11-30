module main

import bobatea

fn main() {
	cfg := load_config() or {
		eprintln('vale: ${err}')
		exit(1)
	}
	mut state := &AgentState{
		agent: new_agent(cfg)
	}
	mut app := App{
		cfg:        cfg
		state:      state
		transcript: [
			Line{
				kind: .info
				text: 'vale — a tiny agent. Tab switches plan/build.'
			},
		]
	}
	mut program := bobatea.new_program(mut app)
	program.run() or { panic(err) }
}
