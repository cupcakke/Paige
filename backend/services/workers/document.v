module workers

import vsupport
import core
import schemas
import json2
import math

pub fn document_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	storage_key := vsupport.jstr(worker_input.inputs, 'storage_key').trim_space()
	mut content_type := vsupport.jstr(worker_input.inputs, 'content_type')
	if content_type == '' {
		content_type = 'application/octet-stream'
	}
	extract_tables := coerce_bool(worker_input.inputs['extract_tables'] or { json2.Any(true) }, true)

	if storage_key == '' {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'No storage_key provided.'
			error_code: 'MISSING_INPUT'
			error_message: 'inputs.storage_key is required.'
			confidence_estimate: 0.0
		}
	}

	w.record_tool_call('download_artifact', 'key=${storage_key}', none, none, true, none, none, none)
	raw_bytes := core.download_bytes(core.settings().minio_inputs_bucket, storage_key) or {
		w.record_tool_call('download_artifact', 'key=${storage_key}', 'error=${err.msg()}', none, false, err.msg(), none, none)
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to download the input file.'
			error_code: 'DOWNLOAD_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
		}
	}
	if raw_bytes.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'The downloaded input file is empty.'
			error_code: 'EMPTY_INPUT'
			error_message: 'The downloaded file contains zero bytes.'
			confidence_estimate: 0.0
		}
	}
	w.record_tool_call('download_artifact', 'key=${storage_key}', 'size=${raw_bytes.len} bytes', none, true, none, none, none)

	text, tables, metadata, page_count := extract_document(raw_bytes, content_type, extract_tables) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Document extraction failed.'
			error_code: 'EXTRACTION_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
		}
	}

	mut full_metadata := metadata.clone()
	stem, _ := vsupport.splitext(storage_key)
	full_metadata['source_filename'] = json2.Any(stem[..vsupport.min_int(stem.len, 500)])
	full_metadata['source_size_bytes'] = json2.Any(raw_bytes.len)
	full_metadata['source_sha256'] = json2.Any(vsupport.sha256_hex(raw_bytes))
	full_metadata['content_type'] = json2.Any(content_type)

	mut tokens := 0
	mut summary_data := fallback_summary(text)
	summary_content, token_count := w.llm_call(
		'You are a document analysis assistant. Given extracted document text, produce a concise structured summary. Return a JSON object with the exact fields "summary", "key_sections", "document_type", and "confidence". The summary and document_type fields must be strings, key_sections must be an array of strings, and confidence must be a number between 0 and 1.',
		'Document text (first 4000 characters):\n${text[..vsupport.min_int(text.len, 4000)]}\n\nObjective: ${worker_input.objective}',
		{'type': json2.Any('json_object')}, 0.3, none) or { '', 0 }
	if summary_content != '' {
		tokens = coerce_nonnegative_int(token_count)
		summary_data = parse_summary(summary_content)
	}

	mut payload := vsupport.jmap()
	payload['text'] = json2.Any(text)
	payload['tables'] = json2.Any(tables)
	payload['metadata'] = json2.Any(full_metadata)
	payload['page_count'] = json2.Any(page_count)
	payload['summary'] = json2.Any(summary_data)
	payload['source_key'] = json2.Any(storage_key)
	payload['char_count'] = json2.Any(text.len)
	safe_payload := make_json_safe(json2.Any(payload))

	out_key := core.artifact_key(worker_input.task_id.str(), 'extracted_${worker_input.subtask_id}.json')
	serialized := vsupport.json_to_string(safe_payload)
	core.upload_text(core.settings().minio_artifacts_bucket, out_key, serialized, 'application/json', {}) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Extraction completed, but the output artifact could not be stored.'
			error_code: 'UPLOAD_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: tokens}
		}
	}

	safe_obj := vsupport.obj_from_jv(safe_payload)
	safe_tables := vsupport.jarr(safe_obj, 'tables')
	safe_metadata := vsupport.jobj(safe_obj, 'metadata')
	key_sections := vsupport.jarr(summary_data, 'key_sections')
	mut summary_text := vsupport.jstr(summary_data, 'summary')
	if summary_text.len > 500 {
		summary_text = summary_text[..500]
	}
	mut document_type := vsupport.jstr(summary_data, 'document_type')
	if document_type == '' {
		document_type = 'unknown'
	}

	mut output_data := vsupport.jmap()
	output_data['text'] = json2.Any(text[..vsupport.min_int(text.len, 2000)])
	output_data['page_count'] = json2.Any(page_count)
	output_data['tables'] = json2.Any(safe_tables[..vsupport.min_int(safe_tables.len, 5)])
	output_data['metadata'] = json2.Any(safe_metadata)
	output_data['document_type'] = json2.Any(document_type)
	output_data['key_sections'] = json2.Any(key_sections)

	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: summary_text
		output_keys: [out_key]
		output_data: output_data
		validation_notes: ['Extracted ${text.len} characters', 'Pages: ${page_count}', 'Tables found: ${tables.len}']
		confidence_estimate: coerce_confidence(vsupport.jf64(summary_data, 'confidence'), 0.7)
		resource_usage: schemas.ResourceUsage{tokens_total: tokens}
	}
}

