module client

fn test_state_dir_precedence() {
	assert state_dir_from('/xdg', '/appdata', '/home/u', false) == '/xdg/vale'
	assert state_dir_from('', '/appdata', '/home/u', true) == '/appdata/vale'
	assert state_dir_from('', '', '/home/u', false) == '/home/u/.local/state/vale'
	assert state_dir_from('', '', '', false) == ''
}

fn test_new_client_at() {
	c := new_client_at('127.0.0.1:9999', 'secret')
	assert c.addr() == 'http://127.0.0.1:9999'
}
