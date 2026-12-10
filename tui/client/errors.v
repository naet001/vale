// Module client is the daemon's HTTP client for the TUI: discovery, token
// auth, typed calls, and the long-poll event loop. It has no bobatea
// dependency, so it is unit-testable without a terminal.
module client

// sanitize flattens arbitrary error/display text onto a single line: control
// characters (newlines, tabs, ESC, ...) become spaces, runs of whitespace
// collapse to one space, and the result is trimmed. Anything the TUI draws
// in a one-row frame must pass through here first — raw transport errors are
// multi-line and their control characters corrupt the terminal frame.
pub fn sanitize(s string) string {
	mut flat := ''
	for r in s.runes() {
		if r < 32 || r == 127 {
			flat += ' '
		} else {
			flat += '${r}'
		}
	}
	mut words := []string{}
	for word in flat.split(' ') {
		if word != '' {
			words << word
		}
	}
	return words.join(' ')
}

// explain_error maps a raw error message (from net/http or an HTTP status
// failure) to a short human cause for status rows and notes. Unknown causes
// fall back to the sanitized raw text (callers clip it to the frame width).
pub fn explain_error(raw string) string {
	lower := raw.to_lower()
	if lower.contains('401') || lower.contains('unauthorized') {
		return 'authentication failed'
	}
	if lower.contains('403') || lower.contains('forbidden') || lower.contains('permission denied') {
		return 'access denied'
	}
	if lower.contains('404')
		|| lower.contains('405')
		|| lower.contains('not found')
		|| lower.contains('method not allowed') {
		return 'daemon API mismatch'
	}
	if lower.contains('429') || lower.contains('too many requests') {
		return 'daemon busy'
	}
	for code in ['500', '502', '503', '504'] {
		if lower.contains(code) {
			return 'daemon error (HTTP ${code})'
		}
	}
	if lower.contains('socket error: 111') || lower.contains('connection refused') {
		return 'connection refused'
	}
	if lower.contains('socket error: 110') || lower.contains('timed out') || lower.contains('timeout') {
		return 'timed out'
	}
	if lower.contains('socket error: 113') || lower.contains('no route to host') {
		return 'host unreachable'
	}
	if lower.contains('dial_tcp failed') || lower.contains('dial tcp') {
		return 'daemon unreachable'
	}
	return sanitize(raw)
}

// detail_lines splits a raw multi-line error into sanitized per-line detail
// for views that show the raw cause (e.g. /doctor). Empty lines drop out.
pub fn detail_lines(raw string) []string {
	mut out := []string{}
	for line in raw.split('\n') {
		clean := sanitize(line)
		if clean != '' {
			out << clean
		}
	}
	if out.len == 0 {
		clean := sanitize(raw)
		if clean != '' {
			out << clean
		}
	}
	return out
}

// host returns the daemon address without a scheme, for one-line status
// text such as `daemon offline (127.0.0.1:8765)`.
pub fn (c &Client) host() string {
	if c.base.starts_with('http://') {
		return c.base[7..]
	}
	if c.base.starts_with('https://') {
		return c.base[8..]
	}
	return c.base
}