fn extract_document(raw_bytes []u8, content_type string, extract_tables bool) !(string, []json2.Any, map[string]json2.Any, int) {
	base_type := content_type.split(';')[0].trim_space().to_lower()
	detected_type := detect_content_type(raw_bytes, base_type)

	if detected_type == 'application/pdf' {
		pdf := vsupport.pdf_extract(raw_bytes)!
		if pdf.is_encrypted {
			return error('The PDF is encrypted and cannot be opened.')
		}
		mut metadata := vsupport.jmap()
		for k, v in pdf.metadata {
			metadata[k] = json2.Any(v)
		}
		return pdf.text, []json2.Any{}, metadata, pdf.page_count
	}
	if detected_type == 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' {
		doc := vsupport.docx_parse(raw_bytes)!
		mut paragraphs := []string{}
		for p in doc.paragraphs {
			paragraphs << p
		}
		mut tables := []json2.Any{}
		if extract_tables {
			for i, rows in doc.tables {
				mut table_entry := vsupport.jmap()
				table_entry['table_number'] = json2.Any(i + 1)
				mut row_list := []json2.Any{}
				for cell in rows {
					row_list << json2.Any(cell)
				}
				table_entry['rows'] = json2.Any(row_list)
				table_entry['row_count'] = json2.Any(rows.len)
				mut max_cols := 0
				for row in rows {
					if row.len > max_cols {
						max_cols = row.len
					}
				}
				table_entry['column_count'] = json2.Any(max_cols)
				tables << json2.Any(table_entry)
			}
		}
		return paragraphs.join('\n\n'), tables, doc.metadata, 1
	}
	if detected_type in ['application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'application/vnd.ms-excel'] {
		sheets := vsupport.xlsx_parse_sheets(raw_bytes)!
		mut text_parts := []string{}
		mut tables := []json2.Any{}
		if extract_tables {
			for name, rows in sheets {
				mut columns := []string{}
				if rows.len > 0 {
					columns = rows[0]
				}
				text_parts << 'Sheet: ${name}\n' + rows_to_text(rows)
				mut table_entry := vsupport.jmap()
				table_entry['sheet_name'] = json2.Any(name)
				table_entry['rows'] = json2.Any(if rows.len > 0 { rows.len - 1 } else { 0 })
				table_entry['cols'] = json2.Any(columns.len)
				table_entry['columns'] = json2.Any(vsupport.strings_to_any(columns))
				mut preview := []json2.Any{}
				limit := if rows.len < 6 { rows.len } else { 6 }
				for i in 1 .. limit {
					row := rows[i]
					mut rec := vsupport.jmap()
					for c, col in columns {
						val := if c < row.len { row[c] } else { '' }
						rec[col] = json2.Any(val)
					}
					preview << json2.Any(rec)
				}
				table_entry['preview'] = json2.Any(preview)
				tables << json2.Any(table_entry)
			}
		} else {
			for name, rows in sheets {
				text_parts << 'Sheet: ${name}\n' + rows_to_text(rows)
			}
		}
		mut metadata := vsupport.jmap()
		metadata['sheet_count'] = json2.Any(sheets.len)
		mut sheet_names := []json2.Any{}
		for name, _ in sheets {
			sheet_names << json2.Any(name)
		}
		metadata['sheet_names'] = json2.Any(sheet_names)
		return text_parts.join('\n\n'), tables, metadata, 1
	}
	if detected_type == 'application/msword' {
		return error('Legacy Microsoft Word .doc files are not supported by the DOCX extraction backend.')
	}
	if detected_type == 'text/csv' {
		table := vsupport.csv_parse(raw_bytes.bytestr(), true) or {
			return error('Invalid or unreadable CSV document: ${err.msg()}')
		}
		text := vsupport.csv_to_text(table)
		mut tables := []json2.Any{}
		if extract_tables {
			mut table_entry := vsupport.jmap()
			table_entry['rows'] = json2.Any(if table.rows.len > 0 { table.rows.len } else { 0 })
			table_entry['cols'] = json2.Any(table.columns.len)
			table_entry['columns'] = json2.Any(vsupport.strings_to_any(table.columns))
			table_entry['preview'] = json2.Any(vsupport.table_preview(table, 10))
			tables << json2.Any(table_entry)
		}
		return text, tables, vsupport.jmap(), 1
	}
	if detected_type in ['text/plain', 'text/markdown'] {
		return decode_text(raw_bytes), []json2.Any{}, vsupport.jmap(), 1
	}
	if detected_type == '' || detected_type == 'application/octet-stream' {
		if raw_bytes.contains(u8(0)) {
			return error('Unsupported binary document format with no recognized MIME type.')
		}
		return decode_text(raw_bytes), []json2.Any{}, vsupport.jmap(), 1
	}
	if detected_type.starts_with('text/') {
		return decode_text(raw_bytes), []json2.Any{}, vsupport.jmap(), 1
	}
	return error('Unsupported document content type: ${detected_type}')
}

