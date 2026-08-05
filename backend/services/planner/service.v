module planner

import vsupport
import core
import models
import schemas
import backend.services
import backend.services.providers
import json2

const planner_system_prompt = "You are an expert autonomous-agent task planner.\n\nGiven a complex task and its classification, produce 2 candidate execution plans.\n\nEach plan must be a JSON array of subtask specifications. Every subtask must have:\n- id: a UUID string\n- label: short human-readable name (<=200 chars)\n- objective: clear goal for the subtask\n- dependency_ids: array of UUIDs of subtasks that must complete first ([] if none)\n- capability_class: one of [research, document_extraction, browser_automation,\n  data_analysis, code_generation, code_execution, multimodal_analysis,\n  verification, synthesis]\n- inputs: dict of scoped input references (S3 keys, inline values)\n- expected_outputs: dict describing expected output artifacts\n- acceptance_criteria: list of verifiable criteria the subtask output must meet\n- max_retries: integer 1-5\n- max_time_budget_seconds: integer 30-7200\n- max_cost_budget_usd: float 0.05-50.0\n- risk_level: one of [low, medium, high, critical]\n\nRules:\n1. Subtasks must form a valid DAG (no cycles).\n2. Independent subtasks should have empty dependency_ids so they run in parallel.\n3. The final subtask must be of capability_class=synthesis and depend on all preceding results.\n4. Each subtask receives only the minimal context needed (principle of least privilege).\n5. acceptance_criteria must be verifiable by automated checks.\n\nReturn a JSON object with:\n{\n  \"candidates\": [\n    {\n      \"subtasks\": [...],\n      \"reasoning\": \"why this plan\",\n      \"estimated_cost_usd\": float,\n      \"estimated_latency_seconds\": int\n    },\n    ...\n  ]\n}"

pub struct PlannerService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_planner_service(db &vsupport.DbSession) &PlannerService {
	return &PlannerService{db: db}
}

fn score_plan(candidate map[string]json2.Any, task_max_cost f64, task_max_latency int) !schemas.PlanCandidate {
	mut subtasks := []schemas.SubtaskSpec{}
	for item in vsupport.jarr(candidate, 'subtasks') {
		spec := schemas.subtask_spec_from_json(vsupport.obj_from_jv(item))!
		subtasks << spec
	}
	subtasks = topological_sort(subtasks)!

	est_cost := vsupport.jf64(candidate, 'estimated_cost_usd')
	est_latency := vsupport.jint(candidate, 'estimated_latency_seconds')

	cost_score := vsupport.max_f64(0.0, 1.0 - (est_cost / vsupport.max_f64(task_max_cost, 0.01)))
	latency_score := vsupport.max_f64(0.0, 1.0 - (f64(est_latency) / f64(vsupport.max_int(task_max_latency, 1))))

	risk_penalties := {
		'low':      0.0
		'medium':   0.1
		'high':     0.3
		'critical': 0.6
	}
	mut risk_total := 0.0
	for s in subtasks {
		risk_total += risk_penalties[s.risk_level]
	}
	avg_risk_penalty := risk_total / f64(vsupport.max_int(subtasks.len, 1))
	risk_score := vsupport.max_f64(0.0, 1.0 - avg_risk_penalty)

	groups := find_parallel_groups(subtasks)
	parallelism := f64(groups.len) / f64(vsupport.max_int(subtasks.len, 1))
	reliability_score := vsupport.min_f64(1.0, 0.5 + parallelism * 0.5)

	mut total_criteria := 0
	for s in subtasks {
		total_criteria += s.acceptance_criteria.len
	}
	utility_score := vsupport.min_f64(1.0, f64(total_criteria) / f64(subtasks.len * 3 + 1))
	confidence_score := vsupport.min_f64(reliability_score, utility_score)

	plan_score := 0.25 * utility_score + 0.20 * reliability_score + 0.20 * cost_score + 0.15 * latency_score + 0.10 * risk_score + 0.10 * confidence_score

	mut reasoning := ?string(none)
	reasoning_raw := vsupport.jstr(candidate, 'reasoning')
	if reasoning_raw != '' {
		reasoning = reasoning_raw
	}
	return schemas.PlanCandidate{
		subtasks: subtasks
		plan_score: vsupport.round_f64(plan_score, 4)
		utility_score: vsupport.round_f64(utility_score, 4)
		reliability_score: vsupport.round_f64(reliability_score, 4)
		cost_score: vsupport.round_f64(cost_score, 4)
		latency_score: vsupport.round_f64(latency_score, 4)
		risk_score: vsupport.round_f64(risk_score, 4)
		confidence_score: vsupport.round_f64(confidence_score, 4)
		estimated_cost_usd: est_cost
		estimated_latency_seconds: est_latency
		reasoning: reasoning
	}
}

