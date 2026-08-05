module workers

import vsupport
import core
import schemas
import json2

const spec_system_prompt = "You are a senior software architect.\nGiven a software requirement, produce a comprehensive technical specification.\n\nReturn JSON:\n{\n  \"title\": str,\n  \"language\": str,\n  \"framework\": str or null,\n  \"file_tree\": [\"src/main.py\", \"tests/test_main.py\", ...],\n  \"interfaces\": [{\"name\": str, \"signature\": str, \"description\": str}],\n  \"dependencies\": [{\"name\": str, \"version\": str, \"purpose\": str}],\n  \"database_schema\": str or null,\n  \"test_plan\": [\"test case description\", ...],\n  \"acceptance_criteria\": [\"...\"],\n  \"architecture_notes\": \"...\"\n}"

const code_system_prompt = "You are an expert software engineer.\nGenerate complete, production-ready source code for the following specification.\n\nRules:\n1. Every file must be complete - no ellipses, no placeholders, no TODO stubs.\n2. Include all necessary imports.\n3. Include docstrings for all public functions and classes.\n4. Handle errors explicitly; do not use bare except.\n5. Include comprehensive tests.\n\nReturn JSON:\n{\n  \"files\": [\n    {\"path\": \"src/main.py\", \"content\": \"...\", \"description\": \"...\"},\n    ...\n  ],\n  \"build_command\": \"pip install -r requirements.txt && python -m pytest tests/\",\n  \"notes\": \"...\"\n}"

pub fn normalize_file_path(file_path json2.Any) string {
	match file_path {
		string {
			trimmed := file_path.trim_space()
			if trimmed == '' {
				return 'output_${vsupport.uuid_hex(8)}.txt'
			}
			normalized := trimmed.replace('\\', '/').trim_left('/')
			mut parts := []string{}
			for part in normalized.split('/') {
				if part != '' && part != '.' && part != '..' {
					parts << part
				}
			}
			if parts.len == 0 {
				return 'output_${vsupport.uuid_hex(8)}.txt'
			}
			return parts.join('/')
		}
		else {
			return 'output_${vsupport.uuid_hex(8)}.txt'
		}
	}
}

