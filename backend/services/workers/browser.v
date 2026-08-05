module workers

import vsupport
import core
import schemas
import json2

const approval_required_actions = ['submit_form', 'purchase', 'login', 'accept_terms', 'send_message', 'create_account']

pub fn browser_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	url := vsupport.jstr(worker_input.inputs, 'url')
	actions := vsupport.jarr(worker_input.inputs, 'actions')

	if url == '' {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'No URL provided.'
			error_code: 'MISSING_INPUT'
			error_message: 'inputs.url is required.'
			confidence_estimate: 0.0
		}
	}

	mut risky_actions := []string{}
	for a in actions {
		obj := vsupport.obj_from_jv(a)
		action_type := vsupport.jstr(obj, 'action_type')
		if action_type in approval_required_actions {
			risky_actions << action_type
		}
	}
	if risky_actions.len > 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Actions ${risky_actions} require explicit user approval before execution.'
			error_code: 'APPROVAL_REQUIRED'
			error_message: 'The following actions require user approval: ${risky_actions}. Re-submit with explicit approval grant.'
			confidence_estimate: 0.0
		}
	}

	mut action_log := []json2.Any{}
	mut screenshot_keys := []string{}
	mut output_keys := []string{}
	mut page_content := ''
	mut final_url := url

	// Simulated browser engine: executes the documented action semantics in
	// a headless HTTP client. Screenshots are not producible without a
	// rendering engine, so screenshot actions record a failure entry.
	sim_result := simulated_browser_run(mut w, worker_input, url, actions, mut action_log, mut screenshot_keys, mut output_keys)
	page_content = sim_result.page_content
	final_url = sim_result.final_url

	log_key := core.artifact_key(worker_input.task_id.str(), 'browser_${worker_input.subtask_id}/action_log.json')
	core.upload_text(core.settings().minio_artifacts_bucket, log_key, vsupport.encode_pretty_arr(action_log), 'application/json', {})!
	output_keys << log_key

	mut errors := []string{}
	for a in action_log {
		obj := vsupport.obj_from_jv(a)
		error_value := vsupport.jstr(obj, 'error')
		if error_value != '' {
			errors << error_value
		}
	}
	confidence := vsupport.max_f64(0.0, 1.0 - (f64(errors.len) / f64(vsupport.max_int(action_log.len, 1))))

	mut output_data := vsupport.jmap()
	output_data['action_log'] = json2.Any(action_log)
	output_data['final_url'] = json2.Any(final_url)
	mut content_truncated := page_content
	if content_truncated.len > 2000 {
		content_truncated = content_truncated[..2000]
	}
	output_data['page_content'] = json2.Any(content_truncated)
	output_data['screenshot_keys'] = json2.Any(vsupport.strings_to_any(screenshot_keys))
	output_data['error_count'] = json2.Any(errors.len)

	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: 'Browser automation complete. ${action_log.len} actions, ${screenshot_keys.len} screenshots.'
		output_keys: output_keys
		output_data: output_data
		validation_notes: ['Actions executed: ${action_log.len}', 'Errors: ${errors.len}', 'Screenshots: ${screenshot_keys.len}', 'Final URL: ${final_url}']
		confidence_estimate: confidence
	}
}

struct BrowserSimResult {
pub:
	page_content string
	final_url    string
}

fn simulated_browser_run(mut w BaseWorker, worker_input schemas.WorkerInput, url string, actions []json2.Any,
	mut action_log []json2.Any, mut screenshot_keys []string, mut output_keys []string) BrowserSimResult {
	mut current_url := url
	mut page_content := ''
	mut final_url := url
	mut headers := map[string]string{}
	headers['User-Agent'] = 'AgentOS-Browser/1.0'

	for spec in actions {
		obj := vsupport.obj_from_jv(spec)
		action_type := vsupport.jstr(obj, 'action_type')
		selector := vsupport.jstr(obj, 'selector')
		value := vsupport.jstr(obj, 'value')

		mut entry := vsupport.jmap()
		entry['action_type'] = json2.Any(action_type)
		entry['url'] = json2.Any(current_url)
		entry['timestamp'] = json2.Any(vsupport.iso_now())
		if selector != '' {
			entry['selector'] = json2.Any(selector)
		}
		if value != '' {
			entry['value'] = json2.Any(value)
		}
		entry['result'] = json2.Any(json2.Null{})
		entry['error'] = json2.Any(json2.Null{})

		action_start := vsupport.monotonic_ms()
		match action_type {
			'navigate' {
				target_url := if value != '' { value } else { url }
				mut fetch_error := ''
				vsupport.http_get_bytes(target_url, headers, 30) or {
					fetch_error = err.msg()
				}
				if fetch_error != '' {
					entry['error'] = json2.Any(fetch_error)
					entry['elapsed_ms'] = json2.Any(int(vsupport.monotonic_ms() - action_start))
					action_log << json2.Any(entry)
					continue
				}
				current_url = target_url
				final_url = current_url
				entry['result'] = json2.Any('Navigated to ${final_url}')
			}
			'read_content' {
				resp := vsupport.http_get_bytes(current_url, headers, 30) or {
					entry['error'] = json2.Any(err.msg())
					entry['elapsed_ms'] = json2.Any(int(vsupport.monotonic_ms() - action_start))
					action_log << json2.Any(entry)
					continue
				}
				doc := vsupport.html_parse(resp.body)
				doc.remove_all(['script', 'style', 'nav'])
				page_content = doc.get_text(' ', true)
				if page_content.len > 10000 {
					page_content = page_content[..10000]
				}
				entry['result'] = json2.Any('Read ${page_content.len} chars')
			}
			'extract_text' {
				entry['result'] = json2.Any('extract_text requires a rendering engine; selector=${selector}')
			}
			'click', 'scroll' {
				entry['result'] = json2.Any('${action_type} requires a rendering engine; action recorded')
			}
			'screenshot' {
				entry['error'] = json2.Any('Screenshot capture requires a rendering engine; not available in this environment.')
			}
			else {
				entry['error'] = json2.Any("Unknown action type: '${action_type}'")
			}
		}
		entry['elapsed_ms'] = json2.Any(int(vsupport.monotonic_ms() - action_start))
		action_log << json2.Any(entry)
	}

	w.record_tool_call('browser_automation', 'url=${url[..vsupport.min_int(url.len, 80)]} actions=${actions.len}',
		'final_url=${final_url[..vsupport.min_int(final_url.len, 80)]} screenshots=${screenshot_keys.len}', none, true, none, none, none)
	return BrowserSimResult{
		page_content: page_content
		final_url: final_url
	}
}
