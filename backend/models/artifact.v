module models

import vsupport
import json2
import time

pub struct Artifact {
pub mut:
	id                    vsupport.Uuid
	task_id               vsupport.Uuid
	subtask_id            ?vsupport.Uuid
	filename              string
	display_name          ?string
	bucket                string
	storage_key           string
	content_type          string
	size_bytes            ?int
	sha256_hex            ?string
	artifact_type         string
	producer              ?string
	source_url            ?string
	retrieved_at          ?time.Time
	confidence            ?f64
	publisher_metadata    map[string]json2.Any
	provenance            map[string]json2.Any
	is_safe               ?bool
	safety_scan_result    map[string]json2.Any
	presigned_url         ?string
	presigned_url_expires_at ?time.Time
	created_at            time.Time
}

pub fn artifact_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'task_id', typ: .col_uuid}
		vsupport.Column{name: 'subtask_id', typ: .col_uuid}
		vsupport.Column{name: 'filename', typ: .col_str}
		vsupport.Column{name: 'display_name', typ: .col_str}
		vsupport.Column{name: 'bucket', typ: .col_str}
		vsupport.Column{name: 'storage_key', typ: .col_str}
		vsupport.Column{name: 'content_type', typ: .col_str}
		vsupport.Column{name: 'size_bytes', typ: .col_int}
		vsupport.Column{name: 'sha256_hex', typ: .col_str}
		vsupport.Column{name: 'artifact_type', typ: .col_str}
		vsupport.Column{name: 'producer', typ: .col_str}
		vsupport.Column{name: 'source_url', typ: .col_str}
		vsupport.Column{name: 'retrieved_at', typ: .col_time}
		vsupport.Column{name: 'confidence', typ: .col_f64}
		vsupport.Column{name: 'publisher_metadata', typ: .col_json}
		vsupport.Column{name: 'provenance', typ: .col_json}
		vsupport.Column{name: 'is_safe', typ: .col_bool}
		vsupport.Column{name: 'safety_scan_result', typ: .col_json}
		vsupport.Column{name: 'presigned_url', typ: .col_str}
		vsupport.Column{name: 'presigned_url_expires_at', typ: .col_time}
		vsupport.Column{name: 'created_at', typ: .col_time}
	]
}

pub fn artifact_select_cols() string {
	return 'id, task_id, subtask_id, filename, display_name, bucket, storage_key, content_type, size_bytes, sha256_hex, artifact_type, producer, source_url, retrieved_at, confidence, publisher_metadata, provenance, is_safe, safety_scan_result, presigned_url, presigned_url_expires_at, created_at'
}

pub fn artifact_from_row(r vsupport.PgRow) Artifact {
	return Artifact{
		id: vsupport.row_uuid(r, 0)
		task_id: vsupport.row_uuid(r, 1)
		subtask_id: vsupport.row_opt_uuid(r, 2)
		filename: vsupport.row_str(r, 3)
		display_name: vsupport.row_opt_str(r, 4)
		bucket: vsupport.row_str(r, 5)
		storage_key: vsupport.row_str(r, 6)
		content_type: vsupport.row_str(r, 7)
		size_bytes: vsupport.row_opt_int(r, 8)
		sha256_hex: vsupport.row_opt_str(r, 9)
		artifact_type: vsupport.row_str(r, 10)
		producer: vsupport.row_opt_str(r, 11)
		source_url: vsupport.row_opt_str(r, 12)
		retrieved_at: vsupport.row_opt_time(r, 13)
		confidence: vsupport.row_opt_f64(r, 14)
		publisher_metadata: vsupport.row_json_obj(r, 15)
		provenance: vsupport.row_json_obj(r, 16)
		is_safe: vsupport.row_opt_bool(r, 17)
		safety_scan_result: vsupport.row_json_obj(r, 18)
		presigned_url: vsupport.row_opt_str(r, 19)
		presigned_url_expires_at: vsupport.row_opt_time(r, 20)
		created_at: vsupport.row_time(r, 21)
	}
}

pub fn (t &Artifact) insert_vals() map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	v['task_id'] = t.task_id.str()
	if s := t.subtask_id {
		v['subtask_id'] = s.str()
	}
	v['filename'] = t.filename
	if d := t.display_name {
		v['display_name'] = d
	}
	v['bucket'] = t.bucket
	v['storage_key'] = t.storage_key
	v['content_type'] = t.content_type
	if s := t.size_bytes {
		v['size_bytes'] = '${s}'
	}
	if s := t.sha256_hex {
		v['sha256_hex'] = s
	}
	v['artifact_type'] = t.artifact_type
	if p := t.producer {
		v['producer'] = p
	}
	if s := t.source_url {
		v['source_url'] = s
	}
	if r := t.retrieved_at {
		v['retrieved_at'] = vsupport.time_sql(r)
	}
	if c := t.confidence {
		v['confidence'] = '${c}'
	}
	if t.publisher_metadata.len > 0 {
		v['publisher_metadata'] = vsupport.encode(t.publisher_metadata)
	}
	if t.provenance.len > 0 {
		v['provenance'] = vsupport.encode(t.provenance)
	}
	if s := t.is_safe {
		v['is_safe'] = vsupport.bool_sql(s)
	}
	if t.safety_scan_result.len > 0 {
		v['safety_scan_result'] = vsupport.encode(t.safety_scan_result)
	}
	if p := t.presigned_url {
		v['presigned_url'] = p
	}
	if p := t.presigned_url_expires_at {
		v['presigned_url_expires_at'] = vsupport.time_sql(p)
	}
	return v
}

pub fn (t &Artifact) update_vals() map[string]string {
	mut v := t.insert_vals()
	return v
}
