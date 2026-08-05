module models

import vsupport
import json2
import time

pub struct TaskEvent {
pub mut:
	id             vsupport.Uuid
	task_id        vsupport.Uuid
	subtask_id     ?vsupport.Uuid
	event_type     string
	actor_type     string
	actor_id       ?string
	from_status    ?string
	to_status      ?string
	reason         ?string
	event_metadata map[string]json2.Any
	correlation_id ?string
	occurred_at    time.Time
}

pub fn event_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'task_id', typ: .col_uuid}
		vsupport.Column{name: 'subtask_id', typ: .col_uuid}
		vsupport.Column{name: 'event_type', typ: .col_str}
		vsupport.Column{name: 'actor_type', typ: .col_str}
		vsupport.Column{name: 'actor_id', typ: .col_str}
		vsupport.Column{name: 'from_status', typ: .col_str}
		vsupport.Column{name: 'to_status', typ: .col_str}
		vsupport.Column{name: 'reason', typ: .col_str}
		vsupport.Column{name: 'metadata', typ: .col_json}
		vsupport.Column{name: 'correlation_id', typ: .col_str}
		vsupport.Column{name: 'occurred_at', typ: .col_time}
	]
}

pub fn event_select_cols() string {
	return 'id, task_id, subtask_id, event_type, actor_type, actor_id, from_status, to_status, reason, metadata, correlation_id, occurred_at'
}

pub fn event_from_row(r vsupport.PgRow) TaskEvent {
	return TaskEvent{
		id: vsupport.row_uuid(r, 0)
		task_id: vsupport.row_uuid(r, 1)
		subtask_id: vsupport.row_opt_uuid(r, 2)
		event_type: vsupport.row_str(r, 3)
		actor_type: vsupport.row_str(r, 4)
		actor_id: vsupport.row_opt_str(r, 5)
		from_status: vsupport.row_opt_str(r, 6)
		to_status: vsupport.row_opt_str(r, 7)
		reason: vsupport.row_opt_str(r, 8)
		event_metadata: vsupport.row_json_obj(r, 9)
		correlation_id: vsupport.row_opt_str(r, 10)
		occurred_at: vsupport.row_time(r, 11)
	}
}

pub fn (t &TaskEvent) insert_vals() map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	v['task_id'] = t.task_id.str()
	if s := t.subtask_id {
		v['subtask_id'] = s.str()
	}
	v['event_type'] = t.event_type
	v['actor_type'] = t.actor_type
	if a := t.actor_id {
		v['actor_id'] = a
	}
	if f := t.from_status {
		v['from_status'] = f
	}
	if f := t.to_status {
		v['to_status'] = f
	}
	if r := t.reason {
		v['reason'] = r
	}
	if t.event_metadata.len > 0 {
		v['metadata'] = vsupport.encode(t.event_metadata)
	}
	if c := t.correlation_id {
		v['correlation_id'] = c
	}
	v['occurred_at'] = vsupport.time_sql(t.occurred_at)
	return v
}

pub fn (t &TaskEvent) update_vals() map[string]string {
	return t.insert_vals()
}