pub fn (mut s PlannerService) plan(mut task models.Task, classification schemas.ClassificationResult) !schemas.PlanningResult {
	core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_planning)!
	prev_status := task.status
	task.status = core.task_status_planning
	planning_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_STATUS_CHANGED'
		actor_type: 'system'
		actor_id: 'planner'
		from_status: prev_status
		to_status: core.task_status_planning
		reason: 'Planning started'
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), planning_event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	user_prompt := 'Task: ${task.title}\n\nDescription: ${task.description or { '(none)' }}\n\nCategory: ${classification.task_category}\nRequired capabilities: ${classification.required_capabilities.join(', ')}\nMax cost budget: \$${task.max_cost_usd or { core.settings().default_max_cost_usd }:.2f}\nMax latency budget: ${task.max_latency_seconds or { core.settings().default_max_latency_seconds }}s\nRisk level: ${classification.risk_level}\n\nInput references: ${vsupport.encode_pretty(task.input_references)}\n\nGenerate 2 candidate execution plans as described.'

	mut response_format := vsupport.jmap()
	response_format['type'] = json2.Any('json_object')
	response_format['schema'] = json2.Any(planning_schema())
	request := schemas.ChatCompletionRequest{
		messages: [
			schemas.ChatMessage{role: 'system', content: json2.Any(planner_system_prompt)}
			schemas.ChatMessage{role: 'user', content: json2.Any(user_prompt)}
		]
		response_format: response_format
		reasoning_effort: 'max'
		reasoning_history: 'preserved'
	}

	response := providers.routed_chat_completion(request, none)!

	trace := response.reasoning_trace
	mut metadata := vsupport.jmap()
	metadata['provider'] = json2.Any(response.provider_choice.provider)
	metadata['model'] = json2.Any(response.provider_choice.model)
	metadata['tokens_used'] = json2.Any(response.usage.total_tokens)
	services.persist_reasoning_trace(mut s.db, task.id, trace, 'planner', task.correlation_id, none, metadata) or {}

	task.total_tokens_used = (task.total_tokens_used or { 0 }) + response.usage.total_tokens
	task.actual_cost_usd = (task.actual_cost_usd or { 0.0 }) + (response.usage.cost_usd or { 0.0 })

	raw := vsupport.decode_json(response.content) or {
		return error('Planner returned non-JSON: ${err.msg()}')
	}
	mut candidate_list := vsupport.jarr(raw, 'candidates')
	if candidate_list.len == 0 {
		raw_any := json2.Any(raw)
		candidate_list = []json2.Any{}
		candidate_list << raw_any
	}
	if candidate_list.len == 0 {
		return error('Planner returned no candidate plans.')
	}

	mut scored := []schemas.PlanCandidate{}
	for item in candidate_list {
		scored << score_plan(vsupport.obj_from_jv(item), task.max_cost_usd or { core.settings().default_max_cost_usd }, task.max_latency_seconds or { core.settings().default_max_latency_seconds }) or { continue }
	}
	if scored.len == 0 {
		return error('All plan candidates were invalid.')
	}
	scored.sort(a.plan_score > b.plan_score)
	selected := scored[0]
	alternatives := scored[1..].clone()

	parallel_groups := find_parallel_groups(selected.subtasks)
	cp_len := critical_path_length(selected.subtasks)

	plan_doc := render_plan_document(task, selected)
	plan_doc_key := core.plan_key(task.id.str())
	core.upload_text(core.settings().minio_plans_bucket, plan_doc_key, plan_doc, 'text/markdown', {})!

	mut plan_graph := vsupport.jmap()
	mut graph_subtasks := []json2.Any{}
	for spec in selected.subtasks {
		graph_subtasks << json2.Any(schemas.subtask_spec_to_json(&spec))
	}
	plan_graph['subtasks'] = json2.Any(graph_subtasks)

	mut alternative_json := []json2.Any{}
	for alt in alternatives {
		alternative_json << json2.Any(schemas.plan_candidate_to_json(&alt))
	}

	task_plan := models.TaskPlan{
		id: vsupport.uuid_v4()
		task_id: task.id
		plan_graph: plan_graph
		plan_document_key: plan_doc_key
		plan_score: selected.plan_score
		utility_score: selected.utility_score
		reliability_score: selected.reliability_score
		cost_score: selected.cost_score
		latency_score: selected.latency_score
		risk_score: selected.risk_score
		confidence_score: selected.confidence_score
		alternative_plans: alternative_json
		total_subtasks: selected.subtasks.len
		parallel_groups: parallel_groups.len
		critical_path_length: cp_len
		completed_subtasks: 0
		failed_subtasks: 0
		skipped_subtasks: 0
		estimated_cost_usd: selected.estimated_cost_usd
		estimated_latency_seconds: selected.estimated_latency_seconds
	}
	vsupport.db_add(mut s.db, 'task_plans', models.plan_cols(), task_plan.insert_vals())!

	for spec in selected.subtasks {
		mut dependency_ids := []string{}
		for d in spec.dependency_ids {
			dependency_ids << d.str()
		}
		mut parallel_with_ids := []string{}
		for d in spec.parallel_with_ids {
			parallel_with_ids << d.str()
		}
		subtask := models.Subtask{
			id: spec.id
			task_id: task.id
			label: spec.label
			execution_order: spec.execution_order
			dependency_ids: dependency_ids
			parallel_with_ids: parallel_with_ids
			objective: spec.objective
			acceptance_criteria: spec.acceptance_criteria
			inputs: spec.inputs
			expected_outputs: spec.expected_outputs
			capability_class: spec.capability_class
			worker_config: spec.worker_config
			max_retries: spec.max_retries
			max_time_budget_seconds: spec.max_time_budget_seconds
			max_cost_budget_usd: spec.max_cost_budget_usd
			risk_level: spec.risk_level
			correlation_id: task.correlation_id
		}
		vsupport.db_add(mut s.db, 'subtasks', models.subtask_cols(), subtask.insert_vals())!
	}

	mut plan_event_metadata := vsupport.jmap()
	plan_event_metadata['total_subtasks'] = json2.Any(selected.subtasks.len)
	plan_event_metadata['parallel_groups'] = json2.Any(parallel_groups.len)
	plan_event_metadata['critical_path_length'] = json2.Any(cp_len)
	plan_event_metadata['plan_score'] = json2.Any(selected.plan_score)
	plan_event_metadata['estimated_cost_usd'] = json2.Any(selected.estimated_cost_usd)
	plan_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'PLAN_CREATED'
		actor_type: 'system'
		actor_id: 'planner'
		event_metadata: plan_event_metadata
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), plan_event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	return schemas.PlanningResult{
		selected_plan: selected
		alternative_plans: alternatives
		total_subtasks: selected.subtasks.len
		parallel_groups: parallel_groups.len
		critical_path_length: cp_len
		plan_document_key: plan_doc_key
	}
}