fn rows_to_text(rows [][]string) string {
	mut lines := []string{}
	for row in rows {
		lines << row.join('\t')
	}
	return lines.join('\n')
}

fn decode_text(raw_bytes []u8) string {
	for encoding in ['utf-8-sig', 'utf-16', 'utf-32'] {
		decoded := raw_bytes.bytestr()
		_ = encoding
		// V strings are UTF-8; attempt clean conversion where possible
		if raw_bytes.len >= 3 && raw_bytes[0] == 0xEF && raw_bytes[1] == 0xBB && raw_bytes[2] == 0xBF {
			return decoded[3..]
		}
	}
	return raw_bytes.bytestr()
}

fn detect_content_type(raw_bytes []u8, supplied_type string) string {
	if supplied_type != '' && supplied_type != 'application/octet-stream' {
		return supplied_type
	}
	if raw_bytes.len >= 5 && raw_bytes[..5].bytestr() == '%PDF-' {
		return 'application/pdf'
	}
	if raw_bytes.len >= 4 && raw_bytes[0] == 0x50 && raw_bytes[1] == 0x4B {
		entries := vsupport.zip_read_all(raw_bytes) or { return 'application/octet-stream' }
		if 'word/document.xml' in entries {
			return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
		}
		if 'xl/workbook.xml' in entries {
			return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
		}
	}
	mut has_null := false
	sample_len := vsupport.min_int(raw_bytes.len, 8192)
	for i in 0 .. sample_len {
		if raw_bytes[i] == 0 {
			has_null = true
			break
		}
	}
	if !has_null {
		sample := raw_bytes[..sample_len].bytestr()
		first_line := sample.split_into_lines()[0]
		if first_line.contains(',') {
			return 'text/csv'
		}
		return 'text/plain'
	}
	return if supplied_type != '' { supplied_type } else { 'application/octet-stream' }
}

fn parse_summary(content string) map[string]json2.Any {
	parsed := vsupport.decode_json(content) or {
		return fallback_summary(content)
	}
	summary := vsupport.jstr(parsed, 'summary')
	mut document_type := vsupport.jstr(parsed, 'document_type')
	if document_type == '' {
		document_type = 'unknown'
	}
	key_sections := normalise_string_list_any(vsupport.jarr(parsed, 'key_sections'), []string{})
	mut out := vsupport.jmap()
	out['summary'] = json2.Any(summary[..vsupport.min_int(summary.len, 5000)])
	out['key_sections'] = json2.Any(vsupport.strings_to_any(key_sections))
	out['document_type'] = json2.Any(document_type)
	out['confidence'] = json2.Any(coerce_confidence(vsupport.jf64(parsed, 'confidence'), 0.5))
	return out
}

fn fallback_summary(text string) map[string]json2.Any {
	normalized := text.fields().join(' ')
	mut summary := 'The document contained no extractable text.'
	if normalized != '' {
		summary = normalized[..vsupport.min_int(normalized.len, 500)]
	}
	return {
		'summary':       json2.Any(summary)
		'key_sections':  json2.Any([]json2.Any{})
		'document_type': json2.Any('unknown')
		'confidence':    json2.Any(0.3)
	}
}

fn coerce_confidence(value f64, default f64) f64 {
	mut confidence := value
	if !math.is_finite(confidence) {
		confidence = default
	}
	if confidence < 0.0 {
		confidence = 0.0
	}
	if confidence > 1.0 {
		confidence = 1.0
	}
	return confidence
}

fn coerce_nonnegative_int(value int) int {
	if value < 0 {
		return 0
	}
	return value
}

fn coerce_bool(value json2.Any, default bool) bool {
	match value {
		bool { return value }
		string {
			match value.to_lower() {
				'true', '1', 'yes', 'on' { return true }
				'false', '0', 'no', 'off', '' { return false }
				else { return default }
			}
		}
		else { return default }
	}
}

fn make_json_safe(value json2.Any) json2.Any {
	match value {
		map[string]json2.Any {
			mut out := vsupport.jmap()
			for k, v in value {
				out[k] = make_json_safe(v)
			}
			return json2.Any(out)
		}
		[]json2.Any {
			mut out := []json2.Any{}
			for v in value {
				out << make_json_safe(v)
			}
			return json2.Any(out)
		}
		f64 {
			if math.is_finite(value) {
				return json2.Any(value)
			}
			return json2.Any(json2.Null{})
		}
		else { return value }
	}
}
