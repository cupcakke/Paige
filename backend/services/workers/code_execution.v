module workers

import vsupport
import core
import schemas
import json2
import os

const supported_languages = ['python', 'javascript', 'bash', 'r']

const file_extensions = {
	'python':     '.py'
	'javascript': '.js'
	'bash':       '.sh'
	'r':          '.R'
}

const secret_patterns = ['password', 'passwd', 'secret', 'api_key', 'apikey', 'token', 'private_key', 'access_key', 'aws_secret', 'authorization: bearer', 'authorization: basic']

fn interpreter_for(language string) string {
	return match language {
		'python' { 'python3' }
		'javascript' { 'node' }
		'bash' { 'bash' }
		'r' { 'Rscript' }
		else { '' }
	}
}

pub fn code_execution_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	code := vsupport.jstr(worker_input.inputs, 'code')
	mut language := vsupport.jstr(worker_input.inputs, 'language').to_lower()
	if language == '' {
		language = 'python'
	}
	input_file_keys := string_list_from_any(vsupport.jarr(worker_input.inputs, 'input_files'))
	mut timeout_seconds := vsupport.jint(worker_input.inputs, 'timeout_seconds')
	if timeout_seconds <= 0 {
		timeout_seconds = core.settings().sandbox_wall_clock_timeout_seconds
	}
	if timeout_seconds > core.settings().sandbox_wall_clock_timeout_seconds {
		timeout_seconds = core.settings().sandbox_wall_clock_timeout_seconds
	}
	mut memory_limit_mb := vsupport.jint(worker_input.inputs, 'memory_limit_mb')
	if memory_limit_mb <= 0 {
		memory_limit_mb = core.settings().sandbox_memory_limit_mb
	}

	if language !in supported_languages {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: "No interpreter found for '${language}'"
			error_code: 'NO_INTERPRETER'
			error_message: 'Interpreter not configured for ${language}.'
			confidence_estimate: 0.0
		}
	}
	interpreter := interpreter_for(language)
	if interpreter == '' {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: "No interpreter found for '${language}'"
			error_code: 'NO_INTERPRETER'
			error_message: 'Interpreter not configured for ${language}.'
			confidence_estimate: 0.0
		}
	}

	workdir := os.join_path(os.temp_dir(), 'agentos_${worker_input.subtask_id}_${vsupport.uuid_hex(6)}')
	output_dir := os.join_path(workdir, 'output')
	os.mkdir_all(output_dir) or { return error('could not create workspace') }

	start_time := vsupport.monotonic_ms()
	defer {
		os.rmdir_all(workdir) or {}
	}

	for key in input_file_keys {
		file_data := core.download_bytes(core.settings().minio_inputs_bucket, key) or {
			w.record_tool_call('download_input', 'key=${key}', none, none, false, err.msg(), none, none)
			continue
		}
		dest_path := os.join_path(workdir, os.base(key))
		os.write_bytes(dest_path, file_data) or { continue }
		w.record_tool_call('download_input', 'key=${key}', 'size=${file_data.len}', none, true, none, none, none)
	}

	code_file := os.join_path(workdir, 'main' + (file_extensions[language] or { '.py' }))
	os.write_file(code_file, code) or { return error('could not write code file') }

	env := {
		'PATH':                   '/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'
		'HOME':                   workdir
		'TMPDIR':                 workdir
		'AGENTOS_OUTPUT_DIR':     output_dir
		'PYTHONDONTWRITEBYTECODE': '1'
		'PYTHONUNBUFFERED':       '1'
	}

	exec_result := vsupport.run_process(interpreter, [code_file], env, workdir, timeout_seconds,
		memory_limit_mb, timeout_seconds, core.settings().sandbox_process_limit, core.settings().sandbox_disk_quota_mb) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Code execution failed to start.'
			error_code: 'EXECUTION_START_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
		}
	}
	exit_code := exec_result.exit_code
	stdout := exec_result.stdout
	stderr := exec_result.stderr
	elapsed := f64(vsupport.monotonic_ms() - start_time) / 1000.0

	line_count := code.count('\n') + 1
	w.record_tool_call('code_execution', 'lang=${language} lines=${line_count}',
		'exit=${exit_code} stdout_len=${stdout.len} stderr_len=${stderr.len}', int(elapsed * 1000), exit_code == 0, none, none, none)

	mut output_file_keys := []string{}
	if os.exists(output_dir) {
		generated_files := os.ls(output_dir) or { []string{} }
		for name in generated_files {
			path := os.join_path(output_dir, name)
			if !os.is_file(path) {
				continue
			}
			file_bytes := os.read_bytes(path) or { continue }
			if name.ends_with('.txt') || name.ends_with('.py') || name.ends_with('.js') || name.ends_with('.md') || name.ends_with('.json') || name.ends_with('.csv') || name.ends_with('.html') {
				scan_for_secrets(file_bytes.bytestr(), name)
			}
			out_key := core.artifact_key(worker_input.task_id.str(), 'exec_output_${worker_input.subtask_id}/${name}')
			sha256 := vsupport.sha256_hex(file_bytes)
			mut metadata := map[string]string{}
			metadata['subtask_id'] = worker_input.subtask_id.str()
			metadata['sha256'] = sha256
			core.upload_bytes(core.settings().minio_artifacts_bucket, out_key, file_bytes, 'application/octet-stream', metadata)!
			output_file_keys << out_key
		}
	}

	mut completion_manifest := vsupport.jmap()
	completion_manifest['status'] = json2.Any(if exit_code == 0 { 'success' } else { 'failure' })
	completion_manifest['exit_code'] = json2.Any(exit_code)
	completion_manifest['elapsed_seconds'] = json2.Any(vsupport.round_f64(elapsed, 3))
	mut generated := []json2.Any{}
	if os.exists(output_dir) {
		for name in os.ls(output_dir) or { []string{} } {
			if os.is_file(os.join_path(output_dir, name)) {
				generated << json2.Any(name)
			}
		}
	}
	completion_manifest['generated_files'] = json2.Any(generated)
	completion_manifest['output_file_keys'] = json2.Any(vsupport.strings_to_any(output_file_keys))
	completion_manifest['language'] = json2.Any(language)
	completion_manifest['code_hash'] = json2.Any(vsupport.sha256_text(code))

	manifest_key := core.artifact_key(worker_input.task_id.str(), 'exec_manifest_${worker_input.subtask_id}.json')
	core.upload_text(core.settings().minio_artifacts_bucket, manifest_key, vsupport.encode_pretty(completion_manifest), 'application/json', {})!
	output_file_keys << manifest_key

	if exit_code != 0 {
		mut stdout_truncated := stdout
		if stdout_truncated.len > 4000 {
			stdout_truncated = stdout_truncated[..4000]
		}
		mut stderr_truncated := stderr
		if stderr_truncated.len > 4000 {
			stderr_truncated = stderr_truncated[..4000]
		}
		mut stderr_note := stderr
		if stderr_note.len > 200 {
			stderr_note = stderr_note[..200]
		}
		mut error_message := stderr
		if error_message.len > 500 {
			error_message = error_message[..500]
		}
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'needs_repair'
			summary: 'Code exited with code ${exit_code}.'
			output_keys: output_file_keys
			output_data: {
				'exit_code':           json2.Any(exit_code)
				'stdout':              json2.Any(stdout_truncated)
				'stderr':              json2.Any(stderr_truncated)
				'completion_manifest': json2.Any(completion_manifest)
			}
			error_code: 'NONZERO_EXIT'
			error_message: 'Process exited ${exit_code}: ${error_message}'
			validation_notes: ['stderr: ${stderr_note}']
			confidence_estimate: 0.1
			resource_usage: schemas.ResourceUsage{elapsed_wall_seconds: elapsed}
		}
	}

	mut stdout_truncated := stdout
	if stdout_truncated.len > 4000 {
		stdout_truncated = stdout_truncated[..4000]
	}
	mut stderr_truncated := stderr
	if stderr_truncated.len > 1000 {
		stderr_truncated = stderr_truncated[..1000]
	}
	mut generated_names := []string{}
	for g in generated {
		match g {
			string { generated_names << g }
			else {}
		}
	}
	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: 'Code executed successfully in ${elapsed:.2f}s. ${output_file_keys.len} artifact(s).'
		output_keys: output_file_keys
		output_data: {
			'exit_code':           json2.Any(exit_code)
			'stdout':              json2.Any(stdout_truncated)
			'stderr':              json2.Any(stderr_truncated)
			'output_files':        json2.Any(generated)
			'completion_manifest': json2.Any(completion_manifest)
		}
		validation_notes: ['Exit code: ${exit_code}', 'Output files: ${generated_names}', 'Elapsed: ${elapsed:.2f}s']
		confidence_estimate: 0.95
		resource_usage: schemas.ResourceUsage{elapsed_wall_seconds: elapsed}
	}
}

fn scan_for_secrets(text string, filename string) {
	lower_text := text.to_lower()
	for pattern in secret_patterns {
		if lower_text.contains(pattern) {
			core.get_logger('code_execution').warning('Generated artifact may contain secret-like content', 'filename', filename, 'pattern', pattern)
		}
	}
}
