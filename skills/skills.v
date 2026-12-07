module skills

import os
import strings

pub struct Skill {
pub:
	name        string
	description string
	path        string
}

pub struct Registry {
pub:
	root   string
	skills []Skill
}

pub fn discover() Registry {
	home := os.home_dir()
	root := os.join_path(home, '.agents', 'skills')
	return discover_from(root)
}

pub fn discover_from(root string) Registry {
	mut found := []Skill{}
	if !os.is_dir(root) {
		return Registry{
			root: root
		}
	}
	entries := os.ls(root) or {
		return Registry{
			root: root
		}
	}
	for entry in entries {
		dir := os.join_path(root, entry)
		if !os.is_dir(dir) {
			continue
		}
		path := os.join_path(dir, 'SKILL.md')
		if !os.is_file(path) {
			continue
		}
		contents := os.read_file(path) or { '' }
		name, description := parse_metadata(contents, entry)
		found << Skill{
			name:        name
			description: description
			path:        path
		}
	}
	found.sort(a.name.to_lower() < b.name.to_lower())
	return Registry{
		root:   root
		skills: found
	}
}

fn parse_metadata(contents string, fallback string) (string, string) {
	mut name := fallback
	mut description := 'No description provided.'
	lines := contents.split_into_lines()
	if lines.len < 3 || lines[0].trim_space() != '---' {
		return name, description
	}
	mut closing := -1
	for i in 1 .. lines.len {
		if lines[i].trim_space() == '---' {
			closing = i
			break
		}
	}
	if closing < 0 {
		return name, description
	}
	for line in lines[1..closing] {
		parts := line.split_n(':', 2)
		if parts.len != 2 {
			continue
		}
		key := parts[0].trim_space()
		value := unquote_metadata(parts[1].trim_space())
		if key == 'name' && value != '' {
			name = value
		} else if key == 'description' && value != '' {
			description = value
		}
	}
	return name, description
}

fn unquote_metadata(value string) string {
	if value.len >= 2 && ((value[0] == `'` && value[value.len - 1] == `'`)
		|| (value[0] == `"` && value[value.len - 1] == `"`)) {
		return value[1..value.len - 1]
	}
	return value
}

pub fn (r Registry) find(name string) ?Skill {
	for skill in r.skills {
		if skill.name == name {
			return skill
		}
	}
	return none
}

// read returns SKILL.md when relative_path is empty. Supporting files are
// limited to the selected skill's own directory and symbolic-link escapes are
// rejected by comparing canonical paths.
pub fn (r Registry) read(name string, relative_path string) !string {
	skill := r.find(name) or { return error('unknown skill `${name}`') }
	relative := if relative_path == '' { 'SKILL.md' } else { relative_path }
	if os.is_abs_path(relative) || relative == '.' || relative.contains('\\') {
		return error('skill path must be relative to the skill directory')
	}
	for part in relative.split('/') {
		if part == '..' || part == '' {
			return error('skill path must stay within the skill directory')
		}
	}
	dir := os.dir(skill.path)
	target := os.join_path(dir, relative)
	if !os.is_file(target) {
		return error('skill file does not exist')
	}
	canonical_dir := os.real_path(dir)
	canonical_target := os.real_path(target)
	if canonical_target != canonical_dir && !canonical_target.starts_with(canonical_dir + os.path_separator) {
		return error('skill path must stay within the skill directory')
	}
	data := os.read_file(target) or { return error('cannot read skill file: ${err}') }
	return data
}

pub fn (r Registry) catalog() string {
	if r.skills.len == 0 {
		return 'No skills are currently available in ${r.root}.'
	}
	mut b := strings.new_builder(128)
	b.write_string('Available skills (load relevant instructions with read_skill):\n')
	for skill in r.skills {
		b.write_string('- ${skill.name}: ${skill.description}\n')
	}
	return b.str()
}
