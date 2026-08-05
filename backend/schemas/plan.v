module schemas

import vsupport
import json2

pub struct SubtaskSpec {
pub:
	id                    vsupport.Uuid
	label                 string
	objective             string
	dependency_ids        []vsupport.Uuid
	parallel_with_ids     []vsupport.Uuid
	capability_class      string
	inputs                map[string]json2.Any
	expected_outputs      map[string]json2.Any
	acceptance_criteria   []json2.Any
	max_retries           int
	max_time_budget_seconds int
	max_cost_budget_usd   f64
	risk_level            string
	worker_config         map[string]json2.Any
pub mut:
	execution_order       int
}

pub const subtask_capability_classes = ['research', 'document_extraction', 'browser_automation', 'data_analysis', 'code_generation', 'code_execution', 'multimodal_analysis', 'verification', 'synthesis']

pub fn subtask_spec_from_json(m map[string]json2.Any) !SubtaskSpec {
	id_raw := vsupport.jstr(m, 'id')
	id := vsupport.uuid_parse(id_raw) or { return vsupport.validation_error('id must be a valid UUID') }
	label := vsupport.jstr(m, 'label')
	vsupport.validate_str_length(label, 1, 200, 'label')!
	objective := vsupport.jstr(m, 'objective')
	vsupport.validate_str_length(objective, 1, 100000, 'objective')!
	dependency_ids := uuid_list_from_json(vsupport.jarr(m, 'dependency_ids'))
	parallel_with_ids := uuid_list_from_json(vsupport.jarr(m, 'parallel_with_ids'))
	capability_class := vsupport.jstr(m, 'capability_class')
	vsupport.validate_one_of(capability_class, subtask_capability_classes, 'capability_class')!
	inputs := vsupport.jobj(m, 'inputs')
	expected_outputs := vsupport.jobj(m, 'expected_outputs')
	acceptance_criteria := vsupport.jarr(m, 'acceptance_criteria')
	max_retries := vsupport.jint(m, 'max_retries')
	vsupport.validate_int_range(max_retries, 0, 10, 'max_retries')!
	max_time_budget_seconds := vsupport.jint(m, 'max_time_budget_seconds')
	vsupport.validate_int_range(max_time_budget_seconds, 10, 7200, 'max_time_budget_seconds')!
	max_cost_budget_usd := vsupport.jf64(m, 'max_cost_budget_usd')
	vsupport.validate_float_range(max_cost_budget_usd, 0.0, 100.0, 'max_cost_budget_usd')!
	risk_level := vsupport.jstr(m, 'risk_level')
	vsupport.validate_one_of(risk_level, classification_risk_levels, 'risk_level')!
	worker_config := vsupport.jobj(m, 'worker_config')
	execution_order := vsupport.jint(m, 'execution_order')
	return SubtaskSpec{
		id: id
		label: label
		objective: objective
		dependency_ids: dependency_ids
		parallel_with_ids: parallel_with_ids
		capability_class: capability_class
		inputs: inputs
		expected_outputs: expected_outputs
		acceptance_criteria: acceptance_criteria
		max_retries: max_retries
		max_time_budget_seconds: max_time_budget_seconds
		max_cost_budget_usd: max_cost_budget_usd
		risk_level: risk_level
		worker_config: worker_config
		execution_order: execution_order
	}
}

fn uuid_list_from_json(arr []json2.Any) []vsupport.Uuid {
	mut out := []vsupport.Uuid{}
	for v in arr {
		match v {
			string {
				if u := vsupport.uuid_parse(v) {
					out << u
				}
			}
			else {}
		}
	}
	return out
}

