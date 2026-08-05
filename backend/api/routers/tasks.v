module routers

import vsupport
import core
import models
import schemas
import backend.services.intake
import backend.services.classifier
import backend.services.planner
import backend.services.orchestrator
import backend.services.providers
import backend.services
import json2

pub fn tasks_router() vsupport.Router {
	mut router := vsupport.new_router()
	router.post('/', tasks_create)
	router.get('/', tasks_list)
	router.get('/{task_id}', tasks_get)
	router.get('/{task_id}/progress', tasks_progress)
	router.post('/{task_id}/action', tasks_action)
	router.get('/{task_id}/events', tasks_events)
	return router
}

fn tasks_create(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	core.require_rate_limit(req)!
	mut db := ctx.session()
	core.set_correlation_id(req.header('x-correlation-id'))

	mut formats := []string{}
	raw_formats := req.form['preferred_output_formats'] or { '' }
	if raw_formats != '' {
		parsed := vsupport.decode_json_arr(raw_formats) or { []json2.Any{} }
		if parsed.len > 0 {
			for v in parsed {
				match v {
					string { formats << v }
					else {}
				}
			}
		} else {
			for s in raw_formats.split(',') {
				trimmed := s.trim_space()
				if trimmed != '' {
					formats << trimmed
				}
			}
		}
	}
	mut ctx_map := vsupport.jmap()
	raw_context := req.form['context'] or { '' }
	if raw_context != '' {
		parsed_ctx := vsupport.decode_json(raw_context) or { vsupport.jmap() }
		if parsed_ctx.len > 0 {
			ctx_map = parsed_ctx.clone()
		} else {
			ctx_map['raw'] = json2.Any(raw_context)
		}
	}
	intake_req := schemas.intake_request_from_form(req.form, formats, ctx_map, raw_context) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 422)
	}
	mut intake_svc := intake.new_intake_service(db)
	response := intake_svc.create_task(intake_req, req.files, 'ip:${core.client_ip(req)}') or {
		if err is vsupport.HttpError {
			return vsupport.json_response({'detail': json2.Any(err.detail)}, err.status)
		}
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 400)
	}
	vsupport.db_commit(mut db) or {}
	vsupport.db_close(mut db) or {}

	ctx.background.add(fn [response] () {
		run_task_pipeline(response.task_id.str())
	})
	return vsupport.json_response(schemas.intake_response_to_json(&response), 202)
}

fn tasks_list(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	mut page := vsupport.parse_int(req.query_param('page', '1')) or { 1 }
	mut page_size := vsupport.parse_int(req.query_param('page_size', '20')) or { 20 }
	if page < 1 {
		page = 1
	}
	if page_size < 1 {
		page_size = 20
	}
	if page_size > 100 {
		page_size = 100
	}
	status_filter := req.query_param('status', '')
	mut query := 'SELECT ${models.task_select_cols()} FROM tasks'
	mut params := []string{}
	if status_filter != '' {
		query += ' WHERE status = $1'
		params << status_filter
	}
	query += ' ORDER BY created_at DESC LIMIT $2 OFFSET $3'
	params << '${page_size}'
	params << '${(page - 1) * page_size}'
	rows := vsupport.db_query(mut db, query, params) or { return vsupport.json_response_arr([]json2.Any{}, 200) }
	mut tasks := []json2.Any{}
	for row in rows {
		task := models.task_from_row(row)
		tasks << json2.Any(schemas.task_summary_to_json(&task))
	}
	return vsupport.json_response_arr(tasks, 200)
}

fn tasks_get(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	task_id := vsupport.uuid_parse(req.path_param('task_id')) or {
		return vsupport.json_response({'detail': json2.Any('Task not found.')}, 404)
	}
	task := get_task_or_404(mut db, task_id, false) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 404)
	}
	return vsupport.json_response(schemas.task_detail_to_json(&task), 200)
}

