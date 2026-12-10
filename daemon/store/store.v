// Module store is the only package that touches SQLite. One connection,
// opened at daemon startup, serialized behind a mutex: the scheduler, the
// worker pool, the agent, and the API all share it through this layer and
// never see the raw handle.
module store

import db.sqlite
import os
import sync
import time

@[heap]
pub struct Store {
pub:
	path string
mut:
	db  sqlite.DB
	mu  &sync.Mutex = sync.new_mutex()
	seq int
}

pub struct Conversation {
pub:
	id         string
	title      string
	cwd        string
	created_at i64
}

pub struct Message {
pub:
	id           i64
	conversation string
	role         string
	content      string
	tool_calls   string
	tool_call_id string
	ts           i64
}

pub struct Fact {
pub:
	id    i64
	key   string
	value string
	ts    i64
}

pub struct Schedule {
pub:
	id        string
	name      string
	cron      string
	prompt    string
	convo     string
	enabled   bool
	next_fire i64
	last_fire i64
	created   i64
}

pub struct Run {
pub mut:
	id                string
	schedule          string
	convo             string
	kind              string // chat | cron
	prompt            string
	state             string // queued|running|awaiting_approval|completed|failed|cancelled|approval_timeout
	result            string
	error             string
	pending           string // JSON: PendingCall while awaiting approval
	approval_deadline i64
	cancel_requested  bool
	created           i64
	started           i64
	finished          i64
}

pub struct Event {
pub:
	seq   i64
	run   string
	convo string
	kind  string
	text  string
	ts    i64
}

fn now_ms() i64 {
	return time.now().unix_milli()
}

// open_store opens (creating if needed) the database at path, enables WAL and
// applies migrations. Path ':memory:' is supported for tests.
pub fn open_store(path string) !&Store {
	parent := os.dir(path)
	if parent != '' && parent != '.' && path != ':memory:' {
		os.mkdir_all(parent, mode: 0o700) or { return error('cannot create ${parent}: ${err}') }
	}
	mut db := sqlite.connect(path)!
	// WAL via raw pragma: this V version's JournalMode enum has no .wal.
	db.exec('PRAGMA journal_mode=WAL;')!
	db.exec('PRAGMA foreign_keys=ON;')!
	db.exec('PRAGMA synchronous=NORMAL;')!
	db.busy_timeout(5000)
	mut s := &Store{ db: db, path: path }
	s.mu.lock()
	defer { s.mu.unlock() }
	s.migrate()!
	return s
}

fn (mut s Store) migrate() ! {
	version := s.db.q_int('PRAGMA user_version;') or { 0 }
	if version >= 2 {
		return
	}
	mut db := &s.db
	db.exec('BEGIN IMMEDIATE;')!
	defer {
		db.rollback() or {}
	}
	if version == 0 {
		// sqlite3_prepare handles one statement at a time, so run DDL singly.
		for stmt in schema_sql.split(';') {
			trimmed := stmt.trim_space()
			if trimmed != '' {
				db.exec(trimmed)!
			}
		}
	} else {
		// v1 -> v2: conversations gain a cwd column (directory the creating
		// frontend was running in; used for TUI /resume scoping).
		db.exec("ALTER TABLE conversations ADD COLUMN cwd TEXT NOT NULL DEFAULT ''")!
	}
	db.exec('PRAGMA user_version=2;')!
	db.commit()!
}

const schema_sql = "
CREATE TABLE IF NOT EXISTS conversations (
	id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', cwd TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS messages (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	conversation TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL DEFAULT '',
	tool_calls TEXT NOT NULL DEFAULT '', tool_call_id TEXT NOT NULL DEFAULT '',
	ts INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conversation, id);
