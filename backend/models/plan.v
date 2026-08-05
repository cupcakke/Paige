module models

import vsupport
import json2
import time

pub struct TaskPlan {
pub mut:
	id                      vsupport.Uuid
	task_id                 vsupport.Uuid
	plan_graph              map[string]json2.Any
	plan_document_key       ?string
	plan_score              ?f64
	utility_score           ?f64
	reliability_score       ?f64
	cost_score              ?f64
	latency_score           ?f64
	risk_score              ?f64
	confidence_score        ?f64
	alternative_plans       []json2.Any
	total_subtasks          int
	parallel_groups         ?int
	critical_path_length    ?int
	completed_subtasks      int
	failed_subtasks         int
	skipped_subtasks        int
	estimated_cost_usd      ?f64
	estimated_latency_seconds ?int
	created_at              time.Time
	updated_at              time.Time
}

pub fn plan_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'task_id', typ: .col_uuid}
		vsupport.Column{name: 'plan_graph', typ: .col_json}
		vsupport.Column{name: 'plan_document_key', typ: .col_str}
		vsupport.Column{name: 'plan_score', typ: .col_f64}
		vsupport.Column{name: 'utility_score', typ: .col_f64}
		vsupport.Column{name: 'reliability_score', typ: .col_f64}
		vsupport.Column{name: 'cost_score', typ: .col_f64}
		vsupport.Column{name: 'latency_score', typ: .col_f64}
		vsupport.Column{name: 'risk_score', typ: .col_f64}
		vsupport.Column{name: 'confidence_score', typ: .col_f64}
		vsupport.Column{name: 'alternative_plans', typ: .col_json}
		vsupport.Column{name: 'total_subtasks', typ: .col_int}
		vsupport.Column{name: 'parallel_groups', typ: .col_int}
		vsupport.Column{name: 'critical_path_length', typ: .col_int}
		vsupport.Column{name: 'completed_subtasks', typ: .col_int}
		vsupport.Column{name: 'failed_subtasks', typ: .col_int}
		vsupport.Column{name: 'skipped_subtasks', typ: .col_int}
		vsupport.Column{name: 'estimated_cost_usd', typ: .col_f64}
		vsupport.Column{name: 'estimated_latency_seconds', typ: .col_int}
		vsupport.Column{name: 'created_at', typ: .col_time}
		vsupport.Column{name: 'updated_at', typ: .col_time}
	]
}

pub fn plan_select_cols() string {
	return 'id, task_id, plan_graph, plan_document_key, plan_score, utility_score, reliability_score, cost_score, latency_score, risk_score, confidence_score, alternative_plans, total_subtasks, parallel_groups, critical_path_length, completed_subtasks, failed_subtasks, skipped_subtasks, estimated_cost_usd, estimated_latency_seconds, created_at, updated_at'
}

pub fn plan_from_row(r vsupport.PgRow) TaskPlan {
	return TaskPlan{
		id: vsupport.row_uuid(r, 0)
		task_id: vsupport.row_uuid(r, 1)
		plan_graph: vsupport.row_json_obj(r, 2)
		plan_document_key: vsupport.row_opt_str(r, 3)
		plan_score: vsupport.row_opt_f64(r, 4)
		utility_score: vsupport.row_opt_f64(r, 5)
		reliability_score: vsupport.row_opt_f64(r, 6)
		cost_score: vsupport.row_opt_f64(r, 7)
		latency_score: vsupport.row_opt_f64(r, 8)
		risk_score: vsupport.row_opt_f64(r, 9)
		confidence_score: vsupport.row_opt_f64(r, 10)
		alternative_plans: vsupport.row_json_arr(r, 11)
		total_subtasks: vsupport.row_int(r, 12)
		parallel_groups: vsupport.row_opt_int(r, 13)
		critical_path_length: vsupport.row_opt_int(r, 14)
		completed_subtasks: vsupport.row_int(r, 15)
		failed_subtasks: vsupport.row_int(r, 16)
		skipped_subtasks: vsupport.row_int(r, 17)
		estimated_cost_usd: vsupport.row_opt_f64(r, 18)
		estimated_latency_seconds: vsupport.row_opt_int(r, 19)
		created_at: vsupport.row_time(r, 20)
		updated_at: vsupport.row_time(r, 21)
	}
}

pub fn (t &TaskPlan) insert_vals() map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	v['task_id'] = t.task_id.str()
	v['plan_graph'] = vsupport.encode(t.plan_graph)
	if p := t.plan_document_key {
		v['plan_document_key'] = p
	}
	if p := t.plan_score {
		v['plan_score'] = '${p}'
	}
	if p := t.utility_score {
		v['utility_score'] = '${p}'
	}
	if p := t.reliability_score {
		v['reliability_score'] = '${p}'
	}
	if p := t.cost_score {
		v['cost_score'] = '${p}'
	}
	if p := t.latency_score {
		v['latency_score'] = '${p}'
	}
	if p := t.risk_score {
		v['risk_score'] = '${p}'
	}
	if p := t.confidence_score {
		v['confidence_score'] = '${p}'
	}
	if t.alternative_plans.len > 0 {
		v['alternative_plans'] = vsupport.encode_arr(t.alternative_plans)
	}
	v['total_subtasks'] = '${t.total_subtasks}'
	if p := t.parallel_groups {
		v['parallel_groups'] = '${p}'
	}
	if p := t.critical_path_length {
		v['critical_path_length'] = '${p}'
	}
	v['completed_subtasks'] = '${t.completed_subtasks}'
	v['failed_subtasks'] = '${t.failed_subtasks}'
	v['skipped_subtasks'] = '${t.skipped_subtasks}'
	if e := t.estimated_cost_usd {
		v['estimated_cost_usd'] = '${e}'
	}
	if e := t.estimated_latency_seconds {
		v['estimated_latency_seconds'] = '${e}'
	}
	return v
}

pub fn (t &TaskPlan) update_vals() map[string]string {
	mut v := t.insert_vals()
	v['updated_at'] = vsupport.time_sql(vsupport.now_utc())
	return v
}