fn tasks_progress(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	task_id := vsupport.uuid_parse(req.path_param('task_id')) or {
		return vsupport.json_response({'detail': json2.Any('Task not found.')}, 404)
	}
	task := get_task_or_404(mut db, task_id, true) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 404)
	}
	subtask_rows := vsupport.db_query(mut db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE task_id = $1 ORDER BY execution_order', [task_id.str()]) or { []vsupport.PgRow{} }
	mut subtasks := []models.Subtask{}
	for row in subtask_rows {
		subtasks << models.subtask_from_row(row)
	}
	mut completed := 0
	mut failed := 0
	mut running := 0
	mut pending := 0
	for s in subtasks {
		match s.status {
			'COMPLETED' { completed++ }
			'FAILED' { failed++ }
			'RUNNING' { running++ }
			'PENDING' { pending++ }
			else {}
		}
	}
	mut total := subtasks.len
	plan := load_task_plan(mut db, task_id)
	if plan.plan_graph.len > 0 {
		total = plan.total_subtasks
	}
	reasoning_rows := vsupport.db_query(mut db, "SELECT ${models.event_select_cols()} FROM task_events WHERE task_id = $1 AND event_type = 'MODEL_REASONING' ORDER BY occurred_at", [task_id.str()]) or { []vsupport.PgRow{} }
	mut reasoning_events := []json2.Any{}
	for row in reasoning_rows {
		event := models.event_from_row(row)
		trace := vsupport.jstr(event.event_metadata, 'reasoning_trace')
		if trace == '' {
			continue
		}
		reasoning_event := schemas.ReasoningTraceEvent{
			id: event.id
			event_type: event.event_type
			actor_type: event.actor_type
			actor_id: event.actor_id
			subtask_id: event.subtask_id
			occurred_at: event.occurred_at
			reasoning_trace: trace
			metadata: event.event_metadata
		}
		reasoning_events << json2.Any(schemas.reasoning_trace_event_to_json(reasoning_event))
	}
	mut subtask_json := []json2.Any{}
	for s in subtasks {
		subtask_json << json2.Any(schemas.subtask_summary_to_json(&s))
	}
	return vsupport.json_response(schemas.task_progress_to_json(task.id, task.status, total, completed, failed, running, pending, subtask_json, reasoning_events, task.estimated_cost_usd, task.actual_cost_usd), 200)
}

fn tasks_action(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	task_id := vsupport.uuid_parse(req.path_param('task_id')) or {
		return vsupport.json_response({'detail': json2.Any('Task not found.')}, 404)
	}
	body := schemas.task_status_update_from_json(vsupport.decode_json(req.body.bytestr()) or { vsupport.jmap() }) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 422)
	}
	mut task := get_task_or_404(mut db, task_id, false) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 404)
	}
	if body.action == 'approve' {
		if task.status != core.task_status_awaiting_approval {
			return vsupport.json_response({'detail': json2.Any("Task is in '${task.status}'; only AWAITING_APPROVAL tasks can be approved.")}, 409)
		}
		core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_queued) or {
			return vsupport.json_response({'detail': json2.Any(err.msg())}, 409)
		}
		task.status = core.task_status_queued
		task.approved_at = core.now_utc()
		approval_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			event_type: 'APPROVAL_GRANTED'
			actor_type: 'user'
			actor_id: 'user'
			from_status: core.task_status_awaiting_approval
			to_status: core.task_status_queued
			reason: body.reason or { 'User approved' }
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut db, 'task_events', models.event_cols(), approval_event.insert_vals())!
		vsupport.db_flush(mut db)!
		vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str())!
		vsupport.db_commit(mut db) or {}
		ctx.background.add(fn [task_id] () {
			resume_task_execution(task_id.str())
		})
	} else if body.action == 'cancel' {
		mut orch := orchestrator.new_orchestrator_service(db)
		orch.cancel_task(mut task, body.reason or { 'Cancelled by user' }) or {
			return vsupport.json_response({'detail': json2.Any(err.msg())}, 400)
		}
		vsupport.db_flush(mut db) or {}
		vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str())!
		vsupport.db_commit(mut db) or {}
	} else {
		return vsupport.json_response({'detail': json2.Any("Unknown action: '${body.action}'. Valid: approve, cancel.")}, 400)
	}
	return vsupport.json_response(schemas.task_detail_to_json(&task), 200)
}

