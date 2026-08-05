module schemas

import vsupport
import json2
import time

pub struct ValidationCheck {
pub:
	check_name string
	passed     bool
	details    ?string
	evidence   ?string
	severity   string
}

pub fn validation_check_to_json(c &ValidationCheck) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['check_name'] = json2.Any(c.check_name)
	out['passed'] = json2.Any(c.passed)
	if v := c.details {
		out['details'] = json2.Any(v)
	}
	if v := c.evidence {
		out['evidence'] = json2.Any(v)
	}
	out['severity'] = json2.Any(c.severity)
	return out
}

pub struct ValidationReport {
pub:
	subtask_id                 vsupport.Uuid
	validated_at               time.Time
	overall_passed             bool
	confidence_threshold_met   bool
	schema_valid               bool
	checks                     []ValidationCheck
	failing_checks             []string
	repair_recommendation      ?string
	requires_user_escalation   bool
	escalation_reason          ?string
}

pub fn validation_report_to_json(r &ValidationReport) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['subtask_id'] = json2.Any(r.subtask_id.str())
	out['validated_at'] = json2.Any(vsupport.isoformat(r.validated_at))
	out['overall_passed'] = json2.Any(r.overall_passed)
	out['confidence_threshold_met'] = json2.Any(r.confidence_threshold_met)
	out['schema_valid'] = json2.Any(r.schema_valid)
	mut checks := []json2.Any{}
	for c in r.checks {
		checks << json2.Any(validation_check_to_json(&c))
	}
	out['checks'] = json2.Any(checks)
	out['failing_checks'] = json2.Any(vsupport.strings_to_any(r.failing_checks))
	if v := r.repair_recommendation {
		out['repair_recommendation'] = json2.Any(v)
	}
	out['requires_user_escalation'] = json2.Any(r.requires_user_escalation)
	if v := r.escalation_reason {
		out['escalation_reason'] = json2.Any(v)
	}
	return out
}

pub struct RepairSpec {
pub:
	original_subtask_id  vsupport.Uuid
	failure_evidence     string
	affected_outputs     []string
	reproduction_command ?string
	repair_objective     string
	acceptance_criterion string
	max_repair_attempts  int
}

pub struct ReviewResult {
pub:
	task_id                      vsupport.Uuid
	reviewed_at                  time.Time
	passed                       bool
	missing_requirements         []string
	unsupported_claims           []string
	incomplete_artifacts         []string
	unmet_acceptance_criteria    []string
	policy_violations            []string
	unresolved_validation_failures []string
	corrective_subtasks          []json2.Any
	review_summary               string
	confidence                   f64
}

pub fn review_result_from_json(task_id vsupport.Uuid, m map[string]json2.Any) !ReviewResult {
	passed := vsupport.jbool(m, 'passed')
	review_summary := vsupport.jstr(m, 'review_summary')
	confidence := vsupport.jf64(m, 'confidence')
	if confidence < 0.0 || confidence > 1.0 {
		return vsupport.validation_error('confidence must be between 0 and 1')
	}
	return ReviewResult{
		task_id: task_id
		reviewed_at: vsupport.now_utc()
		passed: passed
		missing_requirements: str_list_from_json(vsupport.jarr(m, 'missing_requirements'))
		unsupported_claims: str_list_from_json(vsupport.jarr(m, 'unsupported_claims'))
		incomplete_artifacts: str_list_from_json(vsupport.jarr(m, 'incomplete_artifacts'))
		unmet_acceptance_criteria: str_list_from_json(vsupport.jarr(m, 'unmet_acceptance_criteria'))
		policy_violations: str_list_from_json(vsupport.jarr(m, 'policy_violations'))
		unresolved_validation_failures: str_list_from_json(vsupport.jarr(m, 'unresolved_validation_failures'))
		corrective_subtasks: vsupport.jarr(m, 'corrective_subtasks')
		review_summary: review_summary
		confidence: confidence
	}
}

fn str_list_from_json(arr []json2.Any) []string {
	mut out := []string{}
	for v in arr {
		match v {
			string { out << v }
			else {}
		}
	}
	return out
}

pub fn review_result_to_json(r &ReviewResult) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['task_id'] = json2.Any(r.task_id.str())
	out['reviewed_at'] = json2.Any(vsupport.isoformat(r.reviewed_at))
	out['passed'] = json2.Any(r.passed)
	out['missing_requirements'] = json2.Any(vsupport.strings_to_any(r.missing_requirements))
	out['unsupported_claims'] = json2.Any(vsupport.strings_to_any(r.unsupported_claims))
	out['incomplete_artifacts'] = json2.Any(vsupport.strings_to_any(r.incomplete_artifacts))
	out['unmet_acceptance_criteria'] = json2.Any(vsupport.strings_to_any(r.unmet_acceptance_criteria))
	out['policy_violations'] = json2.Any(vsupport.strings_to_any(r.policy_violations))
	out['unresolved_validation_failures'] = json2.Any(vsupport.strings_to_any(r.unresolved_validation_failures))
	out['corrective_subtasks'] = json2.Any(r.corrective_subtasks)
	out['review_summary'] = json2.Any(r.review_summary)
	out['confidence'] = json2.Any(r.confidence)
	return out
}
