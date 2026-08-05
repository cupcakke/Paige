module tests

import vsupport
import backend.schemas
import backend.core
import backend.models
import backend.services.validation
import json2

fn make_worker_result(status string, confidence f64, output_data map[string]json2.Any, error_message ?string,
	summary string, output_keys []string, evidence []string, validation_notes []string) schemas.WorkerResult {
	mut evidence_refs := []schemas.EvidenceReference{}
	for e in evidence {
		evidence_refs << schemas.EvidenceReference{source_url: e, excerpt: 'sample', confidence: 0.8}
	}
	mut output := output_data.clone()
	if output.len == 0 {
		output = vsupport.jmap()
		output['summary'] = json2.Any(summary)
	}
	return schemas.WorkerResult{
		subtask_id: vsupport.uuid_v4()
		status: status
		summary: summary
		confidence_estimate: confidence
		output_data: output
		output_keys: output_keys
		error_message: error_message
		evidence_references: evidence_refs
		validation_notes: validation_notes
	}
}

fn mock_subtask(capability_class string, retry_count int, max_retries int, label string) models.Subtask {
	mut acceptance := []json2.Any{}
	if capability_class == 'research' {
		acceptance << json2.Any('The summary must contain relevant findings')
	}
	mut expected := vsupport.jmap()
	expected['summary'] = json2.Any('expected')
	return models.Subtask{
		id: vsupport.uuid_v4()
		task_id: vsupport.uuid_v4()
		status: core.subtask_status_running
		capability_class: capability_class
		acceptance_criteria: acceptance
		expected_outputs: expected
		retry_count: retry_count
		max_retries: max_retries
		correlation_id: 'test-corr'
		label: label
		objective: 'Research something'
	}
}

fn test_validation_passes_for_high_confidence_completed_result() {
	mut db := open_test_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	mut subtask := mock_subtask('research', 0, 3, 'Test subtask')
	engine := validation.new_validation_engine(db)
	result := make_worker_result('completed', 0.95, vsupport.jmap(), none, 'The research findings show relevant data.', ['tasks/test/artifacts/output.json'], ['https://example.com/source1', 'https://example.com/source2'], []string{})
	report := engine.validate_subtask_result(mut subtask, result, 'information_retrieval') or { assert false; return }
	assert report.schema_valid
	assert report.confidence_threshold_met
	assert !report.requires_user_escalation
}

fn test_validation_fails_for_low_confidence_result() {
	mut db := open_test_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	mut subtask := mock_subtask('code_execution', 0, 3, 'Execute code')
	engine := validation.new_validation_engine(db)
	mut output := vsupport.jmap()
	output['exit_code'] = json2.Any(0)
	output['stdout'] = json2.Any('')
	result := make_worker_result('completed', 0.2, output, none, 'Test output', []string{}, []string{}, []string{})
	report := engine.validate_subtask_result(mut subtask, result, 'code_execution') or { assert false; return }
	assert !report.confidence_threshold_met
	assert 'confidence_threshold' in report.failing_checks
}

fn test_validation_fails_for_failed_worker_status() {
	mut db := open_test_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	mut subtask := mock_subtask('research', 0, 3, 'Research')
	engine := validation.new_validation_engine(db)
	result := make_worker_result('failed', 0.0, vsupport.jmap(), 'HTTP connection timeout.', 'Test output', []string{}, []string{}, []string{})
	report := engine.validate_subtask_result(mut subtask, result, 'information_retrieval') or { assert false; return }
	assert !report.overall_passed
	assert 'worker_status' in report.failing_checks
}

fn test_validation_escalates_when_retry_budget_exhausted() {
	mut db := open_test_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	mut subtask := mock_subtask('research', 3, 3, 'Research')
	engine := validation.new_validation_engine(db)
	result := make_worker_result('failed', 0.0, vsupport.jmap(), none, 'Test output', []string{}, []string{}, []string{})
	report := engine.validate_subtask_result(mut subtask, result, 'information_retrieval') or { assert false; return }
	assert report.requires_user_escalation
	assert report.escalation_reason != none
}

fn test_all_categories_have_thresholds() {
	mut thresholds := validation.confidence_thresholds.clone()
	for cat in ['direct_response', 'information_retrieval', 'document_analysis', 'structured_data_processing', 'software_generation', 'web_interaction', 'code_execution', 'multimodal_analysis', 'composite_workflow'] {
		assert cat in thresholds
	}
}

fn test_code_execution_has_highest_threshold() {
	mut thresholds := validation.confidence_thresholds.clone()
	mut max_other := 0.0
	for k, v in thresholds {
		if k != 'code_execution' && v > max_other {
			max_other = v
		}
	}
	assert thresholds['code_execution'] >= max_other
}

fn test_thresholds_in_valid_range() {
	mut thresholds := validation.confidence_thresholds.clone()
	for _, threshold in thresholds {
		assert threshold >= 0.0
		assert threshold <= 1.0
	}
}

fn open_test_db() !&vsupport.DbSession {
	if !vsupport.db_connected() {
		url := vsupport.env_or('DATABASE_URL', 'postgresql://agentos:agentos_secret@localhost:5432/agentos_test')
		vsupport.db_connect(url)!
	}
	return vsupport.db_open()
}
