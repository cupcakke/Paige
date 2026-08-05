module intake


import vsupport
import core
import models
import schemas
import json2

const allowed_mime_types = [
	'text/plain'
	'text/markdown'
	'text/csv'
	'application/pdf'
	'application/json'
	'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
	'application/vnd.ms-excel'
	'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
	'application/msword'
	'image/png'
	'image/jpeg'
	'image/gif'
	'image/webp'
	'video/mp4'
	'video/webm'
	'video/mpeg'
]

pub struct IntakeService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_intake_service(db &vsupport.DbSession) &IntakeService {
	return &IntakeService{db: db}
}

fn (s &IntakeService) check_rate_limits(client_key string) ! {
	if !core.settings().redis_enabled() {
		return
	}
	rpm_count := core.increment_rate_counter('${client_key}:tasks_rpm', 60)!
	if rpm_count > core.settings().rate_limit_requests_per_minute {
		return vsupport.http_error(429, 'Rate limit exceeded: too many requests per minute.')
	}
	hourly_count := core.increment_rate_counter('${client_key}:tasks_hourly', 3600)!
	if hourly_count > core.settings().rate_limit_tasks_per_hour {
		return vsupport.http_error(429, 'Rate limit exceeded: too many tasks per hour.')
	}
}

fn (s &IntakeService) process_upload(task_id string, file vsupport.HttpUploadFile) !schemas.IntakeInputReference {
	detected_type := if file.content_type != '' {
		file.content_type
	} else {
		vsupport.guess_content_type(file.filename)
	}
	base_mime := detected_type.split(';')[0].trim_space().to_lower()
	mut allowed := false
	for m in allowed_mime_types {
		if m == base_mime {
			allowed = true
			break
		}
	}
	if !allowed {
		mut sorted := allowed_mime_types.clone()
		sorted.sort()
		return vsupport.http_error(415, "Unsupported file type: '${base_mime}'. Allowed types: ${sorted}")
	}
	data := file.data
	size := data.len
	if size == 0 {
		return vsupport.http_error(400, "Uploaded file '${file.filename}' is empty.")
	}
	max_size := core.settings().max_upload_size_bytes
	if size > max_size {
		return vsupport.http_error(413, "File '${file.filename}' exceeds maximum size (${max_size / 1048576} MB).")
	}
	sha256 := vsupport.sha256_hex(data)
	key := core.input_key(task_id, if file.filename != '' { file.filename } else { 'upload_${sha256[..8]}' })
	mut metadata := map[string]string{}
	metadata['task_id'] = task_id
	metadata['original_filename'] = file.filename
	metadata['sha256'] = sha256
	core.upload_bytes(core.settings().minio_inputs_bucket, key, data, detected_type, metadata)!
	return schemas.IntakeInputReference{
		input_type: 'file'
		storage_key: key
		original_filename: file.filename
		content_type: detected_type
		size_bytes: size
		sha256_hex: sha256
	}
}

pub fn (mut s IntakeService) create_task(request schemas.IntakeRequest, uploaded_files []vsupport.HttpUploadFile, rate_limit_key string) !schemas.IntakeResponse {
	s.check_rate_limits(rate_limit_key)!

	task_id := vsupport.uuid_v4()
	short_id := vsupport.ulid_new()
	correlation_id := request.correlation_id or { vsupport.uuid_hex(16) }
	core.set_correlation_id(correlation_id)

	mut input_references := vsupport.jmap()
	input_references['files'] = json2.Any([]json2.Any{})
	input_references['urls'] = json2.Any([]json2.Any{})
	input_references['texts'] = json2.Any([]json2.Any{})

	if uploaded_files.len > 0 {
		mut files := []json2.Any{}
		for file in uploaded_files {
			if file.filename == '' {
				continue
			}
			ref := s.process_upload(task_id.str(), file)!
			files << json2.Any(schemas.intake_input_reference_to_json(&ref))
		}
		input_references['files'] = json2.Any(files)
	}

	s_cfg := core.settings()
	mut execution_context := vsupport.jmap()
	execution_context['request_context'] = json2.Any(request.context)
	execution_context['checkpoint'] = json2.Any(json2.Null{})
	execution_context['last_completed_stage'] = json2.Any(json2.Null{})

	task := models.Task{
		id: task_id
		short_id: short_id
		title: request.title
		description: request.description
		status: core.task_status_created
		input_references: input_references
		preferred_output_formats: request.preferred_output_formats
		max_cost_usd: request.max_cost_usd or { s_cfg.default_max_cost_usd }
		max_latency_seconds: request.max_latency_seconds or { s_cfg.default_max_latency_seconds }
		max_retries: request.max_retries or { s_cfg.default_max_retries }
		max_repair_attempts: s_cfg.default_max_repair_attempts
		requires_approval: request.require_plan_approval
		execution_context: execution_context
		actual_cost_usd: 0.0
		total_tokens_used: 0
		retry_count: 0
		repair_count: 0
		correlation_id: correlation_id
	}
	vsupport.db_add(mut s.db, 'tasks', models.task_cols(), task.insert_vals())!

	mut event_metadata := vsupport.jmap()
	event_metadata['title'] = json2.Any(request.title)
	event_metadata['file_count'] = json2.Any(uploaded_files.len)
	event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task_id
		event_type: 'TASK_CREATED'
		actor_type: 'user'
		actor_id: 'anonymous'
		from_status: none
		to_status: core.task_status_created
		reason: 'Task accepted by intake service'
		event_metadata: event_metadata
		correlation_id: correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	return schemas.IntakeResponse{
		task_id: task_id
		short_id: short_id
		status: core.task_status_created
		correlation_id: correlation_id
		message: 'Task accepted and queued for classification.'
	}
}
