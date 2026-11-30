module main

import bobatea

struct App {
	cfg Config
}

fn (mut app App) init() bobatea.Cmd {
	return bobatea.no_cmd
}

fn copy_app(app App) App {
	return app
}

fn (mut app App) update(msg bobatea.Msg) (bobatea.Model, bobatea.Cmd) {
	if msg is bobatea.KeyMsg {
		key := msg.string()
		if key == 'ctrl+c' || key == 'escape' {
			return copy_app(app), bobatea.quit()
		}
	}
	return copy_app(app), bobatea.no_cmd
}

fn (mut app App) view(mut ctx bobatea.Context) {
	height := ctx.window_height()
	ctx.draw_text(2, 1, 'vale')
	ctx.draw_text(2, 3, 'a tiny agent')
	ctx.draw_text(2, 4, 'model: ${app.cfg.model}')
	ctx.draw_text(2, height - 2, 'ctrl+c to quit')
}

fn (mut app App) clone() bobatea.Model {
	return app
}

fn main() {
	cfg := load_config() or {
		eprintln('vale: ${err}')
		exit(1)
	}
	mut app := App{
		cfg: cfg
	}
	mut program := bobatea.new_program(mut app)
	program.run() or { panic(err) }
}