fn render_plan_document(task &models.Task, plan schemas.PlanCandidate) string {
	mut lines := []string{}
	lines << '# Execution Plan: ${task.title}'
	lines << ''
	lines << '**Task ID:** ${task.id}'
	lines << '**Plan Score:** ${plan.plan_score:.3f}'
	lines << '**Estimated Cost:** \$${plan.estimated_cost_usd:.4f}'
	lines << '**Estimated Latency:** ${plan.estimated_latency_seconds}s'
	lines << '**Total Subtasks:** ${plan.subtasks.len}'
	lines << ''
	lines << '## Subtasks'
	lines << ''
	for i, subtask in plan.subtasks {
		lines << '### ${i + 1}. ${subtask.label}'
		lines << '**Capability:** ${subtask.capability_class}'
		lines << '**Objective:** ${subtask.objective}'
		if subtask.dependency_ids.len > 0 {
			mut dep_labels := []string{}
			for d in subtask.dependency_ids {
				dep_labels << d.str()
			}
			lines << '**Depends on:** ${dep_labels.join(', ')}'
		}
		if subtask.acceptance_criteria.len > 0 {
			lines << '**Acceptance Criteria:**'
			for criterion in subtask.acceptance_criteria {
				match criterion {
					string { lines << '  - ${criterion}' }
					else {}
				}
			}
		}
		lines << '**Budget:** ${subtask.max_time_budget_seconds}s / \$${subtask.max_cost_budget_usd:.2f}'
		lines << '**Risk:** ${subtask.risk_level}'
		lines << ''
	}
	return lines.join('\n')
}

