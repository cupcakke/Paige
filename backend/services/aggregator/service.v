module aggregator

import vsupport
import core
import models
import schemas
import backend.services.workers
import json2

pub struct AggregatorService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_aggregator_service(db &vsupport.DbSession) &AggregatorService {
	return &AggregatorService{db: db}
}

pub fn (mut s AggregatorService) aggregate(mut task models.Task) ! {
	rows := vsupport.db_query(mut s.db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE task_id = $1 AND status = $2 ORDER BY execution_order', [task.id.str(), core.subtask_status_completed])!
	mut completed_subtasks := []models.Subtask{}
	for row in rows {
		completed_subtasks << models.subtask_from_row(row)
	}
	if completed_subtasks.len == 0 {
		core.get_logger('aggregator').warning('No completed subtasks to aggregate', 'task_id', task.id.str())
	}

	mut subtask_results := []json2.Any{}
	for subtask in completed_subtasks {
		mut result_data := vsupport.jmap()
		if key := subtask.result_key {
			raw := core.download_text(core.settings().minio_artifacts_bucket, key) or {
				result_data = vsupport.jmap()
				continue
			}
			result_data = vsupport.decode_json(raw) or { vsupport.jmap() }
		}
		mut entry := vsupport.jmap()
		entry['subtask_id'] = json2.Any(subtask.id.str())
		entry['label'] = json2.Any(subtask.label)
		entry['capability_class'] = json2.Any(subtask.capability_class)
		entry['summary'] = json2.Any(subtask.result_summary or { '' })
		entry['output_data'] = json2.Any(result_data)
		entry['confidence'] = json2.Any(subtask.confidence_estimate or { 0.5 })
		entry['evidence_references'] = json2.Any(subtask.evidence_references)
		subtask_results << json2.Any(entry)
	}

	subtask_results = deduplicate_results(subtask_results)

	mut synthesis_input := vsupport.jmap()
	synthesis_input['subtask_results'] = json2.Any(subtask_results)
	mut output_formats := []json2.Any{}
	for f in task.preferred_output_formats {
		output_formats << json2.Any(f)
	}
	if output_formats.len == 0 {
		output_formats << json2.Any('markdown')
	}
	synthesis_input['output_formats'] = json2.Any(output_formats)
	synthesis_input['task_objective'] = json2.Any(task.title + (if d := task.description { '\n\n${d}' } else { '' }))

	worker_input := schemas.WorkerInput{
		subtask_id: vsupport.uuid_v4()
		task_id: task.id
		capability_class: 'synthesis'
		objective: task.title
		inputs: synthesis_input
		correlation_id: task.correlation_id
	}

	mut worker := workers.BaseWorker{}
	synthesis_result := worker.execute(worker_input, workers.synthesis_worker_run)!

	for output_key in synthesis_result.output_keys {
		download_url := core.generate_presigned_download_url(core.settings().minio_artifacts_bucket, output_key, core.settings().artifact_url_expiry_seconds) or { '' }
		mut artifact := models.Artifact{}
		artifact.id = vsupport.uuid_v4()
		artifact.task_id = task.id
		stem, ext := vsupport.splitext(output_key)
		artifact.filename = stem.all_after_last('/') + ext
		artifact.bucket = core.settings().minio_artifacts_bucket
		artifact.storage_key = output_key
		artifact.content_type = if output_key.ends_with('.md') { 'text/markdown' } else { 'application/json' }
		artifact.artifact_type = if output_key.ends_with('.md') { 'report' } else { 'manifest' }
		artifact.producer = 'aggregator'
		artifact.is_safe = true
		artifact.presigned_url = download_url
		vsupport.db_add(mut s.db, 'artifacts', models.artifact_cols(), artifact.insert_vals())!
	}

	total_subtasks := count_all_subtasks(mut s.db, task.id)!
	mut known_limitations := []json2.Any{}
	if synthesis_result.output_data.len > 0 {
		known_limitations = vsupport.jarr(synthesis_result.output_data, 'limitations').clone()
	}
	mut final_manifest := vsupport.jmap()
	final_manifest['requirements_met'] = json2.Any(true)
	final_manifest['completed_subtasks'] = json2.Any(completed_subtasks.len)
	final_manifest['total_subtasks'] = json2.Any(total_subtasks)
	final_manifest['synthesis_status'] = json2.Any(synthesis_result.status)
	final_manifest['artifacts'] = json2.Any(vsupport.strings_to_any(synthesis_result.output_keys))
	final_manifest['known_limitations'] = json2.Any(known_limitations)
	final_manifest['confidence'] = json2.Any(synthesis_result.confidence_estimate)

	task.final_output_summary = synthesis_result.summary
	task.final_manifest = final_manifest.clone()
	task.known_limitations = known_limitations

	core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_reviewing)!
	task.status = core.task_status_reviewing
	mut review_event_metadata := vsupport.jmap()
	review_event_metadata['completed_subtasks'] = json2.Any(completed_subtasks.len)
	review_event_metadata['artifacts'] = json2.Any(vsupport.strings_to_any(synthesis_result.output_keys))
	review_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_STATUS_CHANGED'
		actor_type: 'system'
		actor_id: 'aggregator'
		from_status: core.task_status_aggregating
		to_status: core.task_status_reviewing
		reason: 'Aggregation complete; sending for review'
		event_metadata: review_event_metadata
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), review_event.insert_vals())!
	vsupport.db_flush(mut s.db)!
}

fn count_all_subtasks(mut db vsupport.DbSession, task_id vsupport.Uuid) !int {
	rows := vsupport.db_query(mut db, 'SELECT COUNT(*) FROM subtasks WHERE task_id = $1', [task_id.str()])!
	if rows.len == 0 {
		return 0
	}
	return vsupport.row_int(rows[0], 0)
}

fn deduplicate_results(results []json2.Any) []json2.Any {
	mut seen_hashes := map[string]bool{}
	mut deduped := []json2.Any{}
	for r in results {
		obj := vsupport.obj_from_jv(r)
		summary := vsupport.jstr(obj, 'summary')
		mut key := summary
		if key.len > 200 {
			key = key[..200]
		}
		hash_key := vsupport.sha256_text(key)
		if hash_key !in seen_hashes {
			seen_hashes[hash_key] = true
			deduped << r
		}
	}
	return deduped
}
