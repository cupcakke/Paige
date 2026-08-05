module validation

import vsupport
import core
import models
import schemas
import backend.services.capabilities
import json2

pub const confidence_thresholds = {
	'direct_response':            0.70
	'information_retrieval':      0.65
	'document_analysis':          0.70
	'structured_data_processing': 0.80
	'software_generation':        0.85
	'web_interaction':            0.75
	'code_execution':             0.90
	'multimodal_analysis':        0.65
	'composite_workflow':         0.70
}

pub const default_confidence_threshold = 0.65

pub struct ValidationEngine {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_validation_engine(db &vsupport.DbSession) &ValidationEngine {
	return &ValidationEngine{db: db}
}

pub fn (mut s ValidationEngine) validate_subtask_result(mut subtask models.Subtask, result schemas.WorkerResult, task_category ?string) !schemas.ValidationReport {
	core.validate_subtask_transition(core.subtask_status_from_value(subtask.status)!, core.subtask_status_validating)!
	subtask.status = core.subtask_status_validating
	vsupport.db_flush(mut s.db)!

	mut checks := []schemas.ValidationCheck{}
	now := core.now_utc()

	status_ok := result.status == 'completed'
	checks << schemas.ValidationCheck{
		check_name: 'worker_status'
		passed: status_ok
		details: "Worker returned status='${result.status}'"
		severity: if !status_ok { 'error' } else { 'info' }
	}

	schema_valid, schema_detail := validate_output_schema(subtask.capability_class, result.output_data)
	checks << schemas.ValidationCheck{
		check_name: 'output_schema'
		passed: schema_valid
		details: schema_detail
		severity: if !schema_valid { 'error' } else { 'info' }
	}

	threshold := confidence_thresholds[task_category or { '' }] or { default_confidence_threshold }
	confidence_ok := result.confidence_estimate >= threshold
	checks << schemas.ValidationCheck{
		check_name: 'confidence_threshold'
		passed: confidence_ok
		details: 'Confidence ${result.confidence_estimate:.3f} vs threshold ${threshold:.3f}'
		severity: if !confidence_ok { 'warning' } else { 'info' }
	}

	if subtask.expected_outputs.len > 0 {
		checks << check_artifact_existence(result.output_keys, subtask.expected_outputs)
	}
	if subtask.acceptance_criteria.len > 0 {
		crit_checks := check_acceptance_criteria(subtask.acceptance_criteria, result)
		for c in crit_checks {
			checks << c
		}
	}
	if subtask.capability_class == 'research' {
		checks << check_evidence_coverage(result)
	}
	if result.status == 'failed' {
		if msg := result.error_message {
			checks << schemas.ValidationCheck{
				check_name: 'error_present'
				passed: false
				details: 'Worker error: ${msg}'
				severity: 'error'
			}
		}
	}

	mut failing := []string{}
	for c in checks {
		if !c.passed && (c.severity == 'error' || c.severity == 'critical') {
			failing << c.check_name
		}
	}
	overall_passed := failing.len == 0

	mut repair_recommendation := ?string(none)
	if !overall_passed {
		repair_recommendation = build_repair_recommendation(failing, subtask, result)
	}

	mut validation_notes := []json2.Any{}
	for c in checks {
		validation_notes << json2.Any(schemas.validation_check_to_json(&c))
	}
	subtask.validation_notes = validation_notes
	subtask.confidence_estimate = result.confidence_estimate
	mut tool_call_notes := []json2.Any{}
	for tc in result.tool_call_records {
		tool_call_notes << json2.Any(schemas.tool_call_record_to_json(&tc))
	}
	subtask.tool_call_records = tool_call_notes
	mut evidence_notes := []json2.Any{}
	for e in result.evidence_references {
		evidence_notes << json2.Any(schemas.evidence_reference_to_json(&e))
	}
	subtask.evidence_references = evidence_notes
	subtask.elapsed_seconds = result.elapsed_seconds
	if ru := result.resource_usage {
		subtask.resource_usage = schemas.resource_usage_to_json(&ru)
	}
	subtask.result_summary = result.summary

	mut event_metadata := vsupport.jmap()
	event_metadata['checks'] = json2.Any(checks.len)
	event_metadata['failing'] = json2.Any(vsupport.strings_to_any(failing))
	event_metadata['overall_passed'] = json2.Any(overall_passed)
	event_metadata['confidence'] = json2.Any(result.confidence_estimate)
	validation_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: subtask.task_id
		subtask_id: subtask.id
		event_type: if overall_passed { 'VALIDATION_PASSED' } else { 'VALIDATION_FAILED' }
		actor_type: 'system'
		actor_id: 'validation_engine'
		event_metadata: event_metadata
		correlation_id: subtask.correlation_id
		occurred_at: now
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), validation_event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	retry_exhausted := subtask.retry_count >= subtask.max_retries && !overall_passed
	mut escalation_reason := ?string(none)
	if retry_exhausted {
		escalation_reason = 'Retry budget exhausted after ${subtask.retry_count} attempts.'
	}
	return schemas.ValidationReport{
		subtask_id: subtask.id
		validated_at: now
		overall_passed: overall_passed
		confidence_threshold_met: confidence_ok
		schema_valid: schema_valid
		checks: checks
		failing_checks: failing
		repair_recommendation: repair_recommendation
		requires_user_escalation: retry_exhausted
		escalation_reason: escalation_reason
	}
}

