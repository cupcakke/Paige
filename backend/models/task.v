module models

import vsupport
import json2
import time

pub struct Task {
pub mut:
	id                      vsupport.Uuid
	short_id                string
	title                   string
	description             ?string
	status                  string
	task_category           ?string
	confidence_score        ?f64
	risk_level              ?string
	required_capabilities   []string
	estimated_cost_usd      ?f64
	estimated_latency_seconds ?int
	execution_tier          ?string
	input_references        map[string]json2.Any
	preferred_output_formats []string
	max_cost_usd            ?f64
	max_latency_seconds     ?int
	max_retries             ?int
	max_repair_attempts     ?int
	requires_approval       bool
	approval_reason         ?string
	approved_at             ?time.Time
	actual_cost_usd         ?f64
	total_tokens_used       ?int
	execution_context       map[string]json2.Any
	final_output_summary    ?string
	final_manifest          map[string]json2.Any
	known_limitations       []json2.Any
	correlation_id          ?string
	retry_count             int
	repair_count            int
	created_at              time.Time
	updated_at              time.Time
	queued_at               ?time.Time
	started_at              ?time.Time
	completed_at            ?time.Time
	failed_at               ?time.Time
	error_code              ?string
	error_message           ?string
	error_details           map[string]json2.Any
}

pub fn task_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'short_id', typ: .col_str}
		vsupport.Column{name: 'title', typ: .col_str}
		vsupport.Column{name: 'description', typ: .col_str}
		vsupport.Column{name: 'status', typ: .col_str}
		vsupport.Column{name: 'task_category', typ: .col_str}
		vsupport.Column{name: 'confidence_score', typ: .col_f64}
		vsupport.Column{name: 'risk_level', typ: .col_str}
		vsupport.Column{name: 'required_capabilities', typ: .col_str_arr}
		vsupport.Column{name: 'estimated_cost_usd', typ: .col_f64}
		vsupport.Column{name: 'estimated_latency_seconds', typ: .col_int}
		vsupport.Column{name: 'execution_tier', typ: .col_str}
		vsupport.Column{name: 'input_references', typ: .col_json}
		vsupport.Column{name: 'preferred_output_formats', typ: .col_str_arr}
		vsupport.Column{name: 'max_cost_usd', typ: .col_f64}
		vsupport.Column{name: 'max_latency_seconds', typ: .col_int}
		vsupport.Column{name: 'max_retries', typ: .col_int}
		vsupport.Column{name: 'max_repair_attempts', typ: .col_int}
		vsupport.Column{name: 'requires_approval', typ: .col_bool}
		vsupport.Column{name: 'approval_reason', typ: .col_str}
		vsupport.Column{name: 'approved_at', typ: .col_time}
		vsupport.Column{name: 'actual_cost_usd', typ: .col_f64}
		vsupport.Column{name: 'total_tokens_used', typ: .col_int}
		vsupport.Column{name: 'execution_context', typ: .col_json}
		vsupport.Column{name: 'final_output_summary', typ: .col_str}
		vsupport.Column{name: 'final_manifest', typ: .col_json}
		vsupport.Column{name: 'known_limitations', typ: .col_json}
		vsupport.Column{name: 'correlation_id', typ: .col_str}
		vsupport.Column{name: 'retry_count', typ: .col_int}
		vsupport.Column{name: 'repair_count', typ: .col_int}
		vsupport.Column{name: 'created_at', typ: .col_time}
		vsupport.Column{name: 'updated_at', typ: .col_time}
		vsupport.Column{name: 'queued_at', typ: .col_time}
		vsupport.Column{name: 'started_at', typ: .col_time}
		vsupport.Column{name: 'completed_at', typ: .col_time}
		vsupport.Column{name: 'failed_at', typ: .col_time}
		vsupport.Column{name: 'error_code', typ: .col_str}
		vsupport.Column{name: 'error_message', typ: .col_str}
		vsupport.Column{name: 'error_details', typ: .col_json}
	]
}

pub fn task_select_cols() string {
	return 'id, short_id, title, description, status, task_category, confidence_score, risk_level, required_capabilities, estimated_cost_usd, estimated_latency_seconds, execution_tier, input_references, preferred_output_formats, max_cost_usd, max_latency_seconds, max_retries, max_repair_attempts, requires_approval, approval_reason, approved_at, actual_cost_usd, total_tokens_used, execution_context, final_output_summary, final_manifest, known_limitations, correlation_id, retry_count, repair_count, created_at, updated_at, queued_at, started_at, completed_at, failed_at, error_code, error_message, error_details'
}