pub fn subtask_spec_to_json(s &SubtaskSpec) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['id'] = json2.Any(s.id.str())
	out['label'] = json2.Any(s.label)
	out['objective'] = json2.Any(s.objective)
	if s.dependency_ids.len > 0 {
		mut deps := []json2.Any{}
		for d in s.dependency_ids {
			deps << json2.Any(d.str())
		}
		out['dependency_ids'] = json2.Any(deps)
	}
	if s.parallel_with_ids.len > 0 {
		mut pars := []json2.Any{}
		for d in s.parallel_with_ids {
			pars << json2.Any(d.str())
		}
		out['parallel_with_ids'] = json2.Any(pars)
	}
	out['capability_class'] = json2.Any(s.capability_class)
	if s.inputs.len > 0 {
		out['inputs'] = json2.Any(s.inputs)
	}
	if s.expected_outputs.len > 0 {
		out['expected_outputs'] = json2.Any(s.expected_outputs)
	}
	if s.acceptance_criteria.len > 0 {
		out['acceptance_criteria'] = json2.Any(s.acceptance_criteria)
	}
	out['max_retries'] = json2.Any(s.max_retries)
	out['max_time_budget_seconds'] = json2.Any(s.max_time_budget_seconds)
	out['max_cost_budget_usd'] = json2.Any(s.max_cost_budget_usd)
	out['risk_level'] = json2.Any(s.risk_level)
	if s.worker_config.len > 0 {
		out['worker_config'] = json2.Any(s.worker_config)
	}
	out['execution_order'] = json2.Any(s.execution_order)
	return out
}

pub struct PlanCandidate {
pub:
	subtasks              []SubtaskSpec
	plan_score            f64
	utility_score         f64
	reliability_score     f64
	cost_score            f64
	latency_score         f64
	risk_score            f64
	confidence_score      f64
	estimated_cost_usd    f64
	estimated_latency_seconds int
	reasoning             ?string
}

pub fn plan_candidate_to_json(p &PlanCandidate) map[string]json2.Any {
	mut out := vsupport.jmap()
	mut subtasks := []json2.Any{}
	for s in p.subtasks {
		subtasks << json2.Any(subtask_spec_to_json(&s))
	}
	out['subtasks'] = json2.Any(subtasks)
	out['plan_score'] = json2.Any(p.plan_score)
	out['utility_score'] = json2.Any(p.utility_score)
	out['reliability_score'] = json2.Any(p.reliability_score)
	out['cost_score'] = json2.Any(p.cost_score)
	out['latency_score'] = json2.Any(p.latency_score)
	out['risk_score'] = json2.Any(p.risk_score)
	out['confidence_score'] = json2.Any(p.confidence_score)
	out['estimated_cost_usd'] = json2.Any(p.estimated_cost_usd)
	out['estimated_latency_seconds'] = json2.Any(p.estimated_latency_seconds)
	if r := p.reasoning {
		out['reasoning'] = json2.Any(r)
	}
	return out
}

pub struct PlanningResult {
pub:
	selected_plan        PlanCandidate
	alternative_plans    []PlanCandidate
	total_subtasks       int
	parallel_groups      int
	critical_path_length int
	plan_document_key    ?string
}

pub fn planning_result_to_json(p &PlanningResult) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['selected_plan'] = json2.Any(plan_candidate_to_json(&p.selected_plan))
	mut alternatives := []json2.Any{}
	for a in p.alternative_plans {
		alternatives << json2.Any(plan_candidate_to_json(&a))
	}
	out['alternative_plans'] = json2.Any(alternatives)
	out['total_subtasks'] = json2.Any(p.total_subtasks)
	out['parallel_groups'] = json2.Any(p.parallel_groups)
	out['critical_path_length'] = json2.Any(p.critical_path_length)
	if k := p.plan_document_key {
		out['plan_document_key'] = json2.Any(k)
	}
	return out
}

pub fn plan_response_to_json(task_id vsupport.Uuid, total_subtasks int, parallel_groups ?int,
	critical_path_length ?int, estimated_cost_usd ?f64, estimated_latency_seconds ?int,
	plan_score ?f64, plan_document_url ?string) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['task_id'] = json2.Any(task_id.str())
	out['total_subtasks'] = json2.Any(total_subtasks)
	if v := parallel_groups {
		out['parallel_groups'] = json2.Any(v)
	}
	if v := critical_path_length {
		out['critical_path_length'] = json2.Any(v)
	}
	if v := estimated_cost_usd {
		out['estimated_cost_usd'] = json2.Any(v)
	}
	if v := estimated_latency_seconds {
		out['estimated_latency_seconds'] = json2.Any(v)
	}
	if v := plan_score {
		out['plan_score'] = json2.Any(v)
	}
	if v := plan_document_url {
		out['plan_document_url'] = json2.Any(v)
	}
	return out
}
