module reviewer

import vsupport
import core
import models
import schemas
import backend.services
import backend.services.providers
import json2

const review_system_prompt = "You are a strict quality-assurance reviewer for an autonomous AI system.\n\nYour task is to compare the original user requirements against the produced final output\nand determine whether all requirements have been met.\n\nBe thorough and conservative: any ambiguity in requirement coverage should be flagged.\n\nReturn JSON:\n{\n  \"passed\": bool,\n  \"missing_requirements\": [\"...\"],\n  \"unsupported_claims\": [\"...\"],\n  \"incomplete_artifacts\": [\"...\"],\n  \"unmet_acceptance_criteria\": [\"...\"],\n  \"policy_violations\": [\"...\"],\n  \"unresolved_validation_failures\": [\"...\"],\n  \"corrective_subtasks\": [\n    {\n      \"label\": str,\n      \"capability_class\": str,\n      \"objective\": str,\n      \"acceptance_criterion\": str\n    }\n  ],\n  \"review_summary\": str,\n  \"confidence\": 0.0-1.0\n}"

pub struct ReviewerService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_reviewer_service(db &vsupport.DbSession) &ReviewerService {
	return &ReviewerService{db: db}
}

pub fn (mut s ReviewerService) review(mut task models.Task) !schemas.ReviewResult {
	mut requirements_text := 'Original title: ${task.title}\nDescription: ${task.description or { '(none)' }}\nPreferred output formats: ${task.preferred_output_formats}\n'

	plan := load_plan(mut s.db, task.id) or { models.TaskPlan{} }
	if plan.plan_graph.len > 0 {
		mut acceptance_criteria := []json2.Any{}
		for item in vsupport.jarr(plan.plan_graph, 'subtasks') {
			obj := vsupport.obj_from_jv(item)
			criteria := vsupport.jarr(obj, 'acceptance_criteria')
			for c in criteria {
				acceptance_criteria << c
			}
		}
		requirements_text += '\nAcceptance criteria:\n'
		for i, c in acceptance_criteria {
			mut text := ''
			match c {
				string { text = c }
				else { text = vsupport.json_to_string(c) }
			}
			requirements_text += '  ${i + 1}. ${text}\n'
		}
	}

	output_text := vsupport.encode_pretty(task.final_manifest)
	summary_text := task.final_output_summary or { '(no summary)' }

	request := schemas.ChatCompletionRequest{
		messages: [
			schemas.ChatMessage{role: 'system', content: json2.Any(review_system_prompt)}
			schemas.ChatMessage{role: 'user', content: json2.Any('USER REQUIREMENTS:\n${requirements_text}\n\nFINAL OUTPUT SUMMARY:\n${summary_text}\n\nFINAL MANIFEST:\n${output_text[..vsupport.min_int(output_text.len, 4000)]}\n\nPerform a thorough review.')}
		]
		response_format: {'type': json2.Any('json_object')}
		reasoning_effort: 'max'
		reasoning_history: 'preserved'
	}

	response := providers.routed_chat_completion(request, none)!

	trace := response.reasoning_trace
	mut metadata := vsupport.jmap()
	metadata['provider'] = json2.Any(response.provider_choice.provider)
	metadata['model'] = json2.Any(response.provider_choice.model)
	metadata['tokens_used'] = json2.Any(response.usage.total_tokens)
	services.persist_reasoning_trace(mut s.db, task.id, trace, 'reviewer', task.correlation_id, none, metadata) or {}

	task.total_tokens_used = (task.total_tokens_used or { 0 }) + response.usage.total_tokens
	task.actual_cost_usd = (task.actual_cost_usd or { 0.0 }) + (response.usage.cost_usd or { 0.0 })

	mut fallback_review := vsupport.jmap()
	fallback_review['passed'] = json2.Any(false)
	fallback_review['review_summary'] = json2.Any(response.content[..vsupport.min_int(response.content.len, 500)])
	fallback_review['confidence'] = json2.Any(0.3)
	mut missing_fallback := []json2.Any{}
	missing_fallback << json2.Any('Review LLM returned non-JSON.')
	fallback_review['missing_requirements'] = json2.Any(missing_fallback)
	fallback_review['unsupported_claims'] = json2.Any([]json2.Any{})
	fallback_review['incomplete_artifacts'] = json2.Any([]json2.Any{})
	fallback_review['unmet_acceptance_criteria'] = json2.Any([]json2.Any{})
	fallback_review['policy_violations'] = json2.Any([]json2.Any{})
	fallback_review['unresolved_validation_failures'] = json2.Any([]json2.Any{})
	fallback_review['corrective_subtasks'] = json2.Any([]json2.Any{})
	raw := vsupport.decode_json(response.content) or { fallback_review.clone() }
	review := schemas.review_result_from_json(task.id, raw)!

	if review.passed {
		core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_completed)!
		task.status = core.task_status_completed
		task.completed_at = core.now_utc()
		mut passed_metadata := vsupport.jmap()
		passed_metadata['confidence'] = json2.Any(review.confidence)
		passed_metadata['review_summary'] = json2.Any(review.review_summary[..vsupport.min_int(review.review_summary.len, 200)])
		passed_event := models.TaskEvent{
			id: vsupport.uuid_v4()
			task_id: task.id
			event_type: 'TASK_STATUS_CHANGED'
			actor_type: 'system'
			actor_id: 'reviewer'
			from_status: core.task_status_reviewing
			to_status: core.task_status_completed
			reason: 'Independent review passed'
			event_metadata: passed_metadata
			correlation_id: task.correlation_id
			occurred_at: core.now_utc()
		}
		vsupport.db_add(mut s.db, 'task_events', models.event_cols(), passed_event.insert_vals())!
	} else {
		if task.repair_count >= (task.max_repair_attempts or { core.settings().default_max_repair_attempts }) {
			task.status = core.task_status_failed
			task.failed_at = core.now_utc()
			task.error_code = 'REVIEW_FAILED_REPAIR_BUDGET_EXHAUSTED'
			task.error_message = review.review_summary
			mut known_limitations := task.known_limitations.clone()
			for m in review.missing_requirements {
				known_limitations << json2.Any(m)
			}
			for m in review.unmet_acceptance_criteria {
				known_limitations << json2.Any(m)
			}
			task.known_limitations = known_limitations
			mut failed_metadata := vsupport.jmap()
			failed_metadata['review_summary'] = json2.Any(review.review_summary[..vsupport.min_int(review.review_summary.len, 200)])
			failed_event := models.TaskEvent{
				id: vsupport.uuid_v4()
				task_id: task.id
				event_type: 'TASK_STATUS_CHANGED'
				actor_type: 'system'
				actor_id: 'reviewer'
				from_status: core.task_status_reviewing
				to_status: core.task_status_failed
				reason: 'Review failed and repair budget exhausted'
				event_metadata: failed_metadata
				correlation_id: task.correlation_id
				occurred_at: core.now_utc()
			}
			vsupport.db_add(mut s.db, 'task_events', models.event_cols(), failed_event.insert_vals())!
		} else {
			core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_repairing)!
			task.status = core.task_status_repairing
			task.repair_count++
			mut repair_metadata := vsupport.jmap()
			repair_metadata['corrective_subtasks'] = json2.Any(review.corrective_subtasks.len)
			mut missing_short := []json2.Any{}
			for m in review.missing_requirements[..vsupport.min_int(review.missing_requirements.len, 5)] {
				missing_short << json2.Any(m)
			}
			repair_metadata['missing_requirements'] = json2.Any(missing_short)
			repair_event := models.TaskEvent{
				id: vsupport.uuid_v4()
				task_id: task.id
				event_type: 'TASK_STATUS_CHANGED'
				actor_type: 'system'
				actor_id: 'reviewer'
				from_status: core.task_status_reviewing
				to_status: core.task_status_repairing
				reason: 'Review failed: ${review.missing_requirements[..vsupport.min_int(review.missing_requirements.len, 3)].join(', ')}'
				event_metadata: repair_metadata
				correlation_id: task.correlation_id
				occurred_at: core.now_utc()
			}
			vsupport.db_add(mut s.db, 'task_events', models.event_cols(), repair_event.insert_vals())!
		}
	}
	vsupport.db_flush(mut s.db)!

	if core.settings().redis_enabled() {
		mut payload := vsupport.jmap()
		payload['event'] = json2.Any('review_complete')
		payload['task_id'] = json2.Any(task.id.str())
		payload['status'] = json2.Any(task.status)
		payload['review_passed'] = json2.Any(review.passed)
		payload['confidence'] = json2.Any(review.confidence)
		payload['summary'] = json2.Any(review.review_summary[..vsupport.min_int(review.review_summary.len, 300)])
		core.publish('task:${task.id}:progress', json2.Any(payload)) or {}
	}
	return review
}

fn load_plan(mut db vsupport.DbSession, task_id vsupport.Uuid) !models.TaskPlan {
	rows := vsupport.db_query(mut db, 'SELECT ${models.plan_select_cols()} FROM task_plans WHERE task_id = $1', [task_id.str()])!
	if rows.len == 0 {
		return models.TaskPlan{}
	}
	return models.plan_from_row(rows[0])
}
