module orchestrator

import vsupport
import core
import models
import json2

const capability_queue = {
	'research':            'research'
	'document_extraction': 'default'
	'browser_automation':  'browser'
	'data_analysis':       'default'
	'code_generation':     'default'
	'code_execution':      'code_exec'
	'multimodal_analysis': 'multimodal'
	'verification':        'verification'
	'synthesis':           'synthesis'
}

const capability_task_name = {
	'research':            'services.orchestrator.tasks.run_subtask_research'
	'document_extraction': 'services.orchestrator.tasks.run_subtask_default'
	'browser_automation':  'services.orchestrator.tasks.run_subtask_browser'
	'data_analysis':       'services.orchestrator.tasks.run_subtask_default'
	'code_generation':     'services.orchestrator.tasks.run_subtask_default'
	'code_execution':      'services.orchestrator.tasks.run_subtask_code_exec'
	'multimodal_analysis': 'services.orchestrator.tasks.run_subtask_multimodal'
	'verification':        'services.orchestrator.tasks.run_subtask_verification'
	'synthesis':           'services.orchestrator.tasks.run_subtask_synthesis'
}

pub struct OrchestratorService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_orchestrator_service(db &vsupport.DbSession) &OrchestratorService {
	return &OrchestratorService{db: db}
}

fn load_subtasks(mut db vsupport.DbSession, task_id vsupport.Uuid) ![]models.Subtask {
	rows := vsupport.db_query(mut db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE task_id = $1 ORDER BY execution_order', [task_id.str()])!
	mut subtasks := []models.Subtask{}
	for row in rows {
		subtasks << models.subtask_from_row(row)
	}
	return subtasks
}

pub fn (mut s OrchestratorService) schedule_task(mut task models.Task) ! {
	core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_running)!
	task.status = core.task_status_running
	task.started_at = core.now_utc()
	schedule_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_STATUS_CHANGED'
		actor_type: 'orchestrator'
		from_status: core.task_status_queued
		to_status: core.task_status_running
		reason: 'Execution started by orchestrator'
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), schedule_event.insert_vals())!
	vsupport.db_flush(mut s.db)!
	s.dispatch_ready_subtasks(mut task)!
}

pub fn (mut s OrchestratorService) advance_task(mut task models.Task) ! {
	s.dispatch_ready_subtasks(mut task)!
	s.check_task_completion(mut task)!
}

pub fn (mut s OrchestratorService) dispatch_ready_subtasks(mut task models.Task) ! {
	mut all_subtasks := load_subtasks(mut s.db, task.id)!

	mut completed_ids := map[string]bool{}
	for st in all_subtasks {
		if st.status == core.subtask_status_completed {
			completed_ids[st.id.str()] = true
		}
	}
	mut active_count := 0
	for st in all_subtasks {
		if st.status == core.subtask_status_queued || st.status == core.subtask_status_running {
			active_count++
		}
	}
	max_concurrent := vsupport.min_int(core.settings().orchestrator_task_concurrency, core.settings().orchestrator_tenant_concurrency)

	for mut subtask in all_subtasks {
		if subtask.status != core.subtask_status_pending {
			continue
		}
		if active_count >= max_concurrent {
			break
		}
		mut deps_satisfied := true
		for dep in subtask.dependency_ids {
			if dep !in completed_ids {
				deps_satisfied = false
				break
			}
		}
		if !deps_satisfied {
			continue
		}
		check_budget(task.id.str(), task.max_cost_usd or { core.settings().default_max_cost_usd }, 10000000) or {
			subtask.status = core.subtask_status_failed
			subtask.error_code = 'BUDGET_EXCEEDED'
			subtask.error_message = err.msg()
			subtask.failed_at = core.now_utc()
			vsupport.db_update(mut s.db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!
			continue
		}
		celery_task_name := capability_task_name[subtask.capability_class] or { 'services.orchestrator.tasks.run_subtask_default' }
		queue := capability_queue[subtask.capability_class] or { 'default' }
		celery_task_id := send_task(celery_task_name, [subtask.id.str(), task.id.str()], queue)!

		subtask.status = core.subtask_status_queued
		subtask.queued_at = core.now_utc()
		subtask.celery_task_id = celery_task_id
		subtask.worker_type = subtask.capability_class
		vsupport.db_update(mut s.db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!

		mut dispatch_metadata := vsupport.jmap()
		dispatch_metadata['celery_task_id'] = json2.Any(celery_task_id)
		dispatch_metadata['queue'] = json2.Any(queue)
		dispatch_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			subtask_id: subtask.id
			event_type: 'SUBTASK_STATUS_CHANGED'
			actor_type: 'orchestrator'
			from_status: core.subtask_status_pending
			to_status: core.subtask_status_queued
			reason: 'Dispatched to ${queue} queue'
			event_metadata: dispatch_metadata
			correlation_id: subtask.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut s.db, 'task_events', models.event_cols(), dispatch_event.insert_vals())!
		active_count++
	}
	vsupport.db_flush(mut s.db)!
}

pub fn (mut s OrchestratorService) check_task_completion(mut task models.Task) ! {
	mut all_subtasks := load_subtasks(mut s.db, task.id)!
	terminal_statuses := [core.subtask_status_completed, core.subtask_status_failed, core.subtask_status_cancelled, core.subtask_status_skipped]
	mut non_terminal := 0
	mut completed := 0
	for st in all_subtasks {
		if st.status !in terminal_statuses {
			non_terminal++
		}
		if st.status == core.subtask_status_completed {
			completed++
		}
	}
	if non_terminal > 0 {
		return
	}
	if task.status == core.task_status_running {
		core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_aggregating)!
		task.status = core.task_status_aggregating
		completion_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			event_type: 'TASK_STATUS_CHANGED'
			actor_type: 'orchestrator'
			from_status: core.task_status_running
			to_status: core.task_status_aggregating
			reason: 'All subtasks terminal. Completed: ${completed}/${all_subtasks.len}'
			correlation_id: task.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut s.db, 'task_events', models.event_cols(), completion_event.insert_vals())!
		vsupport.db_flush(mut s.db)!
	}
}

pub fn (mut s OrchestratorService) cancel_task(mut task models.Task, reason string) ! {
	if task.status == core.task_status_completed || task.status == core.task_status_cancelled || task.status == core.task_status_failed {
		return
	}
	rows := vsupport.db_query(mut s.db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE task_id = $1 AND status IN ($2, $3)', [task.id.str(), core.subtask_status_queued, core.subtask_status_running])!
	mut active_subtasks := []models.Subtask{}
	for row in rows {
		active_subtasks << models.subtask_from_row(row)
	}
	for mut subtask in active_subtasks {
		if cid := subtask.celery_task_id {
			revoke(cid) or {}
		}
		subtask.status = core.subtask_status_cancelled
		vsupport.db_update(mut s.db, 'subtasks', models.subtask_cols(), subtask.update_vals(), 'id', subtask.id.str())!
	}
	prev_status := task.status
	task.status = core.task_status_cancelled
	cancel_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_STATUS_CHANGED'
		actor_type: 'user'
		from_status: prev_status
		to_status: core.task_status_cancelled
		reason: reason
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), cancel_event.insert_vals())!
	vsupport.db_flush(mut s.db)!
}
