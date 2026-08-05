module services

import vsupport
import models
import core
import json2
import time

pub fn persist_reasoning_trace(mut db vsupport.DbSession, task_id vsupport.Uuid, reasoning_trace ?string,
	actor_id string, correlation_id ?string, subtask_id ?vsupport.Uuid, metadata map[string]json2.Any) ![]models.TaskEvent {
	trace := reasoning_trace or { return []models.TaskEvent{} }
	if trace.trim_space() == '' {
		return []models.TaskEvent{}
	}
	occurred_at := core.now_utc()
	mut event_metadata := metadata.clone()
	event_metadata['reasoning_trace'] = json2.Any(trace)
	event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task_id
		subtask_id: subtask_id
		event_type: 'MODEL_REASONING'
		actor_type: 'model'
		actor_id: actor_id
		reason: none
		event_metadata: event_metadata
		correlation_id: correlation_id
		occurred_at: occurred_at
	}
	vsupport.db_add(mut db, 'task_events', models.event_cols(), event.insert_vals())!
	vsupport.db_flush(mut db)!
	if core.settings().redis_enabled() {
		publish_reasoning_progress(task_id, subtask_id, actor_id, occurred_at) or {}
	}
	return [event]
}

fn publish_reasoning_progress(task_id vsupport.Uuid, subtask_id ?vsupport.Uuid, actor_id string, occurred_at time.Time) ! {
	mut payload := vsupport.jmap()
	payload['event'] = json2.Any('model_reasoning')
	payload['task_id'] = json2.Any(task_id.str())
	if s := subtask_id {
		payload['subtask_id'] = json2.Any(s.str())
	}
	payload['actor_id'] = json2.Any(actor_id)
	payload['occurred_at'] = json2.Any(vsupport.isoformat(occurred_at))
	core.publish('task:${task_id}:progress', json2.Any(payload))!
}
