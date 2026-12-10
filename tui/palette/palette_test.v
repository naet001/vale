module palette

import tui.client

fn names(cmds []Command) []string {
	mut out := []string{cap: cmds.len}
	for cmd in cmds {
		out << cmd.name
	}
	return out
}

fn conv(ids []client.Conversation) []string {
	mut out := []string{cap: ids.len}
	for c in ids {
		out << c.id
	}
	return out
}

fn test_all_lists_the_commands() {
	assert names(all()) == ['new', 'resume', 'doctor', 'schedules', 'facts', 'cancel', 'help',
		'quit']
}

fn test_find_returns_a_command_or_none() {
	found := find('new') or { panic('new should exist') }
	assert found.name == 'new'
	assert find('/resume') != none
	assert find('DOCTOR') != none
	assert find('schedules') != none
	assert find('facts') != none
	assert find('help') != none
	assert find('quit') != none
	if _ := find('missing') {
		assert false
	}
}

fn test_fuzzy_score_accepts_subsequence() {
	// "nw" is a subsequence of "new" but not a prefix.
	assert fuzzy_score('nw', 'new') != none
	assert fuzzy_score('n', 'new') != none
	assert fuzzy_score('h', 'help') != none
}

fn test_fuzzy_score_rejects_missing_characters() {
	assert fuzzy_score('xyz', 'new') == none
	assert fuzzy_score('help', 'he') == none
}

fn test_fuzzy_score_prefers_prefix_and_compact_matches() {
	prefix := fuzzy_score('n', 'new') or { panic('expected a match') }
	scattered := fuzzy_score('n', 'initialization') or { panic('expected a match') }
	assert prefix > scattered
	compact := fuzzy_score('in', 'init') or { panic('expected a match') }
	gapped := fuzzy_score('in', 'initialization') or { panic('expected a match') }
	assert compact > gapped
}

fn test_filter_empty_query_returns_registry_order() {
	assert names(filter_commands('')) == ['new', 'resume', 'doctor', 'schedules', 'facts', 'cancel',
		'help', 'quit']
}

fn test_filter_prefers_direct_name_matches() {
	// Keywords may also match, but an exact name match must rank first.
	assert filter_commands('n')[0].name == 'new'
	assert filter_commands('re')[0].name == 'resume'
	assert filter_commands('do')[0].name == 'doctor'
	assert filter_commands('h')[0].name == 'help'
	assert filter_commands('doctor')[0].name == 'doctor'
	assert filter_commands('sched')[0].name == 'schedules'
}

fn test_filter_matches_keywords_and_summary() {
	assert filter_commands('clear')[0].name == 'new'
	assert filter_commands('fresh')[0].name == 'new'
	assert filter_commands('continue')[0].name == 'resume'
	assert filter_commands('switch')[0].name == 'resume'
	assert filter_commands('provider')[0].name == 'doctor'
	assert filter_commands('database')[0].name == 'doctor'
	assert filter_commands('cron')[0].name == 'schedules'
	assert filter_commands('memory')[0].name == 'facts'
	assert filter_commands('keys')[0].name == 'help'
	assert filter_commands('exit')[0].name == 'quit'
}

fn test_filter_returns_no_matches() {
	assert filter_commands('zzz').len == 0
}

fn sample_convs() []client.Conversation {
	return [
		client.Conversation{
			id:         'old-mig'
			title:      'migration notes'
			cwd:        '/home/u/proj'
			created_at: 100
		},
		client.Conversation{
			id:         'new-notes'
			title:      'random notes'
			cwd:        '/home/u/other'
			created_at: 300
		},
		client.Conversation{
			id:         'mid-proj'
			title:      'planning'
			cwd:        '/work/proj'
			created_at: 200
		},
	]
}

fn test_filter_conversations_empty_query_newest_first() {
	got := filter_conversations('', sample_convs())
	assert conv(got) == ['new-notes', 'mid-proj', 'old-mig']
}

fn test_filter_conversations_matches_title() {
	got := filter_conversations('mig', sample_convs())
	assert conv(got) == ['old-mig']
}

fn test_filter_conversations_matches_cwd() {
	// Both /home/u/proj and /work/proj contain "proj"; equal-quality fuzzy
	// hits on cwd fall back to recency.
	got := filter_conversations('proj', sample_convs())
	assert got.len == 2
	assert got[0].id == 'mid-proj'
	assert got[1].id == 'old-mig'
}

fn test_filter_conversations_score_beats_recency() {
	convs := [
		client.Conversation{
			id:         'new-scattered'
			title:      'mxyz ixyz g'
			cwd:        '/elsewhere'
			created_at: 999
		},
		client.Conversation{
			id:         'old-compact'
			title:      'mig'
			cwd:        '/elsewhere'
			created_at: 1
		},
	]
	got := filter_conversations('mig', convs)
	assert got.len == 2
	assert got[0].id == 'old-compact'
	assert got[1].id == 'new-scattered'
}

fn test_filter_conversations_recency_breaks_ties() {
	convs := [
		client.Conversation{
			id:         'older'
			title:      'Alpha'
			cwd:        '/p'
			created_at: 10
		},
		client.Conversation{
			id:         'newer'
			title:      'Alpha'
			cwd:        '/p'
			created_at: 20
		},
	]
	got := filter_conversations('alpha', convs)
	assert conv(got) == ['newer', 'older']
}

fn test_filter_conversations_no_matches() {
	assert filter_conversations('zzzz', sample_convs()).len == 0
}

fn test_filter_conversations_does_not_mutate_input() {
	mut convs := sample_convs()
	_ = filter_conversations('', convs)
	assert conv(convs) == ['old-mig', 'new-notes', 'mid-proj']
}
