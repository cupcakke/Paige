module schemas

import vsupport
import core
import json2

pub struct IntakeInputReference {
pub:
	input_type        string
	storage_key       ?string
	original_filename ?string
	content_type      ?string
	size_bytes        ?int
	url               ?string
	text              ?string
	sha256_hex        ?string
}

pub fn intake_input_reference_to_json(r &IntakeInputReference) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['input_type'] = json2.Any(r.input_type)
	if v := r.storage_key {
		out['storage_key'] = json2.Any(v)
	}
	if v := r.original_filename {
		out['original_filename'] = json2.Any(v)
	}
	if v := r.content_type {
		out['content_type'] = json2.Any(v)
	}
	if v := r.size_bytes {
		out['size_bytes'] = json2.Any(v)
	}
	if v := r.url {
		out['url'] = json2.Any(v)
	}
	if v := r.text {
		out['text'] = json2.Any(v)
	}
	if v := r.sha256_hex {
		out['sha256_hex'] = json2.Any(v)
	}
	return out
}

pub struct IntakeRequest {
pub:
	title                   string
	description             ?string
	preferred_output_formats []string
	max_cost_usd            ?f64
	max_latency_seconds     ?int
	max_retries             ?int
	require_plan_approval   bool
	context                 map[string]json2.Any
	correlation_id          ?string
}

pub fn intake_request_from_form(form map[string]string, parsed_formats []string, parsed_context map[string]json2.Any,
	raw_context string) !IntakeRequest {
	title := form['title'] or { '' }
	vsupport.validate_str_length(title, 1, 500, 'title')!
	description_raw := form['description'] or { '' }
	mut description := ?string(none)
	if description_raw != '' {
		if description_raw.len > 10000 {
			return vsupport.validation_error('description must be at most 10000 characters long')
		}
		description = description_raw
	}
	mut preferred_output_formats := parsed_formats.clone()
	if preferred_output_formats.len == 0 {
		raw := form['preferred_output_formats'] or { '' }
		if raw != '' {
			preferred_output_formats = parse_format_list(raw)
		}
	}
	mut var_max_cost := ?f64(none)
	max_cost_raw := form['max_cost_usd'] or { '' }
	if max_cost_raw != '' {
		max_cost := vsupport.parse_float(max_cost_raw) or { return vsupport.validation_error('max_cost_usd must be a number') }
		if max_cost <= 0 {
			return vsupport.validation_error('max_cost_usd must be greater than 0')
		}
		if max_cost > 1000.0 {
			return vsupport.validation_error('max_cost_usd must be at most 1000')
		}
		max_allowed := core.settings().default_max_cost_usd * 10
		if max_cost > max_allowed {
			return vsupport.validation_error('max_cost_usd cannot exceed ${max_allowed}')
		}
		var_max_cost = max_cost
	}
	mut var_max_latency := ?int(none)
	max_latency_raw := form['max_latency_seconds'] or { '' }
	if max_latency_raw != '' {
		max_latency := vsupport.parse_int(max_latency_raw) or { return vsupport.validation_error('max_latency_seconds must be an integer') }
		if max_latency <= 0 {
			return vsupport.validation_error('max_latency_seconds must be greater than 0')
		}
		if max_latency > 86400 {
			return vsupport.validation_error('max_latency_seconds must be at most 86400')
		}
		var_max_latency = max_latency
	}
	mut var_max_retries := ?int(none)
	max_retries_raw := form['max_retries'] or { '' }
	if max_retries_raw != '' {
		max_retries := vsupport.parse_int(max_retries_raw) or { return vsupport.validation_error('max_retries must be an integer') }
		if max_retries < 0 {
			return vsupport.validation_error('max_retries must be at least 0')
		}
		if max_retries > 10 {
			return vsupport.validation_error('max_retries must be at most 10')
		}
		var_max_retries = max_retries
	}
	require_plan_approval := vsupport.bool_or(form['require_plan_approval'] or { '' }, false)
	mut context := parsed_context.clone()
	if context.len == 0 && raw_context != '' {
		context = vsupport.jmap()
		context['raw'] = json2.Any(raw_context)
	}
	mut var_correlation_id := ?string(none)
	correlation_raw := form['correlation_id'] or { '' }
	if correlation_raw != '' {
		if correlation_raw.len > 64 {
			return vsupport.validation_error('correlation_id must be at most 64 characters long')
		}
		var_correlation_id = correlation_raw
	}
	return IntakeRequest{
		title: title
		description: description
		preferred_output_formats: preferred_output_formats
		max_cost_usd: var_max_cost
		max_latency_seconds: var_max_latency
		max_retries: var_max_retries
		require_plan_approval: require_plan_approval
		context: context
		correlation_id: var_correlation_id
	}
}

fn parse_format_list(raw string) []string {
	mut out := []string{}
	for s in raw.split(',') {
		trimmed := s.trim_space()
		if trimmed != '' {
			out << trimmed
		}
	}
	return out
}

pub struct IntakeResponse {
pub:
	task_id        vsupport.Uuid
	short_id       string
	status         string
	correlation_id string
	message        string
}

pub fn intake_response_to_json(r &IntakeResponse) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['task_id'] = json2.Any(r.task_id.str())
	out['short_id'] = json2.Any(r.short_id)
	out['status'] = json2.Any(r.status)
	out['correlation_id'] = json2.Any(r.correlation_id)
	out['message'] = json2.Any(r.message)
	return out
}