fn planning_schema() map[string]json2.Any {
	mut schema := vsupport.jmap()
	schema['type'] = json2.Any('object')
	mut required := []json2.Any{}
	required << json2.Any('candidates')
	schema['required'] = json2.Any(required)
	mut props := vsupport.jmap()
	mut candidates_prop := vsupport.jmap()
	candidates_prop['type'] = json2.Any('array')
	mut candidate_item := vsupport.jmap()
	candidate_item['type'] = json2.Any('object')
	mut candidate_req := []json2.Any{}
	candidate_req << json2.Any('subtasks')
	candidate_req << json2.Any('reasoning')
	candidate_req << json2.Any('estimated_cost_usd')
	candidate_req << json2.Any('estimated_latency_seconds')
	candidate_item['required'] = json2.Any(candidate_req)
	mut candidate_props := vsupport.jmap()
	mut subtasks_prop := vsupport.jmap()
	subtasks_prop['type'] = json2.Any('array')
	subtasks_prop['items'] = json2.Any(subtask_schema())
	candidate_props['subtasks'] = json2.Any(subtasks_prop)
	mut reasoning_prop := vsupport.jmap()
	reasoning_prop['type'] = json2.Any('string')
	candidate_props['reasoning'] = json2.Any(reasoning_prop)
	mut cost_prop := vsupport.jmap()
	cost_prop['type'] = json2.Any('number')
	cost_prop['minimum'] = json2.Any(0.0)
	candidate_props['estimated_cost_usd'] = json2.Any(cost_prop)
	mut lat_prop := vsupport.jmap()
	lat_prop['type'] = json2.Any('integer')
	lat_prop['minimum'] = json2.Any(0)
	candidate_props['estimated_latency_seconds'] = json2.Any(lat_prop)
	candidate_item['properties'] = json2.Any(candidate_props)
	candidates_prop['items'] = json2.Any(candidate_item)
	props['candidates'] = json2.Any(candidates_prop)
	schema['properties'] = json2.Any(props)
	return schema
}

fn subtask_schema() map[string]json2.Any {
	mut schema := vsupport.jmap()
	schema['type'] = json2.Any('object')
	required := ['id', 'label', 'objective', 'dependency_ids', 'capability_class', 'inputs', 'expected_outputs', 'acceptance_criteria', 'max_retries', 'max_time_budget_seconds', 'max_cost_budget_usd', 'risk_level']
	mut required_arr := []json2.Any{}
	for r in required {
		required_arr << json2.Any(r)
	}
	schema['required'] = json2.Any(required_arr)
	mut props := vsupport.jmap()
	mut id_prop := vsupport.jmap()
	id_prop['type'] = json2.Any('string')
	props['id'] = json2.Any(id_prop)
	mut label_prop := vsupport.jmap()
	label_prop['type'] = json2.Any('string')
	props['label'] = json2.Any(label_prop)
	mut obj_prop := vsupport.jmap()
	obj_prop['type'] = json2.Any('string')
	props['objective'] = json2.Any(obj_prop)
	mut dep_prop := vsupport.jmap()
	dep_prop['type'] = json2.Any('array')
	mut dep_items := vsupport.jmap()
	dep_items['type'] = json2.Any('string')
	dep_prop['items'] = json2.Any(dep_items)
	props['dependency_ids'] = json2.Any(dep_prop)
	mut cap_prop := vsupport.jmap()
	cap_prop['type'] = json2.Any('string')
	mut cap_enum := []json2.Any{}
	for c in schemas.subtask_capability_classes {
		cap_enum << json2.Any(c)
	}
	cap_prop['enum'] = json2.Any(cap_enum)
	props['capability_class'] = json2.Any(cap_prop)
	mut input_prop := vsupport.jmap()
	input_prop['type'] = json2.Any('object')
	props['inputs'] = json2.Any(input_prop)
	mut expected_prop := vsupport.jmap()
	expected_prop['type'] = json2.Any('object')
	props['expected_outputs'] = json2.Any(expected_prop)
	mut ac_prop := vsupport.jmap()
	ac_prop['type'] = json2.Any('array')
	mut ac_items := vsupport.jmap()
	ac_items['type'] = json2.Any('string')
	ac_prop['items'] = json2.Any(ac_items)
	props['acceptance_criteria'] = json2.Any(ac_prop)
	mut retries_prop := vsupport.jmap()
	retries_prop['type'] = json2.Any('integer')
	retries_prop['minimum'] = json2.Any(1)
	retries_prop['maximum'] = json2.Any(5)
	props['max_retries'] = json2.Any(retries_prop)
	mut time_prop := vsupport.jmap()
	time_prop['type'] = json2.Any('integer')
	time_prop['minimum'] = json2.Any(30)
	time_prop['maximum'] = json2.Any(7200)
	props['max_time_budget_seconds'] = json2.Any(time_prop)
	mut budget_prop := vsupport.jmap()
	budget_prop['type'] = json2.Any('number')
	budget_prop['minimum'] = json2.Any(0.05)
	budget_prop['maximum'] = json2.Any(50.0)
	props['max_cost_budget_usd'] = json2.Any(budget_prop)
	mut risk_prop := vsupport.jmap()
	risk_prop['type'] = json2.Any('string')
	mut risk_enum := []json2.Any{}
	for r in schemas.classification_risk_levels {
		risk_enum << json2.Any(r)
	}
	risk_prop['enum'] = json2.Any(risk_enum)
	props['risk_level'] = json2.Any(risk_prop)
	schema['properties'] = json2.Any(props)
	return schema
}
