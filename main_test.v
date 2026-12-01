module main

import bobatea

fn test_ctrl_d_quits() {
	mut app := App{}
	_, cmd := app.update(bobatea.KeyMsg{
		runes:  'ctrl+d'.runes()
		k_type: .special
	})
	assert cmd is bobatea.MsgCmd
	if cmd is bobatea.MsgCmd {
		assert cmd.msg is bobatea.QuitMsg
	}
}

fn test_ctrl_c_does_not_quit() {
	mut app := App{}
	_, cmd := app.update(bobatea.KeyMsg{
		runes:  'ctrl+c'.runes()
		k_type: .special
	})
	assert cmd is bobatea.NoCmd
}

fn test_regular_key_does_not_quit() {
	mut app := App{}
	_, cmd := app.update(bobatea.KeyMsg{
		runes:  'a'.runes()
		k_type: .runes
	})
	assert cmd is bobatea.NoCmd
}