pub fn code_generation_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	raw_specification := worker_input.inputs['specification'] or { json2.Any(worker_input.objective) }
	mut specification := ''
	match raw_specification {
		string { specification = raw_specification }
		else { specification = vsupport.json_to_string(raw_specification) }
	}
	raw_language := worker_input.inputs['language'] or { json2.Any('python') }
	mut language := 'python'
	match raw_language {
		string {
			if raw_language.trim_space() != '' {
				language = raw_language
			}
		}
		else {}
	}
	raw_framework := worker_input.inputs['framework'] or { json2.Any(json2.Null{}) }
	mut framework := ?string(none)
	match raw_framework {
		string { framework = raw_framework }
		else {}
	}
	raw_acceptance := worker_input.inputs['acceptance_criteria'] or { json2.Any([]json2.Any{}) }
	mut acceptance_criteria := []json2.Any{}
	match raw_acceptance {
		[]json2.Any { acceptance_criteria = raw_acceptance.clone() }
		else { acceptance_criteria = [raw_acceptance] }
	}
	if acceptance_criteria.len == 0 {
		acceptance_criteria = worker_input.acceptance_criteria.clone()
	}

	spec_content, spec_tokens := w.llm_call(spec_system_prompt,
		'Requirement: ${specification}\nLanguage: ${language}\nFramework: ${framework or { 'none specified' }}\nAcceptance criteria: ${vsupport.encode_arr(acceptance_criteria)}',
		{'type': json2.Any('json_object')}, 0.2, none)!

	mut tech_spec := vsupport.decode_json(spec_content) or {
		{
			'error': json2.Any('JSON parse failed')
			'raw':   json2.Any(spec_content[..vsupport.min_int(spec_content.len, 500)])
		}
	}

	code_content, code_tokens := w.llm_call(code_system_prompt,
		'Technical specification:\n${vsupport.encode_pretty(tech_spec)}\n\nOriginal requirement: ${specification}',
		{'type': json2.Any('json_object')}, 0.1, none)!

	parsed_code_result := vsupport.decode_json(code_content) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'needs_repair'
			summary: 'Code generation returned non-JSON output.'
			error_code: 'JSON_PARSE_FAILED'
			error_message: code_content[..vsupport.min_int(code_content.len, 500)]
			confidence_estimate: 0.1
			resource_usage: schemas.ResourceUsage{tokens_total: spec_tokens + code_tokens}
		}
	}
	raw_files := vsupport.jarr(parsed_code_result, 'files')
	if raw_files.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'needs_repair'
			summary: 'Code generation returned an invalid files value.'
			error_code: 'INVALID_FILES_STRUCTURE'
			error_message: 'The files value must be a list.'
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: spec_tokens + code_tokens}
		}
	}

	mut files := []json2.Any{}
	mut used_paths := map[string]int{}
	for raw_file in raw_files {
		obj := vsupport.obj_from_jv(raw_file)
		file_content := vsupport.jstr(obj, 'content')
		if file_content == '' {
			continue
		}
		mut file_path := normalize_file_path(vsupport.jget(obj, 'path'))
		duplicate_count := used_paths[file_path]
		used_paths[file_path] = duplicate_count + 1
		if duplicate_count > 0 {
			last_slash := file_path.last_index('/') or { -1 }
			basename := if last_slash >= 0 { file_path[last_slash + 1..] } else { file_path }
			dot := basename.last_index('.') or { -1 }
			if dot > 0 {
				stem := basename[..dot]
				ext := basename[dot..]
				file_path = if last_slash >= 0 { file_path[..last_slash + 1] + stem + '_${duplicate_count}' + ext } else { stem + '_${duplicate_count}' + ext }
			} else {
				file_path = file_path + '_${duplicate_count}'
			}
		}
		raw_description := obj['description'] or { json2.Any('') }
		mut description := ''
		match raw_description {
			string { description = raw_description }
			else { description = vsupport.json_to_string(raw_description) }
		}
		mut file_entry := vsupport.jmap()
		file_entry['path'] = json2.Any(file_path)
		file_entry['content'] = json2.Any(file_content)
		file_entry['description'] = json2.Any(description)
		files << json2.Any(file_entry)
	}
	if files.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'needs_repair'
			summary: 'No files generated.'
			error_code: 'NO_FILES_GENERATED'
			error_message: 'The LLM returned no complete files with valid content.'
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: spec_tokens + code_tokens}
		}
	}

	mut output_keys := []string{}
	for file_entry in files {
		obj := vsupport.obj_from_jv(file_entry)
		file_path := vsupport.jstr(obj, 'path')
		file_content := vsupport.jstr(obj, 'content')
		key := core.artifact_key(worker_input.task_id.str(), 'codegen_${worker_input.subtask_id}/${file_path}')
		core.upload_text(core.settings().minio_artifacts_bucket, key, file_content, 'text/plain', {})!
		output_keys << key
	}

	mut stored_code_result := parsed_code_result.clone()
	stored_code_result['files'] = json2.Any(files)

	spec_key := core.artifact_key(worker_input.task_id.str(), 'codegen_${worker_input.subtask_id}/technical_spec.json')
	mut spec_payload := vsupport.jmap()
	spec_payload['specification'] = json2.Any(tech_spec)
	spec_payload['code_result'] = json2.Any(stored_code_result)
	core.upload_text(core.settings().minio_artifacts_bucket, spec_key, vsupport.encode_pretty(spec_payload), 'application/json', {})!
	output_keys << spec_key

	mut criteria_notes := []string{}
	mut combined_parts := []string{}
	for file_entry in files {
		obj := vsupport.obj_from_jv(file_entry)
		combined_parts << vsupport.jstr(obj, 'content')
	}
	combined_code := combined_parts.join('\n')
	combined_code_lower := combined_code.to_lower()
	for index, criterion in acceptance_criteria {
		mut criterion_text := ''
		match criterion {
			string { criterion_text = criterion }
			else { criterion_text = vsupport.json_to_string(criterion) }
		}
		mut keywords := []string{}
		for word in criterion_text.split(' ') {
			trimmed := word.to_lower()
			if trimmed.len > 3 && is_alpha_word(trimmed) {
				keywords << trimmed
			}
		}
		mut coverage := 1.0
		if keywords.len > 0 {
			mut matched := 0
			for keyword in keywords {
				if combined_code_lower.contains(keyword) {
					matched++
				}
			}
			coverage = f64(matched) / f64(keywords.len)
		}
		coverage_pct := int(coverage * 100)
		mut note := ''
		match criterion {
			string { note = "Criterion ${index + 1}: '${criterion}' -> coverage ${coverage_pct}%" }
			else { note = 'Criterion ${index + 1}: coverage ${coverage_pct}%' }
		}
		criteria_notes << note
	}

	raw_build_command := parsed_code_result['build_command'] or { json2.Any('') }
	mut build_command := ''
	match raw_build_command {
		string { build_command = raw_build_command }
		else { build_command = vsupport.json_to_string(raw_build_command) }
	}
	raw_dependencies := vsupport.jarr(tech_spec, 'dependencies')
	mut dependencies := raw_dependencies.clone()
	raw_test_plan := vsupport.jarr(tech_spec, 'test_plan')
	mut test_plan := raw_test_plan.clone()
	raw_spec_framework := tech_spec['framework'] or { json2.Any(json2.Null{}) }
	mut spec_framework := ?string(none)
	match raw_spec_framework {
		string { spec_framework = raw_spec_framework }
		else {
			if !vsupport.jv_is_null(raw_spec_framework) {
				spec_framework = vsupport.json_to_string(raw_spec_framework)
			}
		}
	}

	mut file_summaries := []json2.Any{}
	for file_entry in files {
		obj := vsupport.obj_from_jv(file_entry)
		mut summary := vsupport.jmap()
		summary['path'] = vsupport.jget(obj, 'path')
		summary['description'] = vsupport.jget(obj, 'description')
		file_summaries << json2.Any(summary)
	}
	mut output_data := vsupport.jmap()
	output_data['files'] = json2.Any(file_summaries)
	output_data['build_command'] = json2.Any(build_command)
	output_data['language'] = json2.Any(language)
	if v := spec_framework {
		output_data['framework'] = json2.Any(v)
	}
	output_data['file_count'] = json2.Any(files.len)
	output_data['dependencies'] = json2.Any(dependencies)
	output_data['test_plan'] = json2.Any(test_plan)

	mut notes := []string{}
	notes << 'Files generated: ${files.len}'
	notes << 'Language: ${language}'
	notes << criteria_notes

	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: 'Generated ${files.len} file(s) for ${language} project. Build command: ${build_command_label(build_command)}'
		output_keys: output_keys
		output_data: output_data
		validation_notes: notes
		confidence_estimate: 0.80
		resource_usage: schemas.ResourceUsage{tokens_total: spec_tokens + code_tokens}
	}
}


fn build_command_label(build_command string) string {
	if build_command != '' {
		return build_command
	}
	return 'N/A'
}


fn is_alpha_word(s string) bool {
	if s.len == 0 {
		return false
	}
	for c in s {
		if !((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)) {
			return false
		}
	}
	return true
}
