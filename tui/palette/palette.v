// Module palette holds the pure matching engine behind the TUI's bottom
// palette: the slash-command registry and fuzzy filtering for both commands
// and conversations (the /resume picker). It has no bobatea dependency, so
// it is unit-testable without a terminal. The shell (tui/main.v, tui/view.v)
// owns key handling and painting; this package owns only ranking.
module palette

import tui.client

// Command is one entry in the slash-command palette.
pub struct Command {
pub:
	name     string
	summary  string
	usage    string
	keywords []string
}

// all returns the command registry in display order. The palette keeps this
// order for ties so an empty query lists the commands predictably.
pub fn all() []Command {
	return [
		Command{
			name:     'new'
			summary:  'start a fresh conversation'
			usage:    '/new'
			keywords: ['clear', 'reset', 'fresh', 'context', 'history', 'conversation', 'start']
		},
		Command{
			name:     'resume'
			summary:  'continue a conversation'
			usage:    '/resume'
			keywords: ['continue', 'open', 'find', 'switch', 'conversation', 'history', 'recent',
				'cwd', 'directory']
		},
		Command{
			name:     'doctor'
			summary:  'check daemon, database, and provider'
			usage:    '/doctor'
			keywords: ['diagnostics', 'health', 'status', 'provider', 'database', 'config']
		},
		Command{
			name:     'schedules'
			summary:  'list scheduled jobs (read-only)'
			usage:    '/schedules'
			keywords: ['cron', 'jobs', 'schedule', 'timers']
		},
		Command{
			name:     'facts'
			summary:  'list remembered facts (read-only)'
			usage:    '/facts'
			keywords: ['memory', 'remember', 'facts', 'list']
		},
		Command{
			name:     'cancel'
			summary:  'cancel the active run in this conversation'
			usage:    '/cancel'
			keywords: ['stop', 'abort', 'run', 'interrupt']
		},
		Command{
			name:     'help'
			summary:  'show commands and keys'
			usage:    '/help'
			keywords: ['commands', 'keys', 'tips', 'keybindings', '?']
		},
		Command{
			name:     'quit'
			summary:  'exit'
			usage:    '/quit'
			keywords: ['exit', 'close', 'bye']
		},
	]
}

// find returns the command with the given name (a leading `/` is optional),
// or none.
pub fn find(name string) ?Command {
	mut n := name.trim_space().to_lower()
	if n.starts_with('/') {
		n = n[1..]
	}
	for cmd in all() {
		if cmd.name == n {
			return cmd
		}
	}
	return none
}

fn is_boundary(r rune) bool {
	return r == ` ` || r == `-` || r == `_` || r == `.` || r == `/`
}

// fuzzy_score reports how well query matches candidate as a case-insensitive
// subsequence. It returns none when the query is not a subsequence. Prefix,
// word-start, consecutive, and exact-case matches score higher, so typing "nw"
// ranks "new" ahead of a scattered match.
pub fn fuzzy_score(query string, candidate string) ?int {
	q := query.to_lower().runes()
	if q.len == 0 {
		return 0
	}
	c := candidate.runes()
	cl := candidate.to_lower().runes()
	if q.len > c.len {
		return none
	}
	mut score := 0
	mut pos := 0
	mut previous := -1
	for qi, qr in q {
		mut found := -1
		for i in pos .. cl.len {
			if cl[i] == qr {
				found = i
				break
			}
		}
		if found < 0 {
			return none
		}
		score += 1
		if found == 0 {
			score += 8
		} else if is_boundary(c[found - 1]) {
			score += 6
		}
		if found == previous + 1 {
			score += 4
		}
		if c[found] == q[qi] {
			score += 2
		}
		// Gap penalty keeps compact matches ahead of scattered ones.
		if previous >= 0 {
			score -= found - previous - 1
		}
		previous = found
		pos = found + 1
	}
	// Shorter candidates win ties.
	score += 16 - c.len
	return score
}

fn command_score(cmd Command, query string) ?int {
	mut best := -1
	if name_score := fuzzy_score(query, cmd.name) {
		best = name_score + 3
	}
	for keyword in cmd.keywords {
		if keyword_score := fuzzy_score(query, keyword) {
			if best < 0 || keyword_score > best {
				best = keyword_score
			}
		}
	}
	// Summary words are searchable at face value (no name bonus), so e.g.
	// "database" finds /doctor even without the keyword list.
	for word in cmd.summary.split(' ') {
		if word_score := fuzzy_score(query, word) {
			if best < 0 || word_score > best {
				best = word_score
			}
		}
	}
	if best < 0 {
		return none
	}
	return best
}

struct Match {
	command Command
	score   int
	rank    int
}

// filter_commands returns the commands matching query, best match first. An
// empty query returns the whole registry in display order.
pub fn filter_commands(query string) []Command {
	registry := all()
	if query == '' {
		return registry
	}
	mut matches := []Match{}
	for i, cmd in registry {
		if score := command_score(cmd, query) {
			matches << Match{
				command: cmd
				score:   score
				rank:    i
			}
		}
	}
	// The registry is tiny, so an insertion sort avoids depending on a
	// particular comparison API. Higher score first, then registry order.
	for i in 1 .. matches.len {
		mut j := i
		for j > 0 && (matches[j].score > matches[j - 1].score
			|| (matches[j].score == matches[j - 1].score && matches[j].rank < matches[j - 1].rank)) {
			matches[j - 1], matches[j] = matches[j], matches[j - 1]
			j--
		}
	}
	mut out := []Command{cap: matches.len}
	for m in matches {
		out << m.command
	}
	return out
}

struct ConvMatch {
	conversation client.Conversation
	score        int
	rank         int
}

fn conversation_score(c client.Conversation, query string) ?int {
	mut best := -1
	// Titles are the primary target (bonus like a command name); cwd is
	// searched at face value so `/resume proj` finds that directory's chats.
	if title_score := fuzzy_score(query, c.title) {
		best = title_score + 3
	}
	if cwd_score := fuzzy_score(query, c.cwd) {
		if best < 0 || cwd_score > best {
			best = cwd_score
		}
	}
	if best < 0 {
		return none
	}
	return best
}

// filter_conversations returns conversations matching query (a fuzzy
// subsequence over title and cwd), best match first; score ties break toward
// the newest conversation. An empty query returns everything, newest first.
// The input slice is not modified.
pub fn filter_conversations(query string, convs []client.Conversation) []client.Conversation {
	mut matches := []ConvMatch{}
	for i, c in convs {
		if query == '' {
			matches << ConvMatch{
				conversation: c
				score:        0
				rank:         i
			}
			continue
		}
		if score := conversation_score(c, query) {
			matches << ConvMatch{
				conversation: c
				score:        score
				rank:         i
			}
		}
	}
	// Higher score first, then newest first, then input order for stability.
	for i in 1 .. matches.len {
		mut j := i
		for j > 0 && conv_match_before(matches[j], matches[j - 1]) {
			matches[j - 1], matches[j] = matches[j], matches[j - 1]
			j--
		}
	}
	mut out := []client.Conversation{cap: matches.len}
	for m in matches {
		out << m.conversation
	}
	return out
}

fn conv_match_before(a ConvMatch, b ConvMatch) bool {
	if a.score != b.score {
		return a.score > b.score
	}
	if a.conversation.created_at != b.conversation.created_at {
		return a.conversation.created_at > b.conversation.created_at
	}
	return a.rank < b.rank
}