CREATE TABLE IF NOT EXISTS facts (
	id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL UNIQUE, value TEXT NOT NULL, ts INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS schedules (
	id TEXT PRIMARY KEY, name TEXT NOT NULL, cron TEXT NOT NULL, prompt TEXT NOT NULL,
	conversation TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
	next_fire INTEGER NOT NULL DEFAULT 0, last_fire INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS runs (
	id TEXT PRIMARY KEY, schedule TEXT NOT NULL DEFAULT '', conversation TEXT NOT NULL,
	kind TEXT NOT NULL, prompt TEXT NOT NULL, state TEXT NOT NULL,
	result TEXT NOT NULL DEFAULT '', error TEXT NOT NULL DEFAULT '',
	pending TEXT NOT NULL DEFAULT '', approval_deadline INTEGER NOT NULL DEFAULT 0,
	cancel_requested INTEGER NOT NULL DEFAULT 0,
	created INTEGER NOT NULL, started INTEGER NOT NULL DEFAULT 0, finished INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_runs_state ON runs(state, created);
CREATE TABLE IF NOT EXISTS events (
	seq INTEGER PRIMARY KEY AUTOINCREMENT, run TEXT NOT NULL, kind TEXT NOT NULL, text TEXT NOT NULL, ts INTEGER NOT NULL
);
"

pub fn (mut s Store) close() ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.close()!
}

fn (mut s Store) new_id(prefix string) string {
	s.seq++
	return '${prefix}_${time.now().unix_nano()}_${s.seq}_${os.getpid()}'
}

fn row_str(row sqlite.Row, col string) string {
	return row.get_string(col)
}

fn row_int(row sqlite.Row, col string) !i64 {
	v := row.get_string(col)
	if v == '' {
		return 0
	}
	return v.i64()
}

// --- conversations & messages -------------------------------------------

pub fn (mut s Store) create_conversation(title string, cwd string) !Conversation {
	s.mu.lock()
	defer { s.mu.unlock() }
	id := s.new_id('conv')
	ts := now_ms()
	s.db.exec_param_many('INSERT INTO conversations (id,title,cwd,created_at) VALUES (?,?,?,?)', [
		id,
		title,
		cwd,
		ts.str(),
	])!
	return Conversation{ id: id, title: title, cwd: cwd, created_at: ts }
}

pub fn (mut s Store) list_conversations() ![]Conversation {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec('SELECT id,title,cwd,created_at FROM conversations ORDER BY created_at DESC')!
	mut out := []Conversation{}
	for r in rows {
		out << Conversation{
			id:         row_str(r, 'id')
			title:      row_str(r, 'title')
			cwd:        row_str(r, 'cwd')
			created_at: row_int(r, 'created_at') or { 0 }
		}
	}
	return out
}

pub fn (mut s Store) conversation_exists(id string) bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec_param_many('SELECT COUNT(*) AS n FROM conversations WHERE id=?', [id]) or {
		return false
	}
	if rows.len == 0 {
		return false
	}
	return rows[0].get_string('n') != '0'
}

pub fn (mut s Store) add_message(conv string, role string, content string, tool_calls string, tool_call_id string) !i64 {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('INSERT INTO messages (conversation,role,content,tool_calls,tool_call_id,ts) VALUES (?,?,?,?,?,?)',
		[conv, role, content, tool_calls, tool_call_id, now_ms().str()])!
	return s.db.last_insert_rowid()
}

pub fn (mut s Store) messages_for(conv string) ![]Message {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec_param_many('SELECT id,conversation,role,content,tool_calls,tool_call_id,ts FROM messages WHERE conversation=? ORDER BY id ASC',
		[conv])!
	mut out := []Message{}
	for r in rows {
		out << Message{
			id:           row_int(r, 'id') or { 0 }
			conversation: row_str(r, 'conversation')
			role:         row_str(r, 'role')
			content:      row_str(r, 'content')
			tool_calls:   row_str(r, 'tool_calls')
			tool_call_id: row_str(r, 'tool_call_id')
			ts:           row_int(r, 'ts') or { 0 }
		}
	}
	return out
}

// --- facts ---------------------------------------------------------------

pub fn (mut s Store) upsert_fact(key string, value string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('INSERT INTO facts (key,value,ts) VALUES (?,?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, ts=excluded.ts',
		[key, value, now_ms().str()])!
}

pub fn (mut s Store) delete_fact(key string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('DELETE FROM facts WHERE key=?', [key])!
}

pub fn (mut s Store) list_facts() ![]Fact {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec('SELECT id,key,value,ts FROM facts ORDER BY key ASC')!
	mut out := []Fact{}
	for r in rows {
		out << Fact{
			id:    row_int(r, 'id') or { 0 }
			key:   row_str(r, 'key')
			value: row_str(r, 'value')
			ts:    row_int(r, 'ts') or { 0 }
		}
	}
	return out
}

// --- schedules -----------------------------------------------------------

pub fn (mut s Store) create_schedule(name string, cron_expr string, prompt string, convo string, next_fire i64) !Schedule {
	s.mu.lock()
	defer { s.mu.unlock() }
	id := s.new_id('sch')
	ts := now_ms()
	s.db.exec_param_many('INSERT INTO schedules (id,name,cron,prompt,conversation,enabled,next_fire,last_fire,created) VALUES (?,?,?,?,?,1,?,0,?)',
		[id, name, cron_expr, prompt, convo, next_fire.str(), ts.str()])!
	return Schedule{
		id:        id
		name:      name
		cron:      cron_expr
		prompt:    prompt
		convo:     convo
		enabled:   true
		next_fire: next_fire
		last_fire: 0
		created:   ts
	}
}

fn schedule_from_row(r sqlite.Row) Schedule {
	return Schedule{
		id:        row_str(r, 'id')
		name:      row_str(r, 'name')
		cron:      row_str(r, 'cron')
		prompt:    row_str(r, 'prompt')
		convo:     row_str(r, 'conversation')
		enabled:   row_str(r, 'enabled') == '1'
		next_fire: row_int(r, 'next_fire') or { 0 }
		last_fire: row_int(r, 'last_fire') or { 0 }
		created:   row_int(r, 'created') or { 0 }
	}
}

const schedule_cols = 'id,name,cron,prompt,conversation,enabled,next_fire,last_fire,created'

pub fn (mut s Store) list_schedules() ![]Schedule {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec('SELECT ${schedule_cols} FROM schedules ORDER BY created ASC')!
	mut out := []Schedule{}
	for r in rows {
		out << schedule_from_row(r)
	}
	return out
}

pub fn (mut s Store) due_schedules(now i64) ![]Schedule {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec_param_many('SELECT ${schedule_cols} FROM schedules WHERE enabled=1 AND next_fire>0 AND next_fire<=? ORDER BY next_fire ASC',
		[now.str()])!
	mut out := []Schedule{}
	for r in rows {
		out << schedule_from_row(r)
	}
	return out
}

// pending_schedules returns enabled schedules whose next fire has not been
// resolved yet (created by the agent's create_schedule tool, which stores
// next_fire=0). The tick resolves them via the scheduler.
pub fn (mut s Store) pending_schedules() ![]Schedule {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec('SELECT ${schedule_cols} FROM schedules WHERE enabled=1 AND next_fire=0 ORDER BY created ASC')!
	mut out := []Schedule{}
	for r in rows {
		out << schedule_from_row(r)
	}
	return out
}

pub fn (mut s Store) advance_schedule(id string, next_fire i64, fired_at i64) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('UPDATE schedules SET next_fire=?, last_fire=? WHERE id=?', [
		next_fire.str(),
		fired_at.str(),
		id,
	])!
}