fn validate_output_schema(capability_class string, output_data map[string]json2.Any) (bool, string) {
	output_schema := capabilities.get_output_schema(capability_class) or {
		return true, 'No output schema registered; skipped.'
	}
	if output_data.len == 0 {
		return true, 'Output stored as artifact reference; inline validation skipped.'
	}
	errors := vsupport.schema_validate_collect(json2.Any(output_data), output_schema, '#')
	if errors.len > 0 {
		return false, 'Schema validation failed: ${errors[0]}'
	}
	return true, 'Output conforms to registered schema.'
}

fn check_artifact_existence(output_keys []string, expected_outputs map[string]json2.Any) schemas.ValidationCheck {
	expected_types := expected_outputs.keys()
	if expected_types.len == 0 {
		return schemas.ValidationCheck{
			check_name: 'artifact_existence'
			passed: true
			details: 'No expected outputs specified.'
		}
	}
	if output_keys.len > 0 {
		return schemas.ValidationCheck{
			check_name: 'artifact_existence'
			passed: true
			details: '${output_keys.len} output artifact(s) produced.'
		}
	}
	return schemas.ValidationCheck{
		check_name: 'artifact_existence'
		passed: false
		details: 'Expected outputs ${expected_types} but no output keys returned.'
		severity: 'error'
	}
}

fn check_acceptance_criteria(criteria []json2.Any, result schemas.WorkerResult) []schemas.ValidationCheck {
	mut checks := []schemas.ValidationCheck{}
	mut combined_parts := []string{}
	if s := result.summary {
		combined_parts << s
	}
	combined_parts << result.validation_notes.join(' ')
	combined_parts << vsupport.encode(result.output_data)
	combined_text := combined_parts.join(' ').to_lower()

	for i, criterion in criteria {
		mut criterion_text := ''
		match criterion {
			string { criterion_text = criterion }
			else { criterion_text = vsupport.json_to_string(criterion) }
		}
		mut keywords := []string{}
		for word in criterion_text.split(' ') {
			trimmed := word.to_lower()
			if trimmed.len > 3 && is_alpha_text(trimmed) {
				keywords << trimmed
			}
		}
		mut coverage := 1.0
		if keywords.len > 0 {
			mut matched := 0
			for kw in keywords {
				if combined_text.contains(kw) {
					matched++
				}
			}
			coverage = f64(matched) / f64(keywords.len)
		}
		passed := coverage >= 0.5
		checks << schemas.ValidationCheck{
			check_name: 'acceptance_criteria_${i}'
			passed: passed
			details: "Criterion: '${criterion_text}' (keyword coverage: ${coverage:.2f}%)"
			evidence: criterion_text
			severity: if !passed { 'warning' } else { 'info' }
		}
	}
	return checks
}

fn check_evidence_coverage(result schemas.WorkerResult) schemas.ValidationCheck {
	if result.evidence_references.len == 0 {
		return schemas.ValidationCheck{
			check_name: 'evidence_coverage'
			passed: false
			details: 'Research subtask produced no evidence references.'
			severity: 'warning'
		}
	}
	return schemas.ValidationCheck{
		check_name: 'evidence_coverage'
		passed: true
		details: '${result.evidence_references.len} evidence reference(s) provided.'
	}
}

fn is_alpha_text(s string) bool {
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

fn build_repair_recommendation(failing_checks []string, subtask &models.Subtask, result schemas.WorkerResult) string {
	mut lines := []string{}
	lines << "Validation failed for subtask '${subtask.label}'."
	lines << 'Failing checks: ${failing_checks.join(', ')}.'
	lines << 'Objective: ${subtask.objective}'
	if msg := result.error_message {
		lines << 'Worker error: ${msg}'
	}
	if subtask.acceptance_criteria.len > 0 {
		lines << 'Acceptance criteria: ${vsupport.encode_arr(subtask.acceptance_criteria)}'
	}
	lines << 'Please re-run the subtask addressing the failing checks.'
	return lines.join('\n')
}

pub fn create_repair_spec(subtask &models.Subtask, validation_report schemas.ValidationReport) schemas.RepairSpec {
	return schemas.RepairSpec{
		original_subtask_id: subtask.id
		failure_evidence: validation_report.repair_recommendation or { 'See validation checks.' }
		affected_outputs: subtask.expected_outputs.keys()
		repair_objective: "Fix the failing validation checks for subtask '${subtask.label}': ${validation_report.failing_checks.join(', ')}"
		acceptance_criterion: "All validation checks pass for '${subtask.label}': ${vsupport.encode_arr(subtask.acceptance_criteria)}"
		max_repair_attempts: 2
	}
}
