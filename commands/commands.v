module commands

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
			name:     'login'
			summary:  'Configure a provider and API key'
			usage:    '/login'
			keywords: ['provider', 'api', 'key', 'setup', 'auth', 'connect', 'custom', 'signin']
		},
		Command{
			name:     'models'
			summary:  'Choose the active model; / filters, ctrl+p pins favorites'
			usage:    '/models'
			keywords: ['model', 'switch', 'pin', 'favorite', 'provider']
		},
		Command{
			name:     'effort'
			summary:  'Choose a reasoning effort supported by the current model'
			usage:    '/effort'
			keywords: ['reasoning', 'thinking', 'level', 'model']
		},
		Command{
			name:     'new'
			summary:  'Start a fresh conversation (clears context and history)'
			usage:    '/new'
			keywords: ['clear', 'reset', 'fresh', 'context', 'history', 'conversation']
		},
		Command{
			name:     'init'
			summary:  'Inspect the project and create or update AGENTS.md'
			usage:    '/init'
			keywords: ['agents', 'agents.md', 'initialize', 'setup', 'instructions']
		},
		Command{
			name:     'help'
			summary:  'Show commands, keybindings, and tips'
			usage:    '/help'
			keywords: ['commands', 'tips', 'keys', 'keybindings', '?']
		},
	]
}

pub fn find(name string) ?Command {
	for cmd in all() {
		if cmd.name == name {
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

// filter returns the commands matching query, best match first. An empty query
// returns the whole registry in display order.
pub fn filter(query string) []Command {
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

// init_prompt is the instruction sent to the model for /init. The UI never
// writes AGENTS.md itself; the model inspects the project and creates or
// updates the file with its tools.
pub fn init_prompt() string {
	return [
		'# Init Command — AGENTS.md Generator',
		'',
		'You are initializing an AI agent for a software project.',
		'',
		'Your task is to inspect the project and create a root-level `AGENTS.md` file. This file will guide future AI agents when they work inside this repository.',
		'',
		'## 1. Inspect the project',
		'',
		'Before creating anything, inspect the repository.',
		'',
		'Look at relevant files and directories, such as:',
		'',
		'- Project structure and source directories.',
		'- README and existing documentation.',
		'- Package manifests and dependency files.',
		'- Build and configuration files.',
		'- Test directories and testing configuration.',
		'- Linting and formatting configuration.',
		'- CI/CD workflows.',
		'- Existing agent instruction files.',
		'',
		'Identify:',
		'',
		'- Languages and frameworks.',
		'- Project architecture.',
		'- Important modules and their responsibilities.',
		'- Build, test, lint, and development commands.',
		'- Coding conventions and patterns.',
		'- Database and external service integrations.',
		'- Important constraints or development rules.',
		'',
		'Do not assume anything that you cannot verify from the repository.',
		'',
		'## 2. Check existing instructions',
		'',
		'Before writing `AGENTS.md`:',
		'',
		'- Check whether a root-level `AGENTS.md` already exists.',
		'- Check for existing instructions in files such as `CLAUDE.md`, `.cursor/rules/`, and other agent configuration files.',
		'- Preserve useful existing instructions.',
		'- Do not overwrite an existing `AGENTS.md` without reviewing its contents.',
		'- Avoid duplicating instructions unnecessarily.',
		'',
		'If an `AGENTS.md` already exists, improve it while preserving valid project-specific guidance.',
		'',
		'## 3. Generate AGENTS.md',
		'',
		'Create a clear, practical, project-specific `AGENTS.md`.',
		'',
		'Use this structure where relevant:',
		'',
		'### Project Overview',
		'Explain what the project does and its main purpose.',
		'',
		'### Tech Stack',
		'List the languages, frameworks, libraries, databases, and important tools.',
		'',
		'### Project Structure',
		'Explain the important directories and what belongs in them.',
		'',
		'### Architecture',
		'Describe the main architectural patterns, components, and how they interact.',
		'',
		'### Development Commands',
		'Document verified commands for:',
		'- Installing dependencies.',
		'- Running the project.',
		'- Running tests.',
		'- Running a specific test.',
		'- Building the project.',
		'- Running linting and formatting.',
		'',
		'### Coding Guidelines',
		'Document existing conventions for:',
		'- Naming.',
		'- Code organization.',
		'- Error handling.',
		'- Logging.',
		'- Types and interfaces.',
		'- Comments and documentation.',
		'',
		'### Testing Guidelines',
		'Explain the testing approach, test locations, and important testing rules.',
		'',
		'### Important Rules',
		'Document constraints that future agents must follow.',
		'',
		'Examples:',
		'- Do not introduce unnecessary dependencies.',
		'- Follow existing architectural patterns.',
		'- Do not modify generated files.',
		'- Do not commit secrets or credentials.',
		'- Add tests for new functionality.',
		'- Avoid unrelated changes.',
		'',
		'Only include rules that make sense for this project.',
		'',
		'## 4. Quality requirements',
		'',
		'The generated file must:',
		'',
		'- Be based on repository evidence.',
		'- Be concise and easy to scan.',
		'- Contain actionable instructions.',
		'- Prefer actual commands over generic suggestions.',
		'- Avoid assumptions and invented conventions.',
		'- Avoid repeating the entire README.',
		'- Avoid unnecessary instructions that apply to every project.',
		'- Help an unfamiliar agent understand how to work safely in this repository.',
		'',
		'Do not include unknown information as fact. Mark important unknowns clearly or omit them.',
		'',
		'## 5. Final verification',
		'',
		'After creating or updating `AGENTS.md`:',
		'',
		'1. Read the generated file.',
		'2. Verify that documented commands exist in the project configuration.',
		'3. Check that directory names and architectural descriptions are accurate.',
		'4. Check for duplicate or contradictory instructions.',
		'5. Confirm that no source code or unrelated files were modified.',
		'',
		'## 6. Final response',
		'',
		'Report:',
		'',
		'- Whether `AGENTS.md` was created or updated.',
		'- Its location.',
		'- The main sections generated.',
		'- Any important information that could not be verified.',
		'',
		'Do not make source-code changes as part of initialization.',
		'',
		'**Primary goal:** Produce a reliable instruction file that helps future AI agents understand this specific codebase and make changes consistent with its existing architecture and conventions.',
	].join('\n')
}