pub fn (mut s Store) delete_schedule(id string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('DELETE FROM schedules WHERE id=?', [id])!
}

// --- runs ----------------------------------------------------------------

pub fn (mut s Store) create_run(schedule string, convo string, kind string, prompt string) !Run {
	s.mu.lock()
	defer { s.mu.unlock() }
	id := s.new_id('run')
	ts := now_ms()
	s.db.exec_param_many('INSERT INTO runs (id,schedule,conversation,kind,prompt,state,created) VALUES (?,?,?,?,?,?,?)',
		[id, schedule, convo, kind, prompt, 'queued', ts.str()])!
	return Run{
		id:       id
		schedule: schedule
		convo:    convo
		kind:     kind
		prompt:   prompt
		state:    'queued'
		created:  ts
	}
}

fn run_from_row(r sqlite.Row) Run {
	return Run{
		id:                row_str(r, 'id')
		schedule:          row_str(r, 'schedule')
		convo:             row_str(r, 'conversation')
		kind:              row_str(r, 'kind')
		prompt:            row_str(r, 'prompt')
		state:             row_str(r, 'state')
		result:            row_str(r, 'result')
		error:             row_str(r, 'error')
		pending:           row_str(r, 'pending')
		approval_deadline: row_int(r, 'approval_deadline') or { 0 }
		cancel_requested:  row_str(r, 'cancel_requested') == '1'
		created:           row_int(r, 'created') or { 0 }
		started:           row_int(r, 'started') or { 0 }
		finished:          row_int(r, 'finished') or { 0 }
	}
}