fn tasks_events(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	task_id := vsupport.uuid_parse(req.path_param('task_id')) or {
		return vsupport.json_response({'detail': json2.Any('Task not found.')}, 404)
	}
	mut limit := vsupport.parse_int(req.query_param('limit', '100')) or { 100 }
	if limit < 1 {
		limit = 100
	}
	if limit > 500 {
		limit = 500
	}
	get_task_or_404(mut db, task_id, false) or {
		return vsupport.json_response({'detail': json2.Any(err.msg())}, 404)
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.event_select_cols()} FROM task_events WHERE task_id = $1 ORDER BY occurred_at LIMIT $2', [task_id.str(), '${limit}']) or { []vsupport.PgRow{} }
	mut events := []json2.Any{}
	for row in rows {
		event := models.event_from_row(row)
		mut entry := vsupport.jmap()
		entry['id'] = json2.Any(event.id.str())
		entry['event_type'] = json2.Any(event.event_type)
		entry['actor_type'] = json2.Any(event.actor_type)
		if v := event.actor_id {
			entry['actor_id'] = json2.Any(v)
		}
		if v := event.from_status {
			entry['from_status'] = json2.Any(v)
		}
		if v := event.to_status {
			entry['to_status'] = json2.Any(v)
		}
		if v := event.reason {
			entry['reason'] = json2.Any(v)
		}
		entry['occurred_at'] = json2.Any(vsupport.isoformat(event.occurred_at))
		if event.event_metadata.len > 0 {
			entry['metadata'] = json2.Any(event.event_metadata)
		}
		events << json2.Any(entry)
	}
	return vsupport.json_response_arr(events, 200)
}

pub fn get_task_or_404(mut db vsupport.DbSession, task_id vsupport.Uuid, include_plan bool) !models.Task {
	rows := vsupport.db_query(mut db, 'SELECT ${models.task_select_cols()} FROM tasks WHERE id = $1', [task_id.str()])!
	if rows.len == 0 {
		return vsupport.http_error(404, 'Task not found.')
	}
	return models.task_from_row(rows[0])
}

pub fn load_task_plan(mut db vsupport.DbSession, task_id vsupport.Uuid) models.TaskPlan {
	rows := vsupport.db_query(mut db, 'SELECT ${models.plan_select_cols()} FROM task_plans WHERE task_id = $1', [task_id.str()]) or { return models.TaskPlan{} }
	if rows.len == 0 {
		return models.TaskPlan{}
	}
	return models.plan_from_row(rows[0])
}

