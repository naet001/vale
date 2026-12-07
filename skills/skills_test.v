module skills

import os
import time

fn test_parse_metadata_uses_name_and_description() {
	name, description := parse_metadata('---\nname: "rust-debug"\ndescription: Debug Rust apps\n---\nBody', 'fallback')
	assert name == 'rust-debug'
	assert description == 'Debug Rust apps'
}

fn test_parse_metadata_falls_back_when_missing_or_malformed() {
	name, description := parse_metadata('not frontmatter\nname: ignored', 'folder-name')
	assert name == 'folder-name'
	assert description == 'No description provided.'
}

fn test_discover_lists_skills_with_folder_fallback_metadata() {
	root := os.join_path(os.temp_dir(), 'vale-skills-discovery-${time.now().unix_nano()}')
	dir := os.join_path(root, 'fallback-skill')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	os.write_file(os.join_path(dir, 'SKILL.md'), 'Instructions without frontmatter') or { panic(err) }
	registry := discover_from(root)
	assert registry.skills.len == 1
	assert registry.skills[0].name == 'fallback-skill'
	assert registry.skills[0].description == 'No description provided.'
}

fn test_read_limits_paths_to_skill_directory() {
	root := os.join_path(os.temp_dir(), 'vale-skills-${time.now().unix_nano()}')
	dir := os.join_path(root, 'one')
	os.mkdir_all(os.join_path(dir, 'references')) or { panic(err) }
	defer {
		os.rmdir_all(root) or {}
	}
	skill_path := os.join_path(dir, 'SKILL.md')
	reference_path := os.join_path(dir, 'references', 'guide.md')
	os.write_file(skill_path, 'skill instructions') or { panic(err) }
	os.write_file(reference_path, 'supporting guide') or { panic(err) }
	registry := Registry{
		root:   root
		skills: [
			Skill{
				name: 'one'
				path: skill_path
			},
		]
	}
	assert registry.read('one', '') or { '' } == 'skill instructions'
	assert registry.read('one', 'references/guide.md') or { '' } == 'supporting guide'
	assert registry.read('one', '../outside') or { '' } == ''
	assert registry.read('one', '../outside') or { err.msg() } != ''
}
