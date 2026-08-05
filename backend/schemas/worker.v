module schemas

import vsupport
import json2
import time

pub struct ToolCallRecord {
pub:
	tool_name       string
	invoked_at      time.Time
	input_summary   ?string
	output_summary  ?string
	elapsed_ms      ?int
	success         bool
	error           ?string
	tokens_used     ?int
	reasoning_trace ?string
}

pub fn tool_call_record_to_json(r &ToolCallRecord) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['tool_name'] = json2.Any(r.tool_name)
	out['invoked_at'] = json2.Any(vsupport.isoformat(r.invoked_at))
	if v := r.input_summary {
		out['input_summary'] = json2.Any(v)
	}
	if v := r.output_summary {
		out['output_summary'] = json2.Any(v)
	}
	if v := r.elapsed_ms {
		out['elapsed_ms'] = json2.Any(v)
	}
	out['success'] = json2.Any(r.success)
	if v := r.error {
		out['error'] = json2.Any(v)
	}
	if v := r.tokens_used {
		out['tokens_used'] = json2.Any(v)
	}
	if v := r.reasoning_trace {
		out['reasoning_trace'] = json2.Any(v)
	}
	return out
}

pub struct EvidenceReference {
pub:
	source_url          ?string
	storage_key         ?string
	excerpt             ?string
	retrieval_timestamp ?time.Time
	content_hash        ?string
	confidence          f64
	publisher_name      ?string
}

pub fn evidence_reference_to_json(r &EvidenceReference) map[string]json2.Any {
	mut out := vsupport.jmap()
	if v := r.source_url {
		out['source_url'] = json2.Any(v)
	}
	if v := r.storage_key {
		out['storage_key'] = json2.Any(v)
	}
	if v := r.excerpt {
		out['excerpt'] = json2.Any(v)
	}
	if v := r.retrieval_timestamp {
		out['retrieval_timestamp'] = json2.Any(vsupport.isoformat(v))
	}
	if v := r.content_hash {
		out['content_hash'] = json2.Any(v)
	}
	out['confidence'] = json2.Any(r.confidence)
	if v := r.publisher_name {
		out['publisher_name'] = json2.Any(v)
	}
	return out
}

pub struct ResourceUsage {
pub:
	cpu_seconds          ?f64
	memory_peak_mb       ?f64
	disk_written_bytes   ?int
	tokens_prompt        ?int
	tokens_completion    ?int
	tokens_total         ?int
	cost_usd             ?f64
	elapsed_wall_seconds ?f64
}

pub fn resource_usage_to_json(r &ResourceUsage) map[string]json2.Any {
	mut out := vsupport.jmap()
	if v := r.cpu_seconds {
		out['cpu_seconds'] = json2.Any(v)
	}
	if v := r.memory_peak_mb {
		out['memory_peak_mb'] = json2.Any(v)
	}
	if v := r.disk_written_bytes {
		out['disk_written_bytes'] = json2.Any(v)
	}
	if v := r.tokens_prompt {
		out['tokens_prompt'] = json2.Any(v)
	}
	if v := r.tokens_completion {
		out['tokens_completion'] = json2.Any(v)
	}
	if v := r.tokens_total {
		out['tokens_total'] = json2.Any(v)
	}
	if v := r.cost_usd {
		out['cost_usd'] = json2.Any(v)
	}
	if v := r.elapsed_wall_seconds {
		out['elapsed_wall_seconds'] = json2.Any(v)
	}
	return out
}

pub struct WorkerInput {
pub:
	subtask_id            vsupport.Uuid
	task_id               vsupport.Uuid
	capability_class      string
	objective             string
	inputs                map[string]json2.Any
	acceptance_criteria   []json2.Any
	max_retries           int
	max_time_budget_seconds int
	max_cost_budget_usd   f64
	risk_level            string
	worker_config         map[string]json2.Any
	correlation_id        ?string
}

pub struct WorkerResult {
pub:
	subtask_id          vsupport.Uuid
	status              string
	summary             ?string
	output_keys         []string
	output_data         map[string]json2.Any
	evidence_references []EvidenceReference
	validation_notes    []string
	confidence_estimate f64
	error_code          ?string
	error_message       ?string
	error_details       map[string]json2.Any
	resource_usage      ?ResourceUsage
pub mut:
	tool_call_records   []ToolCallRecord
	elapsed_seconds     ?f64
}

pub fn worker_result_to_json(r &WorkerResult) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['subtask_id'] = json2.Any(r.subtask_id.str())
	out['status'] = json2.Any(r.status)
	if v := r.summary {
		out['summary'] = json2.Any(v)
	}
	out['output_keys'] = json2.Any(vsupport.strings_to_any(r.output_keys))
	if r.output_data.len > 0 {
		out['output_data'] = json2.Any(r.output_data)
	}
	mut evidence := []json2.Any{}
	for e in r.evidence_references {
		evidence << json2.Any(evidence_reference_to_json(&e))
	}
	out['evidence_references'] = json2.Any(evidence)
	mut tool_calls := []json2.Any{}
	for t in r.tool_call_records {
		tool_calls << json2.Any(tool_call_record_to_json(&t))
	}
	out['tool_call_records'] = json2.Any(tool_calls)
	out['validation_notes'] = json2.Any(vsupport.strings_to_any(r.validation_notes))
	out['confidence_estimate'] = json2.Any(r.confidence_estimate)
	if v := r.error_code {
		out['error_code'] = json2.Any(v)
	}
	if v := r.error_message {
		out['error_message'] = json2.Any(v)
	}
	if r.error_details.len > 0 {
		out['error_details'] = json2.Any(r.error_details)
	}
	if v := r.elapsed_seconds {
		out['elapsed_seconds'] = json2.Any(v)
	}
	if v := r.resource_usage {
		out['resource_usage'] = json2.Any(resource_usage_to_json(&v))
	}
	return out
}
