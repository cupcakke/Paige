module orchestrator

import vsupport
import core
import models
import schemas
import backend.services
import backend.services.workers
import backend.services.validation
import backend.services.aggregator
import json2

pub fn execute_subtask(subtask_id string, task_id string) !map[string]json2.Any {
	mut db := core.get_db()!
	defer {
		vsupport.db_close(mut db) or {}
	}

	subtask_rows := vsupport.db_query(mut db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE id = $1', [subtask_id])!
	if subtask_rows.len == 0 {
		return error('subtask not found: ${subtask_id}')
	}
	mut subtask := models.subtask_from_row(subtask_rows[0])

	task_rows := vsupport.db_query(mut db, 'SELECT ${models.task_select_cols()} FROM tasks WHERE id = $1', [task_id])!
	if task_rows.len == 0 {
		return error('task not found: ${task_id}')
	}
	mut task := models.task_from_row(task_rows[0])

	core.validate_subtask_transition(core.subtask_status_from_value(subtask.status)!, core.subtask_status_running)!
	subtask.status = core.subtask_status_running
	subtask.started_at = core.now_utc()
	running_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		subtask_id: subtask.id
		event_type: 'SUBTASK_STATUS_CHANGED'
		actor_type: 'orchestrator'
		actor_id: 'celery_worker'
		from_status: core.subtask_status_queued
		to_status: core.subtask_status_running
		correlation_id: subtask.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut db, 'task_events', models.event_cols(), running_event.insert_vals())!
	vsupport.db_update(mut db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!
	vsupport.db_commit(mut db)!

	worker_input := schemas.WorkerInput{
		subtask_id: subtask.id
		task_id: task.id
		capability_class: subtask.capability_class
		objective: subtask.objective
		inputs: subtask.inputs
		acceptance_criteria: subtask.acceptance_criteria
		max_retries: subtask.max_retries
		max_time_budget_seconds: subtask.max_time_budget_seconds
		max_cost_budget_usd: subtask.max_cost_budget_usd
		risk_level: subtask.risk_level
		worker_config: subtask.worker_config
		correlation_id: subtask.correlation_id
	}

	mut budget_error := ''
	check_budget(task.id.str(), task.max_cost_usd or { 5.0 }, 10000000) or {
		budget_error = err.msg()
	}
	if budget_error != '' {
		subtask.status = core.subtask_status_failed
		subtask.error_code = 'BUDGET_EXCEEDED'
		subtask.error_message = budget_error
		subtask.failed_at = core.now_utc()
		budget_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			subtask_id: subtask.id
			event_type: 'BUDGET_EXCEEDED'
			actor_type: 'orchestrator'
			from_status: core.subtask_status_running
			to_status: core.subtask_status_failed
			reason: budget_error
			correlation_id: subtask.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut db, 'task_events', models.event_cols(), budget_event.insert_vals())!
		vsupport.db_update(mut db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!
		vsupport.db_commit(mut db)!
		return {
			'status': json2.Any('failed')
			'reason': json2.Any('budget_exceeded')
		}
	}

	mut worker := workers.BaseWorker{}
	result := worker.execute(worker_input, get_worker_fn(subtask.capability_class))!

	for tool_call in result.tool_call_records {
		trace := tool_call.reasoning_trace
		mut metadata := vsupport.jmap()
		metadata['tool_name'] = json2.Any(tool_call.tool_name)
		if v := tool_call.tokens_used {
			metadata['tokens_used'] = json2.Any(v)
		}
		if v := tool_call.elapsed_ms {
			metadata['elapsed_ms'] = json2.Any(v)
		}
		services.persist_reasoning_trace(mut db, task.id, trace, tool_call.tool_name, subtask.correlation_id, subtask.id, metadata) or {}
	}

	if ru := result.resource_usage {
		if cost := ru.cost_usd {
			record_usage(task.id.str(), cost, ru.tokens_total or { 0 }, 86400) or {}
		}
		task.actual_cost_usd = (task.actual_cost_usd or { 0.0 }) + (ru.cost_usd or { 0.0 })
		task.total_tokens_used = (task.total_tokens_used or { 0 }) + (ru.tokens_total or { 0 })
	}

	mut validation_engine := validation.new_validation_engine(db)
	validation_report := validation_engine.validate_subtask_result(mut subtask, result, task.task_category)!

	if validation_report.overall_passed {
		subtask.status = core.subtask_status_completed
		subtask.completed_at = core.now_utc()
		if result.output_keys.len > 0 {
			subtask.result_key = result.output_keys[0]
		}
		passed_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			subtask_id: subtask.id
			event_type: 'SUBTASK_STATUS_CHANGED'
			actor_type: 'orchestrator'
			from_status: core.subtask_status_validating
			to_status: core.subtask_status_completed
			reason: 'Validation passed'
			correlation_id: subtask.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut db, 'task_events', models.event_cols(), passed_event.insert_vals())!
	} else {
		if validation_report.requires_user_escalation {
			subtask.status = core.subtask_status_failed
			subtask.error_code = 'VALIDATION_ESCALATED'
			subtask.error_message = validation_report.escalation_reason
			subtask.failed_at = core.now_utc()
		} else {
			subtask.status = core.subtask_status_repairing
			subtask.retry_count++
			subtask.error_message = validation_report.repair_recommendation
		}
		failed_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			subtask_id: subtask.id
			event_type: 'SUBTASK_STATUS_CHANGED'
			actor_type: 'orchestrator'
			from_status: core.subtask_status_validating
			to_status: subtask.status
			reason: validation_report.repair_recommendation or { 'Validation failed' }
			correlation_id: subtask.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut db, 'task_events', models.event_cols(), failed_event.insert_vals())!
	}
	vsupport.db_update(mut db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!
	vsupport.db_commit(mut db)!

	if core.settings().redis_enabled() {
		mut progress := vsupport.jmap()
		progress['event'] = json2.Any('subtask_update')
		progress['subtask_id'] = json2.Any(subtask_id)
		progress['status'] = json2.Any(subtask.status)
		progress['label'] = json2.Any(subtask.label)
		if v := result.elapsed_seconds {
			progress['elapsed_seconds'] = json2.Any(v)
		}
		progress['confidence'] = json2.Any(result.confidence_estimate)
		core.publish('task:${task_id}:progress', json2.Any(progress)) or {}
	}

	mut orchestrator := new_orchestrator_service(db)
	orchestrator.advance_task(mut task)!
	vsupport.db_commit(mut db)!

	if task.status == core.task_status_aggregating {
		mut aggregator_svc := aggregator.new_aggregator_service(db)
		aggregator_svc.aggregate(mut task) or {
			task.status = core.task_status_failed
			task.error_code = 'AGGREGATION_ERROR'
			task.error_message = err.msg()
			task.failed_at = core.now_utc()
			vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str())!
			vsupport.db_commit(mut db)!
			return {
				'status':          json2.Any(subtask.status)
				'validation_passed': json2.Any(validation_report.overall_passed)
				'confidence':      json2.Any(result.confidence_estimate)
			}
		}
		vsupport.db_commit(mut db)!
	}

	return {
		'status':             json2.Any(subtask.status)
		'validation_passed':  json2.Any(validation_report.overall_passed)
		'confidence':         json2.Any(result.confidence_estimate)
	}
}

fn get_worker_fn(capability_class string) fn (mut w workers.BaseWorker, input schemas.WorkerInput) !schemas.WorkerResult {
	return match capability_class {
		'research' { workers.research_worker_run }
		'document_extraction' { workers.document_worker_run }
		'browser_automation' { workers.browser_worker_run }
		'data_analysis' { workers.data_analysis_worker_run }
		'code_generation' { workers.code_generation_worker_run }
		'code_execution' { workers.code_execution_worker_run }
		'multimodal_analysis' { workers.multimodal_worker_run }
		'verification' { workers.verification_worker_run }
		'synthesis' { workers.synthesis_worker_run }
		else { workers.synthesis_worker_run }
	}
}

pub fn run_subtask_default(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_research(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_code_exec(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_browser(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_multimodal(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_verification(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}

pub fn run_subtask_synthesis(subtask_id string, task_id string) !map[string]json2.Any {
	return execute_subtask(subtask_id, task_id)
}
