module turn

import sync

// TurnEvent is what the running turn reports to the UI. The turn runs on a
// background thread, so everything the transcript needs to show arrives here
// rather than in a single result at the end.
pub enum TurnEventKind {
	thinking
	retry
	reasoning_delta
	text_delta
	text_end
	tool_start
	tool_result
}

pub struct TurnEvent {
pub:
	kind     TurnEventKind
	text     string
	tool     string
	args     string
	result   string
	failed   bool
	buffered bool
}

// CancelToken is a shared one-shot flag. The UI sets it, the turn and the
// streaming provider read it. It is a mutex rather than a channel so that
// reading does not consume the signal and both readers see it.
pub struct CancelToken {
mut:
	mu      &sync.Mutex = sync.new_mutex()
	stopped bool
}

pub fn new_cancel_token() CancelToken {
	return CancelToken{}
}

pub fn (mut c CancelToken) cancel() {
	c.mu.lock()
	c.stopped = true
	c.mu.unlock()
}

pub fn (mut c CancelToken) reset() {
	c.mu.lock()
	c.stopped = false
	c.mu.unlock()
}

pub fn (c CancelToken) is_cancelled() bool {
	c.mu.lock()
	defer {
		c.mu.unlock()
	}
	return c.stopped
}

// SteerQueue holds messages typed while a turn is running. The UI pushes from
// the update thread; the turn drains the queue before its next model request.
@[heap]
pub struct SteerQueue {
mut:
	mu    &sync.Mutex = sync.new_mutex()
	items []string
}

pub fn (mut q SteerQueue) push(text string) {
	q.mu.lock()
	q.items << text
	q.mu.unlock()
}

pub fn (mut q SteerQueue) take() []string {
	q.mu.lock()
	out := q.items.clone()
	q.items = []string{}
	q.mu.unlock()
	return out
}

pub fn (mut q SteerQueue) clear() {
	q.mu.lock()
	q.items = []string{}
	q.mu.unlock()
}

pub fn new_steer_queue() &SteerQueue {
	return &SteerQueue{}
}

pub fn (q SteerQueue) len() int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	return q.items.len
}
