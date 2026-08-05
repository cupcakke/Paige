module memory

import vsupport
import core
import models
import json2
import time

pub struct MemoryService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_memory_service(db &vsupport.DbSession) &MemoryService {
	return &MemoryService{db: db}
}

pub fn (mut s MemoryService) store_entry(category string, title string, content string, source_task_id ?vsupport.Uuid,
	source_type ?string, source_reference ?string, confidence ?f64, structured_data map[string]json2.Any,
	retention_policy string, expires_at ?time.Time) !models.AgentMemoryEntry {
	entry := models.AgentMemoryEntry{
		id: vsupport.uuid_v4()
		source_task_id: source_task_id
		category: category
		title: title
		content: content
		source_type: source_type
		source_reference: source_reference
		confidence: confidence
		structured_data: structured_data
		retention_policy: retention_policy
		expires_at: expires_at
	}
	vsupport.db_add(mut s.db, 'agent_memory_entries', models.memory_cols(), entry.insert_vals())!
	vsupport.db_flush(mut s.db)!

	obj_key := core.memory_key('global', entry.id.str())
	mut payload := vsupport.jmap()
	payload['id'] = json2.Any(entry.id.str())
	payload['category'] = json2.Any(category)
	payload['title'] = json2.Any(title)
	payload['content'] = json2.Any(content)
	if v := source_type {
		payload['source_type'] = json2.Any(v)
	}
	if v := source_reference {
		payload['source_reference'] = json2.Any(v)
	}
	if v := confidence {
		payload['confidence'] = json2.Any(v)
	}
	if structured_data.len > 0 {
		payload['structured_data'] = json2.Any(structured_data)
	}
	payload['retention_policy'] = json2.Any(retention_policy)
	payload['created_at'] = json2.Any(vsupport.isoformat(entry.created_at))
	core.upload_text(core.settings().minio_artifacts_bucket, obj_key, vsupport.encode_pretty(payload), 'application/json', {})!

	return entry
}

pub fn (mut s MemoryService) retrieve_entries(category ?string, limit int, offset int) ![]models.AgentMemoryEntry {
	mut query := 'SELECT ${models.memory_select_cols()} FROM agent_memory_entries WHERE is_deleted = false'
	mut params := []string{}
	if c := category {
		query += ' AND category = $1'
		params << c
	}
	query += ' ORDER BY created_at DESC LIMIT $2 OFFSET $3'
	params << '${limit}'
	params << '${offset}'
	rows := vsupport.db_query(mut s.db, query, params)!
	mut entries := []models.AgentMemoryEntry{}
	for row in rows {
		entries << models.memory_from_row(row)
	}
	return entries
}

pub fn (mut s MemoryService) soft_delete_entry(entry_id vsupport.Uuid) !bool {
	rows := vsupport.db_query(mut s.db, 'SELECT ${models.memory_select_cols()} FROM agent_memory_entries WHERE id = $1 AND is_deleted = false', [entry_id.str()])!
	if rows.len == 0 {
		return false
	}
	mut entry := models.memory_from_row(rows[0])
	entry.is_deleted = true
	entry.deleted_at = vsupport.now_utc()
	vsupport.db_update(mut s.db, 'agent_memory_entries', models.memory_cols(), entry.update_vals(), 'id', entry.id.str())!
	vsupport.db_flush(mut s.db)!
	return true
}

pub fn (mut s MemoryService) generate_context_summary(task_id ?vsupport.Uuid, max_entries int) !string {
	entries := s.retrieve_entries(none, max_entries, 0)!
	if entries.len == 0 {
		return 'No relevant memory entries found.'
	}
	mut lines := []string{}
	lines << '## Agent Memory Summary'
	lines << ''
	for entry in entries {
		mut line := '- [${entry.category}] **${entry.title}**: ${entry.content[..vsupport.min_int(entry.content.len, 200)]}'
		if entry.content.len > 200 {
			line += '...'
		}
		if c := entry.confidence {
			line += ' (confidence: ${c:.2f})'
		}
		if r := entry.source_reference {
			line += ' [source: ${r[..vsupport.min_int(r.len, 80)]}]'
		}
		lines << line
	}
	lines << ''
	lines << '*${entries.len} entries shown; full history available in external storage.*'
	return lines.join('\n')
}