const run_cols = 'id,schedule,conversation,kind,prompt,state,result,error,pending,approval_deadline,cancel_requested,created,started,finished'

pub fn (mut s Store) get_run(id string) !Run {
	s.mu.lock()
	defer { s.mu.unlock() }
	row := s.db.exec_param_many('SELECT ${run_cols} FROM runs WHERE id=?', [id])!
	if row.len == 0 {
		return error('not_found: run `${id}`')
	}
	return run_from_row(row[0])
}

pub fn (mut s Store) list_runs(limit int) ![]Run {
	s.mu.lock()
	defer { s.mu.unlock() }
	n := if limit > 0 { limit } else { 50 }
	rows := s.db.exec('SELECT ${run_cols} FROM runs ORDER BY created DESC LIMIT ${n}')!
	mut out := []Run{}
	for r in rows {
		out << run_from_row(r)
	}
	return out
}

// claim_next_run atomically moves the oldest queued run to running.
pub fn (mut s Store) claim_next_run() !Run {
	s.mu.lock()
	defer { s.mu.unlock() }
	mut db := &s.db
	db.exec('BEGIN IMMEDIATE;')!
	defer {
		db.rollback() or {}
	}
	rows := db.exec("SELECT ${run_cols} FROM runs WHERE state='queued' ORDER BY created ASC LIMIT 1")!
	if rows.len == 0 {
		db.rollback()!
		return error('empty')
	}
	mut run := run_from_row(rows[0])
	db.exec_param_many('UPDATE runs SET state=?, started=? WHERE id=?', [
		'running',
		now_ms().str(),
		run.id,
	])!
	db.commit()!
	run.state = 'running'
	run.started = now_ms()
	return run
}

pub fn (mut s Store) set_run_state(id string, state string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('UPDATE runs SET state=? WHERE id=?', [state, id])!
}

pub fn (mut s Store) finish_run(id string, state string, result string, err_text string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many("UPDATE runs SET state=?, result=?, error=?, pending='', approval_deadline=0, finished=? WHERE id=?",
		[state, result, err_text, now_ms().str(), id])!
}

pub fn (mut s Store) park_run(id string, pending string, deadline i64) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('UPDATE runs SET state=?, pending=?, approval_deadline=? WHERE id=?',
		['awaiting_approval', pending, deadline.str(), id])!
}

pub fn (mut s Store) clear_pending(id string, state string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many("UPDATE runs SET state=?, pending='', approval_deadline=0, started=? WHERE id=?",
		[state, now_ms().str(), id])!
}

pub fn (mut s Store) request_cancel(id string) !bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	run := s.get_run_locked(id) or { return false }
	if run.state == 'queued' {
		s.db.exec_param_many('UPDATE runs SET state=?, finished=? WHERE id=?', [
			'cancelled',
			now_ms().str(),
			id,
		])!
		return true
	}
	if run.state == 'running' || run.state == 'awaiting_approval' {
		s.db.exec_param_many('UPDATE runs SET cancel_requested=1 WHERE id=?', [id])!
		return true
	}
	return false
}

pub fn (mut s Store) cancel_requested(id string) bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	run := s.get_run_locked(id) or { return false }
	return run.cancel_requested
}

