module commands

fn names(cmds []Command) []string {
	mut out := []string{cap: cmds.len}
	for cmd in cmds {
		out << cmd.name
	}
	return out
}

fn test_all_lists_the_commands() {
	assert names(all()) == ['login', 'models', 'effort', 'new', 'init', 'help']
}

fn test_find_returns_a_command_or_none() {
	found := find('new') or { panic('new should exist') }
	assert found.name == 'new'
	assert find('login') != none
	assert find('models') != none
	assert find('effort') != none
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
	assert names(filter('')) == ['login', 'models', 'effort', 'new', 'init', 'help']
}

fn test_filter_prefers_direct_name_matches() {
	// Keywords may also match, but an exact name match must rank first.
	assert filter('n')[0].name == 'new'
	assert filter('in')[0].name == 'init'
	assert filter('h')[0].name == 'help'
	assert filter('login')[0].name == 'login'
	assert filter('models')[0].name == 'models'
}

fn test_filter_matches_keywords() {
	assert filter('clear')[0].name == 'new'
	assert filter('agents')[0].name == 'init'
	assert filter('keys')[0].name == 'help'
	assert filter('provider')[0].name == 'login'
	assert filter('pin')[0].name == 'models'
}

fn test_filter_returns_no_matches() {
	assert filter('zzz').len == 0
}

fn test_init_prompt_targets_agents_md() {
	prompt := init_prompt()
	assert prompt.contains('AGENTS.md')
	assert prompt.contains('Inspect the project')
	assert prompt.contains('Do not make source-code changes')
	assert prompt.contains('**Primary goal:**')
}
