module workers

import vsupport
import core
import schemas
import json2

const synthesis_system_prompt = "You are a synthesis engine for an autonomous AI platform.\n\nYour role is to integrate verified research, analysis, and generated artifacts from multiple\nspecialist workers into a single coherent, high-quality final deliverable.\n\nRequirements:\n1. Preserve all inline citations from source materials using [Source: URL or reference] notation.\n2. Resolve conflicts using source quality, recency, directness, and confidence scores.\n3. Label derived values, assumptions, and confidence levels explicitly.\n4. Structure the output clearly according to the requested output format.\n5. Include a summary of known limitations.\n6. Do NOT invent facts not present in the provided materials.\n\nReturn a JSON object:\n{\n  \"final_output\": \"...\",\n  \"format\": \"markdown\",\n  \"citations\": [{\"ref\": \"...\", \"url\": \"...\", \"excerpt\": \"...\"}],\n  \"key_findings\": [\"...\"],\n  \"limitations\": [\"...\"],\n  \"confidence\": 0.0-1.0\n}"

pub fn synthesis_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	subtask_results := vsupport.jarr(worker_input.inputs, 'subtask_results')
	mut output_formats := string_list_from_any(vsupport.jarr(worker_input.inputs, 'output_formats'))
	if output_formats.len == 0 {
		output_formats = ['markdown']
	}
	task_objective := vsupport.jstr(worker_input.inputs, 'task_objective')
	mut objective := task_objective
	if objective == '' {
		objective = worker_input.objective
	}

	if subtask_results.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'No subtask results provided for synthesis.'
			error_code: 'NO_INPUTS'
			error_message: 'subtask_results is empty.'
			confidence_estimate: 0.0
		}
	}

	mut context_parts := []string{}
	for i, sr in subtask_results {
		obj := vsupport.obj_from_jv(sr)
		mut label := vsupport.jstr(obj, 'label')
		if label == '' {
			label = 'Subtask ${i + 1}'
		}
		summary := vsupport.jstr(obj, 'summary')
		mut output := vsupport.json_to_string(vsupport.jget(obj, 'output_data'))
		if output.len > 2000 {
			output = output[..2000]
		}
		context_parts << '--- Source ${i + 1}: ${label} ---\nSummary: ${summary}\nOutput: ${output}\n'
	}
	context_text := context_parts.join('\n')
	user_prompt := 'Task objective: ${objective}\n\nRequested output formats: ${output_formats.join(', ')}\n\nAvailable verified outputs:\n${context_text}\n\nSynthesise a final comprehensive deliverable.'

	content, tokens_used := w.llm_call(synthesis_system_prompt, user_prompt, {'type': json2.Any('json_object')}, 0.2, none)!

	synthesis := vsupport.decode_json(content) or { synthesis_fallback(content) }
	final_output := vsupport.jstr(synthesis, 'final_output')
	confidence := vsupport.jf64(synthesis, 'confidence')

	primary_format := if output_formats.len > 0 { output_formats[0] } else { 'markdown' }
	mut ext := 'md'
	match primary_format {
		'markdown' { ext = 'md' }
		'json' { ext = 'json' }
		'html' { ext = 'html' }
		'text' { ext = 'txt' }
		else { ext = 'md' }
	}
	report_key := core.artifact_key(worker_input.task_id.str(), 'final_report.${ext}')
	report_content_type := if primary_format == 'markdown' { 'text/markdown' } else { 'application/octet-stream' }
	core.upload_text(core.settings().minio_artifacts_bucket, report_key, final_output, report_content_type, {})!

	manifest_key := core.artifact_key(worker_input.task_id.str(), 'synthesis_manifest.json')
	mut manifest := vsupport.jmap()
	manifest['task_objective'] = json2.Any(objective)
	manifest['output_formats'] = json2.Any(vsupport.strings_to_any(output_formats))
	manifest['citations'] = vsupport.jget(synthesis, 'citations')
	manifest['key_findings'] = vsupport.jget(synthesis, 'key_findings')
	manifest['limitations'] = vsupport.jget(synthesis, 'limitations')
	manifest['confidence'] = json2.Any(confidence)
	manifest['source_count'] = json2.Any(subtask_results.len)
	mut artifacts := []json2.Any{}
	mut report_artifact := vsupport.jmap()
	report_artifact['key'] = json2.Any(report_key)
	report_artifact['format'] = json2.Any(primary_format)
	report_artifact['description'] = json2.Any('Primary synthesised report')
	artifacts << json2.Any(report_artifact)
	manifest['artifacts'] = json2.Any(artifacts)
	core.upload_text(core.settings().minio_artifacts_bucket, manifest_key, vsupport.encode_pretty(manifest), 'application/json', {})!

	mut evidence_refs := []schemas.EvidenceReference{}
	for cit in vsupport.jarr(synthesis, 'citations') {
		obj := vsupport.obj_from_jv(cit)
		evidence_refs << schemas.EvidenceReference{
			source_url: vsupport.jstr(obj, 'url')
			excerpt: vsupport.jstr(obj, 'excerpt')
			confidence: 0.8
		}
	}

	mut output_data := vsupport.jmap()
	mut summary := final_output
	if summary.len > 500 {
		summary = summary[..500] + '...'
	}
	output_data['summary'] = json2.Any(summary)
	output_data['format'] = json2.Any(primary_format)
	output_data['key_findings'] = vsupport.jget(synthesis, 'key_findings')
	output_data['limitations'] = vsupport.jget(synthesis, 'limitations')
	output_data['artifacts'] = json2.Any(artifacts)
	output_data['manifest'] = json2.Any(manifest)

	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: 'Synthesised ${subtask_results.len} source(s) into final report.'
		output_keys: [report_key, manifest_key]
		output_data: output_data
		evidence_references: evidence_refs
		validation_notes: ['Sources integrated: ${subtask_results.len}', 'Output format: ${primary_format}', 'Citations: ${vsupport.jarr(synthesis, 'citations').len}']
		confidence_estimate: vsupport.clamp_f64(confidence, 0.0, 1.0)
		resource_usage: schemas.ResourceUsage{tokens_total: tokens_used}
	}
}

fn string_list_from_any(arr []json2.Any) []string {
	mut out := []string{}
	for v in arr {
		match v {
			string { out << v }
			else {}
		}
	}
	return out
}


fn synthesis_fallback(content string) map[string]json2.Any {
	mut synthesis := vsupport.jmap()
	synthesis['final_output'] = json2.Any(content)
	synthesis['format'] = json2.Any('text')
	synthesis['citations'] = json2.Any([]json2.Any{})
	synthesis['key_findings'] = json2.Any([]json2.Any{})
	mut limitations := []json2.Any{}
	limitations << json2.Any('JSON parsing failed; raw text synthesis provided.')
	synthesis['limitations'] = json2.Any(limitations)
	synthesis['confidence'] = json2.Any(0.5)
	return synthesis
}