pub fn task_from_row(r vsupport.PgRow) Task {
	return Task{
		id: vsupport.row_uuid(r, 0)
		short_id: vsupport.row_str(r, 1)
		title: vsupport.row_str(r, 2)
		description: vsupport.row_opt_str(r, 3)
		status: vsupport.row_str(r, 4)
		task_category: vsupport.row_opt_str(r, 5)
		confidence_score: vsupport.row_opt_f64(r, 6)
		risk_level: vsupport.row_opt_str(r, 7)
		required_capabilities: vsupport.row_str_arr(r, 8)
		estimated_cost_usd: vsupport.row_opt_f64(r, 9)
		estimated_latency_seconds: vsupport.row_opt_int(r, 10)
		execution_tier: vsupport.row_opt_str(r, 11)
		input_references: vsupport.row_json_obj(r, 12)
		preferred_output_formats: vsupport.row_str_arr(r, 13)
		max_cost_usd: vsupport.row_opt_f64(r, 14)
		max_latency_seconds: vsupport.row_opt_int(r, 15)
		max_retries: vsupport.row_opt_int(r, 16)
		max_repair_attempts: vsupport.row_opt_int(r, 17)
		requires_approval: vsupport.row_bool(r, 18)
		approval_reason: vsupport.row_opt_str(r, 19)
		approved_at: vsupport.row_opt_time(r, 20)
		actual_cost_usd: vsupport.row_opt_f64(r, 21)
		total_tokens_used: vsupport.row_opt_int(r, 22)
		execution_context: vsupport.row_json_obj(r, 23)
		final_output_summary: vsupport.row_opt_str(r, 24)
		final_manifest: vsupport.row_json_obj(r, 25)
		known_limitations: vsupport.row_json_arr(r, 26)
		correlation_id: vsupport.row_opt_str(r, 27)
		retry_count: vsupport.row_int(r, 28)
		repair_count: vsupport.row_int(r, 29)
		created_at: vsupport.row_time(r, 30)
		updated_at: vsupport.row_time(r, 31)
		queued_at: vsupport.row_opt_time(r, 32)
		started_at: vsupport.row_opt_time(r, 33)
		completed_at: vsupport.row_opt_time(r, 34)
		failed_at: vsupport.row_opt_time(r, 35)
		error_code: vsupport.row_opt_str(r, 36)
		error_message: vsupport.row_opt_str(r, 37)
		error_details: vsupport.row_json_obj(r, 38)
	}
}

fn task_json_vals(t &Task) map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	v['short_id'] = t.short_id
	v['title'] = t.title
	if d := t.description {
		v['description'] = d
	}
	v['status'] = t.status
	if c := t.task_category {
		v['task_category'] = c
	}
	if c := t.confidence_score {
		v['confidence_score'] = '${c}'
	}
	if r := t.risk_level {
		v['risk_level'] = r
	}
	if t.required_capabilities.len > 0 {
		v['required_capabilities'] = vsupport.str_arr_literal(t.required_capabilities)
	}
	if c := t.estimated_cost_usd {
		v['estimated_cost_usd'] = '${c}'
	}
	if c := t.estimated_latency_seconds {
		v['estimated_latency_seconds'] = '${c}'
	}
	if e := t.execution_tier {
		v['execution_tier'] = e
	}
	if t.input_references.len > 0 {
		v['input_references'] = vsupport.encode(t.input_references)
	}
	if t.preferred_output_formats.len > 0 {
		v['preferred_output_formats'] = vsupport.str_arr_literal(t.preferred_output_formats)
	}
	if c := t.max_cost_usd {
		v['max_cost_usd'] = '${c}'
	}
	if c := t.max_latency_seconds {
		v['max_latency_seconds'] = '${c}'
	}
	if c := t.max_retries {
		v['max_retries'] = '${c}'
	}
	if c := t.max_repair_attempts {
		v['max_repair_attempts'] = '${c}'
	}
	v['requires_approval'] = vsupport.bool_sql(t.requires_approval)
	if a := t.approval_reason {
		v['approval_reason'] = a
	}
	if a := t.approved_at {
		v['approved_at'] = vsupport.time_sql(a)
	}
	if c := t.actual_cost_usd {
		v['actual_cost_usd'] = '${c}'
	}
	if c := t.total_tokens_used {
		v['total_tokens_used'] = '${c}'
	}
	if t.execution_context.len > 0 {
		v['execution_context'] = vsupport.encode(t.execution_context)
	}
	if f := t.final_output_summary {
		v['final_output_summary'] = f
	}
	if t.final_manifest.len > 0 {
		v['final_manifest'] = vsupport.encode(t.final_manifest)
	}
	if t.known_limitations.len > 0 {
		v['known_limitations'] = vsupport.encode_arr(t.known_limitations)
	}
	if c := t.correlation_id {
		v['correlation_id'] = c
	}
	v['retry_count'] = '${t.retry_count}'
	v['repair_count'] = '${t.repair_count}'
	if q := t.queued_at {
		v['queued_at'] = vsupport.time_sql(q)
	}
	if q := t.started_at {
		v['started_at'] = vsupport.time_sql(q)
	}
	if q := t.completed_at {
		v['completed_at'] = vsupport.time_sql(q)
	}
	if q := t.failed_at {
		v['failed_at'] = vsupport.time_sql(q)
	}
	if e := t.error_code {
		v['error_code'] = e
	}
	if e := t.error_message {
		v['error_message'] = e
	}
	if t.error_details.len > 0 {
		v['error_details'] = vsupport.encode(t.error_details)
	}
	return v
}

pub fn (t &Task) insert_vals() map[string]string {
	return task_json_vals(t)
}

pub fn (t &Task) update_vals() map[string]string {
	mut v := task_json_vals(t)
	v['updated_at'] = vsupport.time_sql(vsupport.now_utc())
	return v
}
