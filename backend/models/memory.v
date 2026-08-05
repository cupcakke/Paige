module models

import vsupport
import json2
import time

pub struct AgentMemoryEntry {
pub mut:
	id               vsupport.Uuid
	source_task_id   ?vsupport.Uuid
	category         string
	title            string
	content          string
	embedding_key    ?string
	structured_data  map[string]json2.Any
	source_type      ?string
	source_reference ?string
	confidence       ?f64
	expires_at       ?time.Time
	retention_policy string
	is_deleted       bool
	deleted_at       ?time.Time
	created_at       time.Time
	updated_at       time.Time
}

pub fn memory_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'source_task_id', typ: .col_uuid}
		vsupport.Column{name: 'category', typ: .col_str}
		vsupport.Column{name: 'title', typ: .col_str}
		vsupport.Column{name: 'content', typ: .col_str}
		vsupport.Column{name: 'embedding_key', typ: .col_str}
		vsupport.Column{name: 'structured_data', typ: .col_json}
		vsupport.Column{name: 'source_type', typ: .col_str}
		vsupport.Column{name: 'source_reference', typ: .col_str}
		vsupport.Column{name: 'confidence', typ: .col_f64}
		vsupport.Column{name: 'expires_at', typ: .col_time}
		vsupport.Column{name: 'retention_policy', typ: .col_str}
		vsupport.Column{name: 'is_deleted', typ: .col_bool}
		vsupport.Column{name: 'deleted_at', typ: .col_time}
		vsupport.Column{name: 'created_at', typ: .col_time}
		vsupport.Column{name: 'updated_at', typ: .col_time}
	]
}

pub fn memory_select_cols() string {
	return 'id, source_task_id, category, title, content, embedding_key, structured_data, source_type, source_reference, confidence, expires_at, retention_policy, is_deleted, deleted_at, created_at, updated_at'
}

pub fn memory_from_row(r vsupport.PgRow) AgentMemoryEntry {
	return AgentMemoryEntry{
		id: vsupport.row_uuid(r, 0)
		source_task_id: vsupport.row_opt_uuid(r, 1)
		category: vsupport.row_str(r, 2)
		title: vsupport.row_str(r, 3)
		content: vsupport.row_str(r, 4)
		embedding_key: vsupport.row_opt_str(r, 5)
		structured_data: vsupport.row_json_obj(r, 6)
		source_type: vsupport.row_opt_str(r, 7)
		source_reference: vsupport.row_opt_str(r, 8)
		confidence: vsupport.row_opt_f64(r, 9)
		expires_at: vsupport.row_opt_time(r, 10)
		retention_policy: vsupport.row_str(r, 11)
		is_deleted: vsupport.row_bool(r, 12)
		deleted_at: vsupport.row_opt_time(r, 13)
		created_at: vsupport.row_time(r, 14)
		updated_at: vsupport.row_time(r, 15)
	}
}

pub fn (t &AgentMemoryEntry) insert_vals() map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	if s := t.source_task_id {
		v['source_task_id'] = s.str()
	}
	v['category'] = t.category
	v['title'] = t.title
	v['content'] = t.content
	if e := t.embedding_key {
		v['embedding_key'] = e
	}
	if t.structured_data.len > 0 {
		v['structured_data'] = vsupport.encode(t.structured_data)
	}
	if s := t.source_type {
		v['source_type'] = s
	}
	if s := t.source_reference {
		v['source_reference'] = s
	}
	if c := t.confidence {
		v['confidence'] = '${c}'
	}
	if e := t.expires_at {
		v['expires_at'] = vsupport.time_sql(e)
	}
	v['retention_policy'] = t.retention_policy
	v['is_deleted'] = vsupport.bool_sql(t.is_deleted)
	if d := t.deleted_at {
		v['deleted_at'] = vsupport.time_sql(d)
	}
	return v
}

pub fn (t &AgentMemoryEntry) update_vals() map[string]string {
	mut v := t.insert_vals()
	v['updated_at'] = vsupport.time_sql(vsupport.now_utc())
	return v
}