pub fn run_task_pipeline(task_id string) {
	mut db := core.get_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	vsupport.uuid_parse(task_id) or { return }
	rows := vsupport.db_query(mut db, 'SELECT ${models.task_select_cols()} FROM tasks WHERE id = $1', [task_id]) or { return }
	if rows.len == 0 {
		return
	}
	mut task := models.task_from_row(rows[0])
	mut classifier_svc := classifier.new_classifier_service(db)
	classification := classifier_svc.classify(mut task) or {
		fail_pipeline(mut db, mut task, err.msg())
		return
	}
	vsupport.db_commit(mut db) or {}

	if classification.is_direct_response() {
		req := schemas.ChatCompletionRequest{
			messages: [
				schemas.ChatMessage{role: 'system', content: json2.Any('You are a helpful assistant.')}
				schemas.ChatMessage{role: 'user', content: json2.Any(task.title + (if d := task.description { '\n\n${d}' } else { '' }))}
			]
		}
		resp := providers.routed_chat_completion(req, none) or {
			fail_pipeline(mut db, mut task, err.msg())
			return
		}
		task.final_output_summary = resp.content
		task.actual_cost_usd = (task.actual_cost_usd or { 0.0 }) + (resp.usage.cost_usd or { 0.0 })
		task.total_tokens_used = (task.total_tokens_used or { 0 }) + resp.usage.total_tokens
		mut metadata := vsupport.jmap()
		metadata['provider'] = json2.Any(resp.provider_choice.provider)
		metadata['model'] = json2.Any(resp.provider_choice.model)
		metadata['tokens_used'] = json2.Any(resp.usage.total_tokens)
		services.persist_reasoning_trace(mut db, task.id, resp.reasoning_trace, 'answer_generation', task.correlation_id, none, metadata) or {}
		statuses := [core.task_status_queued, core.task_status_running, core.task_status_aggregating, core.task_status_reviewing, core.task_status_completed]
		reasons := ['A kérés egyetlen modellválasszal teljesíthető', 'A válasz előállítása elindult', 'A válasz elkészült', 'A válasz ellenőrzésre kész', 'A válasz átadva']
		for i in 0 .. statuses.len {
			next_status := statuses[i]
			prev := core.task_status_from_value(task.status) or { break }
			core.validate_task_transition(prev, next_status) or { break }
			task.status = next_status
			if next_status == core.task_status_completed {
				task.completed_at = core.now_utc()
			}
			transition_event := models.TaskEvent{
				id: vsupport.uuid_v4()
				task_id: task.id
				event_type: 'TASK_STATUS_CHANGED'
				actor_type: 'system'
				actor_id: 'pipeline'
				from_status: prev
				to_status: next_status
				reason: reasons[i]
				occurred_at: core.now_utc()
			}
			vsupport.db_add(mut db, 'task_events', models.event_cols(), transition_event.insert_vals()) or {}
		}
		vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str()) or {}
		vsupport.db_commit(mut db) or {}
		return
	}

	mut planner_svc := planner.new_planner_service(db)
	planner_svc.plan(mut task, classification) or {
		fail_pipeline(mut db, mut task, err.msg())
		return
	}
	vsupport.db_commit(mut db) or {}

	if classification.requires_approval || task.requires_approval {
		core.validate_task_transition(core.task_status_from_value(task.status) or { fail_pipeline(mut db, mut task, err.msg()); return }, core.task_status_awaiting_approval) or {
			fail_pipeline(mut db, mut task, err.msg())
			return
		}
		task.status = core.task_status_awaiting_approval
		approval_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			event_type: 'TASK_STATUS_CHANGED'
			actor_type: 'system'
			from_status: core.task_status_planning
			to_status: core.task_status_awaiting_approval
			reason: task.approval_reason or { 'Approval required before execution' }
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut db, 'task_events', models.event_cols(), approval_event.insert_vals()) or {}
		vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str()) or {}
		vsupport.db_commit(mut db) or {}
		return
	}

	core.validate_task_transition(core.task_status_from_value(task.status) or { fail_pipeline(mut db, mut task, err.msg()); return }, core.task_status_queued) or {
		fail_pipeline(mut db, mut task, err.msg())
		return
	}
	task.status = core.task_status_queued
	task.queued_at = core.now_utc()
	vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str()) or {}
	vsupport.db_commit(mut db) or {}

	mut orch := orchestrator.new_orchestrator_service(db)
	orch.schedule_task(mut task) or {
		fail_pipeline(mut db, mut task, err.msg())
		return
	}
	vsupport.db_commit(mut db) or {}
	dispatch_pending_subtasks(task.id.str())
}

fn dispatch_pending_subtasks(task_id string) {
	mut db := core.get_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.subtask_select_cols()} FROM subtasks WHERE task_id = $1 AND status = $2', [task_id, core.subtask_status_queued]) or { return }
	for row in rows {
		subtask := models.subtask_from_row(row)
		go orchestrator.run_subtask_default(subtask.id.str(), task_id)
	}
}

pub fn resume_task_execution(task_id string) {
	mut db := core.get_db() or { return }
	defer {
		vsupport.db_close(mut db) or {}
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.task_select_cols()} FROM tasks WHERE id = $1', [task_id]) or { return }
	if rows.len == 0 {
		return
	}
	mut task := models.task_from_row(rows[0])
	mut orch := orchestrator.new_orchestrator_service(db)
	orch.schedule_task(mut task) or { return }
	vsupport.db_commit(mut db) or {}
	dispatch_pending_subtasks(task_id)
}

fn fail_pipeline(mut db vsupport.DbSession, mut task models.Task, message string) {
	core.get_logger('tasks').error('Task pipeline failed', 'task_id', task.id.str(), 'error', message)
	task.status = core.task_status_failed
	task.error_code = 'PIPELINE_ERROR'
	task.error_message = message
	task.failed_at = core.now_utc()
	vsupport.db_update(mut db, 'tasks', models.task_cols(), task.update_vals(), 'id', task.id.str()) or {}
	vsupport.db_commit(mut db) or {}
}
