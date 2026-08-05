module workers

import vsupport
import core
import schemas
import json2

const verification_system_prompt = "You are a strict quality-assurance verifier.\n\nGiven a subtask result and its acceptance criteria, determine whether each criterion is met.\nDo not be lenient; require concrete evidence for each claim.\n\nReturn JSON:\n{\n  \"passed\": bool,\n  \"criterion_results\": [\n    {\"criterion\": str, \"passed\": bool, \"evidence\": str, \"notes\": str}\n  ],\n  \"unsupported_claims\": [\"...\"],\n  \"confidence\": 0.0-1.0,\n  \"repair_recommendation\": str or null\n}"

pub fn verification_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	result_key := vsupport.jstr(worker_input.inputs, 'result_key')
	mut acceptance_criteria := []json2.Any{}
	criteria_raw := vsupport.jarr(worker_input.inputs, 'acceptance_criteria')
	if criteria_raw.len > 0 {
		acceptance_criteria = criteria_raw.clone()
	} else {
		acceptance_criteria = worker_input.acceptance_criteria.clone()
	}
	mut confidence_threshold := vsupport.jf64(worker_input.inputs, 'confidence_threshold')
	if confidence_threshold == 0.0 {
		confidence_threshold = 0.7
	}

	if acceptance_criteria.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'completed'
			summary: 'No acceptance criteria provided; verification skipped.'
			output_data: {'passed': json2.Any(true), 'criterion_results': json2.Any([]json2.Any{}), 'confidence': json2.Any(1.0)}
			confidence_estimate: 1.0
		}
	}

	mut result_text := '(result not available)'
	if result_key != '' {
		downloaded := core.download_text(core.settings().minio_artifacts_bucket, result_key) or {
			w.record_tool_call('download_result', 'key=${result_key}', none, none, false, err.msg(), none, none)
			'(result not available)'
		}
		if downloaded != '(result not available)' {
			result_text = downloaded
			w.record_tool_call('download_result', 'key=${result_key}', 'chars=${result_text.len}', none, true, none, none, none)
		}
	}

	verification_content, tokens := w.llm_call(verification_system_prompt,
		'Acceptance criteria:\n${vsupport.encode_arr(acceptance_criteria)}\n\nResult to verify (first 6000 chars):\n${result_text[..vsupport.min_int(result_text.len, 6000)]}\n\nConfidence threshold: ${confidence_threshold}',
		{'type': json2.Any('json_object')}, 0.1, none)!

	mut verification := vsupport.decode_json(verification_content) or {
		{
			'passed':                 json2.Any(false)
			'criterion_results':      json2.Any([]json2.Any{})
			'unsupported_claims':     json2.Any([]json2.Any{})
			'confidence':             json2.Any(0.3)
			'repair_recommendation':  json2.Any('Verification LLM returned non-JSON.')
		}
	}

	mut passed := vsupport.jbool(verification, 'passed')
	confidence := vsupport.jf64(verification, 'confidence')
	threshold_met := confidence >= confidence_threshold
	if !threshold_met && passed {
		passed = false
		verification['repair_recommendation'] = json2.Any('Confidence ${confidence:.3f} is below threshold ${confidence_threshold:.3f}.')
	}

	report_key := core.artifact_key(worker_input.task_id.str(), 'verification_${worker_input.subtask_id}.json')
	core.upload_text(core.settings().minio_artifacts_bucket, report_key, vsupport.encode_pretty(verification), 'application/json', {})!

	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: if passed { 'completed' } else { 'needs_repair' }
		summary: 'Verification ${if passed { 'PASSED' } else { 'FAILED' }}. Confidence: ${confidence:.3f}. Criteria checked: ${acceptance_criteria.len}.'
		output_keys: [report_key]
		output_data: {
			'passed':                     json2.Any(passed)
			'confidence_threshold_met':   json2.Any(threshold_met)
			'criterion_results':          vsupport.jget(verification, 'criterion_results')
			'unsupported_claims':         vsupport.jget(verification, 'unsupported_claims')
			'repair_recommendation':      vsupport.jget(verification, 'repair_recommendation')
		}
		validation_notes: ['Criteria checked: ${acceptance_criteria.len}', 'Passed: ${passed}', 'Confidence: ${confidence:.3f} (threshold: ${confidence_threshold:.3f})']
		confidence_estimate: vsupport.clamp_f64(confidence, 0.0, 1.0)
		resource_usage: schemas.ResourceUsage{tokens_total: tokens}
	}
}
