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
	assert c.host() == '127.0.0.1:9999'
}

fn test_sanitize_flattens_multiline_errors() {
	raw := 'dial_tcp failed for address 127.0.0.1:8765\ntried addrs:\n\t127.0.0.1:8765: net: socket error: 111; code: 111'
	assert sanitize(raw) == 'dial_tcp failed for address 127.0.0.1:8765 tried addrs: 127.0.0.1:8765: net: socket error: 111; code: 111'
	assert sanitize('a\x01b\rc  d') == 'a b c d'
	assert sanitize('') == ''
	assert sanitize('\n\t ') == ''
}

fn test_explain_error_maps_known_causes() {
	refused := 'dial_tcp failed for address 127.0.0.1:8765\ntried addrs:\n\t127.0.0.1:8765: net: socket error: 111; code: 111'
	assert explain_error(refused) == 'connection refused'
	assert explain_error('dial tcp: socket error: 110') == 'timed out'
	assert explain_error('request timed out') == 'timed out'
	assert explain_error('socket error: 113') == 'host unreachable'
	assert explain_error('list conversations failed: status 401 unauthorized') == 'authentication failed'
	assert explain_error('doctor failed: status 403') == 'access denied'
	assert explain_error('status 404 Not Found') == 'daemon API mismatch'
	assert explain_error('status 429') == 'daemon busy'
	assert explain_error('send failed: status 503 Service Unavailable') == 'daemon error (HTTP 503)'
}

fn test_explain_error_fallback_is_sanitized() {
	assert explain_error('weird\nfailure\there') == 'weird failure here'
}

fn test_detail_lines_splits_and_sanitizes() {
	raw := 'dial_tcp failed for address 127.0.0.1:8765\ntried addrs:\n\t127.0.0.1:8765: net: socket error: 111; code: 111\n'
	assert detail_lines(raw) == [
		'dial_tcp failed for address 127.0.0.1:8765',
		'tried addrs:',
		'127.0.0.1:8765: net: socket error: 111; code: 111',
	]
	assert detail_lines('').len == 0
	assert detail_lines('one\n\ntwo') == ['one', 'two']
}