// get_run_locked assumes s.mu is held.
fn (mut s Store) get_run_locked(id string) !Run {
	rows := s.db.exec_param_many('SELECT ${run_cols} FROM runs WHERE id=?', [id])!
	if rows.len == 0 {
		return error('not_found: run `${id}`')
	}
	return run_from_row(rows[0])
}

// expire_approvals drops runs parked past their approval deadline. Returns
// the expired runs so the caller can leave a note in each conversation.
pub fn (mut s Store) expire_approvals(now i64) ![]Run {
	s.mu.lock()
	defer { s.mu.unlock() }
	rows := s.db.exec_param_many('SELECT ${run_cols} FROM runs WHERE state=? AND approval_deadline>0 AND approval_deadline<=?',
		['awaiting_approval', now.str()])!
	mut out := []Run{}
	for r in rows {
		mut run := run_from_row(r)
		s.db.exec_param_many("UPDATE runs SET state=?, pending='', approval_deadline=0, finished=? WHERE id=?",
			['approval_timeout', now.str(), run.id])!
		run.state = 'approval_timeout'
		out << run
	}
	return out
}

// recover_interrupted returns runs left 'running' by a previous process to
// 'queued', so restarts do not strand work.
pub fn (mut s Store) recover_interrupted() ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec("UPDATE runs SET state='queued', started=0 WHERE state='running'")!
}

// --- events --------------------------------------------------------------

pub fn (mut s Store) record_event(run string, kind string, text string) ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.db.exec_param_many('INSERT INTO events (run,kind,text,ts) VALUES (?,?,?,?)', [
		run,
		kind,
		text,
		now_ms().str(),
	])!
}

pub fn (mut s Store) events_after(after i64, limit int) !([]Event, i64) {
	s.mu.lock()
	defer { s.mu.unlock() }
	n := if limit > 0 { limit } else { 200 }
	rows := s.db.exec_param_many("SELECT e.seq,e.run,e.kind,e.text,e.ts,COALESCE(r.conversation,'') AS convo FROM events e LEFT JOIN runs r ON r.id=e.run WHERE e.seq>? ORDER BY e.seq ASC LIMIT ?",
		[after.str(), n.str()])!
	mut out := []Event{}
	mut head := after
	for r in rows {
		seq := row_int(r, 'seq') or { 0 }
		head = seq
		out << Event{
			seq:   seq
			run:   row_str(r, 'run')
			convo: row_str(r, 'convo')
			kind:  row_str(r, 'kind')
			text:  row_str(r, 'text')
			ts:    row_int(r, 'ts') or { 0 }
		}
	}
	if out.len == 0 {
		// head still reports the true tail so clients can detect resync.
		row := s.db.exec_one('SELECT COALESCE(MAX(seq),0) AS n FROM events') or { return out, after }
		head = row.get_string('n').i64()
	}
	return out, head
}

pub struct DoctorStats {
pub:
	conversations  int
	schedules      int
	facts          int
	runs_queued    int
	runs_running   int
	runs_awaiting  int
	schema_version int
}

// doctor_stats returns the counts /admin/doctor reports. Counts only — no
// content ever leaves the store through this path.
pub fn (mut s Store) doctor_stats() !DoctorStats {
	s.mu.lock()
	defer { s.mu.unlock() }
	count := fn (db sqlite.DB, query string) int {
		row := db.exec_one(query) or { return 0 }
		return row.get_string('n').int()
	}
	version := s.db.q_int('PRAGMA user_version;') or { 0 }
	return DoctorStats{
		conversations:  count(s.db, 'SELECT COUNT(*) AS n FROM conversations')
		schedules:      count(s.db, 'SELECT COUNT(*) AS n FROM schedules')
		facts:          count(s.db, 'SELECT COUNT(*) AS n FROM facts')
		runs_queued:    count(s.db, "SELECT COUNT(*) AS n FROM runs WHERE state='queued'")
		runs_running:   count(s.db, "SELECT COUNT(*) AS n FROM runs WHERE state='running'")
		runs_awaiting:  count(s.db, "SELECT COUNT(*) AS n FROM runs WHERE state='awaiting_approval'")
		schema_version: version
	}
}
