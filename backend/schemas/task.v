module schemas

import vsupport
import models
import json2
import time

pub struct TaskStatusUpdate {
pub:
	action string
	reason ?string
}

pub fn task_status_update_from_json(m map[string]json2.Any) !TaskStatusUpdate {
	action := vsupport.jstr(m, 'action')
	vsupport.validate_pattern(action, '^(approve|cancel)$', 'action')!
	reason_raw := vsupport.jstr(m, 'reason')
	mut reason := ?string(none)
	if reason_raw != '' {
		if reason_raw.len > 1000 {
			return vsupport.validation_error('reason must be at most 1000 characters long')
		}
		reason = reason_raw
	}
	return TaskStatusUpdate{
		action: action
		reason: reason
	}
}

pub fn task_summary_to_json(t &models.Task) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['id'] = json2.Any(t.id.str())
	out['short_id'] = json2.Any(t.short_id)
	out['title'] = json2.Any(t.title)
	out['status'] = json2.Any(t.status)
	if v := t.task_category {
		out['task_category'] = json2.Any(v)
	}
	if v := t.risk_level {
		out['risk_level'] = json2.Any(v)
	}
	out['created_at'] = json2.Any(vsupport.isoformat(t.created_at))
	out['updated_at'] = json2.Any(vsupport.isoformat(t.updated_at))
	if v := t.started_at {
		out['started_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.completed_at {
		out['completed_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.actual_cost_usd {
		out['actual_cost_usd'] = json2.Any(v)
	}
	if v := t.total_tokens_used {
		out['total_tokens_used'] = json2.Any(v)
	}
	out['requires_approval'] = json2.Any(t.requires_approval)
	return out
}

pub fn task_detail_to_json(t &models.Task) map[string]json2.Any {
	mut out := task_summary_to_json(t)
	if v := t.description {
		out['description'] = json2.Any(v)
	}
	if v := t.confidence_score {
		out['confidence_score'] = json2.Any(v)
	}
	if v := t.risk_level {
		out['risk_level'] = json2.Any(v)
	}
	if t.required_capabilities.len > 0 {
		out['required_capabilities'] = json2.Any(vsupport.strings_to_any(t.required_capabilities))
	}
	if v := t.estimated_cost_usd {
		out['estimated_cost_usd'] = json2.Any(v)
	}
	if v := t.estimated_latency_seconds {
		out['estimated_latency_seconds'] = json2.Any(v)
	}
	if v := t.execution_tier {
		out['execution_tier'] = json2.Any(v)
	}
	if t.preferred_output_formats.len > 0 {
		out['preferred_output_formats'] = json2.Any(vsupport.strings_to_any(t.preferred_output_formats))
	}
	if v := t.max_cost_usd {
		out['max_cost_usd'] = json2.Any(v)
	}
	if v := t.max_latency_seconds {
		out['max_latency_seconds'] = json2.Any(v)
	}
	if v := t.max_retries {
		out['max_retries'] = json2.Any(v)
	}
	out['requires_approval'] = json2.Any(t.requires_approval)
	if v := t.approval_reason {
		out['approval_reason'] = json2.Any(v)
	}
	if v := t.approved_at {
		out['approved_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.actual_cost_usd {
		out['actual_cost_usd'] = json2.Any(v)
	}
	if v := t.total_tokens_used {
		out['total_tokens_used'] = json2.Any(v)
	}
	if v := t.final_output_summary {
		out['final_output_summary'] = json2.Any(v)
	}
	if t.final_manifest.len > 0 {
		out['final_manifest'] = json2.Any(t.final_manifest)
	}
	if t.known_limitations.len > 0 {
		out['known_limitations'] = json2.Any(t.known_limitations)
	}
	out['retry_count'] = json2.Any(t.retry_count)
	out['repair_count'] = json2.Any(t.repair_count)
	if v := t.error_code {
		out['error_code'] = json2.Any(v)
	}
	if v := t.error_message {
		out['error_message'] = json2.Any(v)
	}
	if v := t.correlation_id {
		out['correlation_id'] = json2.Any(v)
	}
	out['created_at'] = json2.Any(vsupport.isoformat(t.created_at))
	out['updated_at'] = json2.Any(vsupport.isoformat(t.updated_at))
	if v := t.queued_at {
		out['queued_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.started_at {
		out['started_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.completed_at {
		out['completed_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := t.failed_at {
		out['failed_at'] = json2.Any(vsupport.isoformat(v))
	}
	return out
}

pub fn subtask_summary_to_json(s &models.Subtask) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['id'] = json2.Any(s.id.str())
	out['label'] = json2.Any(s.label)
	out['capability_class'] = json2.Any(s.capability_class)
	out['status'] = json2.Any(s.status)
	out['execution_order'] = json2.Any(s.execution_order)
	if s.dependency_ids.len > 0 {
		out['dependency_ids'] = json2.Any(vsupport.strings_to_any(s.dependency_ids))
	}
	if v := s.confidence_estimate {
		out['confidence_estimate'] = json2.Any(v)
	}
	if v := s.result_summary {
		out['result_summary'] = json2.Any(v)
	}
	out['retry_count'] = json2.Any(s.retry_count)
	if v := s.elapsed_seconds {
		out['elapsed_seconds'] = json2.Any(v)
	}
	if v := s.error_message {
		out['error_message'] = json2.Any(v)
	}
	if v := s.started_at {
		out['started_at'] = json2.Any(vsupport.isoformat(v))
	}
	if v := s.completed_at {
		out['completed_at'] = json2.Any(vsupport.isoformat(v))
	}
	return out
}

pub struct ReasoningTraceEvent {
pub:
	id              vsupport.Uuid
	event_type      string
	actor_type      string
	actor_id        ?string
	subtask_id      ?vsupport.Uuid
	occurred_at     time.Time
	reasoning_trace string
	metadata        map[string]json2.Any
}

pub fn reasoning_trace_event_to_json(e ReasoningTraceEvent) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['id'] = json2.Any(e.id.str())
	out['event_type'] = json2.Any(e.event_type)
	out['actor_type'] = json2.Any(e.actor_type)
	if v := e.actor_id {
		out['actor_id'] = json2.Any(v)
	}
	if v := e.subtask_id {
		out['subtask_id'] = json2.Any(v.str())
	}
	out['occurred_at'] = json2.Any(vsupport.isoformat(e.occurred_at))
	out['reasoning_trace'] = json2.Any(e.reasoning_trace)
	if e.metadata.len > 0 {
		out['metadata'] = json2.Any(e.metadata)
	}
	return out
}

pub fn task_progress_to_json(task_id vsupport.Uuid, status string, total_subtasks int,
	completed_subtasks int, failed_subtasks int, running_subtasks int, pending_subtasks int,
	subtasks []json2.Any, reasoning_events []json2.Any, estimated_cost_usd ?f64, actual_cost_usd ?f64) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['task_id'] = json2.Any(task_id.str())
	out['status'] = json2.Any(status)
	out['total_subtasks'] = json2.Any(total_subtasks)
	out['completed_subtasks'] = json2.Any(completed_subtasks)
	out['failed_subtasks'] = json2.Any(failed_subtasks)
	out['running_subtasks'] = json2.Any(running_subtasks)
	out['pending_subtasks'] = json2.Any(pending_subtasks)
	out['subtasks'] = json2.Any(subtasks)
	out['reasoning_events'] = json2.Any(reasoning_events)
	if v := estimated_cost_usd {
		out['estimated_cost_usd'] = json2.Any(v)
	}
	if v := actual_cost_usd {
		out['actual_cost_usd'] = json2.Any(v)
	}
	return out
}
