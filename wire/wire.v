// Module wire defines the JSON protocol shared by the vale daemon, its
// server, and every frontend client. It imports nothing from vale itself so
// the server and clients can both depend on it without cycles.
//
// Event envelopes are sequenced per session: seq starts at 1 and increases
// by one for every event the daemon appends. A client reconnecting with
// ?after=<last seq> replays exactly what it missed. reasoning_delta events
// carry text only on the live stream; a persisted replay must never contain
// reasoning text (see docs/api.md).
module wire

// Event kinds emitted by the daemon.
pub const kind_user_message = 'user_message'
pub const kind_steer = 'steer'
pub const kind_turn_started = 'turn_started'
pub const kind_turn_completed = 'turn_completed'
pub const kind_turn_failed = 'turn_failed'
pub const kind_turn_cancelled = 'turn_cancelled'
pub const kind_shell_started = 'shell_started'
pub const kind_shell_result = 'shell_result'
pub const kind_session_cleared = 'session_cleared'
pub const kind_thinking = 'thinking'
pub const kind_retry = 'retry'
pub const kind_reasoning_delta = 'reasoning_delta'
pub const kind_text_delta = 'text_delta'
pub const kind_text_end = 'text_end'
pub const kind_tool_start = 'tool_start'
pub const kind_tool_result = 'tool_result'

pub struct Event {
pub mut:
	v          int
	id         string
	seq        i64
	session_id string
	turn_id    string
	ts         i64
	kind       string
	text       string
	tool       string
	args       string
	result     string
	failed     bool
	buffered   bool
	exit_code  int
	error      string
}

pub struct CreateSessionRequest {
pub mut:
	workspace string
	model     string
	mode      string
}

pub struct SessionInfo {
pub mut:
	id             string
	workspace      string
	model          string
	mode           string
	state          string // idle | running
	active_turn_id string
	head_seq       i64
	created_at     i64
}

pub struct TurnRequest {
pub mut:
	text   string
	mode   string // build | plan; empty uses the session default
	skills []string
	files  []string
}

pub struct TurnAccepted {
pub mut:
	ok         bool
	session_id string
	turn_id    string
}

pub struct SteerRequest {
pub mut:
	text string
}

pub struct ShellRequest {
pub mut:
	command         string
	include_context bool
}

pub struct ShellAccepted {
pub mut:
	ok         bool
	session_id string
	id         string
}

pub struct EventsResponse {
pub mut:
	events   []Event
	head_seq i64
}

pub struct SessionsResponse {
pub mut:
	sessions []SessionInfo
}

pub struct OkResponse {
pub mut:
	ok bool
}

pub struct ErrorDetail {
pub mut:
	code    string
	message string
}

pub struct ErrorBody {
pub mut:
	error ErrorDetail
}

pub fn error_body(code string, message string) ErrorBody {
	return ErrorBody{
		error: ErrorDetail{
			code:    code
			message: message
		}
	}
}
