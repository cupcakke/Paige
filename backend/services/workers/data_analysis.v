module workers

import vsupport
import core
import schemas
import json2
import math

const analysis_system_prompt = "You are a data analyst.\nGiven a dataset schema and sample rows, write a complete Python analysis script.\n\nThe script must:\n1. Load data from the path: input_path = os.environ[\"AGENTOS_INPUT\"]\n2. Save all outputs to the directory: output_dir = os.environ[\"AGENTOS_OUTPUT_DIR\"]\n3. Generate the requested output formats.\n4. Print a summary JSON to stdout.\n5. Never silently invent missing values; mark them as NaN or 'MISSING'.\n6. Clearly label derived values and assumptions.\n\nReturn valid JSON with this structure:\n{\n  \"script\": \"...\",\n  \"expected_outputs\": [\"report.html\", \"summary.csv\"],\n  \"analysis_steps\": [\"...\"],\n  \"assumptions\": [\"...\"]\n}"

pub fn data_analysis_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	storage_key := vsupport.jstr(worker_input.inputs, 'storage_key').trim_space()
	mut content_type := vsupport.jstr(worker_input.inputs, 'content_type')
	if content_type == '' {
		content_type = 'text/csv'
	}
	mut analysis_objective := vsupport.jstr(worker_input.inputs, 'analysis_objective')
	if analysis_objective == '' {
		analysis_objective = worker_input.objective
	}
	output_formats := normalise_string_list_any(vsupport.jarr(worker_input.inputs, 'output_formats'), ['markdown'])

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

	raw_bytes := core.download_bytes(core.settings().minio_inputs_bucket, storage_key) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to download data: ${err.msg()}'
			error_code: 'DOWNLOAD_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
		}
	}
	if raw_bytes.len == 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'The downloaded data file is empty.'
			error_code: 'EMPTY_INPUT'
			error_message: 'The object identified by storage_key contains no data.'
			confidence_estimate: 0.0
		}
	}

	schema_info, sample_rows, row_count, issues := infer_schema(raw_bytes, content_type)

	mut parse_errors := []string{}
	for issue in issues {
		if issue.starts_with('Failed to parse data:') {
			parse_errors << issue
		}
	}
	if parse_errors.len > 0 {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to parse the downloaded data.'
			error_code: 'PARSE_FAILED'
			error_message: parse_errors.join('; ')
			output_data: {
				'schema_inferred': json2.Any(schema_info)
				'row_count':       json2.Any(row_count)
				'issues':          json2.Any(vsupport.strings_to_any(issues))
			}
			validation_notes: issues
			confidence_estimate: 0.0
		}
	}

	script_content, tokens := w.llm_call(analysis_system_prompt,
		'Analysis objective: ${analysis_objective}\n\nDataset schema:\n${vsupport.encode_pretty(schema_info)}\n\nSample rows (first 10):\n${vsupport.encode_pretty_arr(sample_rows)}\n\nDetected issues: ${vsupport.encode_arr(vsupport.strings_to_any(issues))}\n\nRow count: ${row_count}\n\nRequired output formats: ${vsupport.encode_arr(vsupport.strings_to_any(output_formats))}',
		{'type': json2.Any('json_object')}, 0.1, none)!

	script_data := parse_script_response(script_content)
	analysis_script := optional_text(script_data['script'] or { json2.Any('') })
	if analysis_script == '' {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'The analysis model did not return a valid script.'
			error_code: 'INVALID_MODEL_RESPONSE'
			error_message: 'The model response did not contain a non-empty script field.'
			output_data: {
				'schema_inferred': json2.Any(schema_info)
				'row_count':       json2.Any(row_count)
				'issues':          json2.Any(vsupport.strings_to_any(issues))
			}
			validation_notes: ['The model response was missing a valid analysis script.']
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: tokens}
		}
	}

	expected_outputs := normalise_string_list_any(vsupport.jarr(script_data, 'expected_outputs'), []string{})
	analysis_steps := normalise_string_list_any(vsupport.jarr(script_data, 'analysis_steps'), []string{})
	assumptions := normalise_string_list_any(vsupport.jarr(script_data, 'assumptions'), []string{})

	analysis_id := vsupport.uuid_v5('https://agentos.local', '${worker_input.task_id}:${worker_input.subtask_id}:${storage_key}')

	script_key := core.artifact_key(worker_input.task_id.str(), 'analysis_${worker_input.subtask_id}/analysis_script.py')
	schema_key := core.artifact_key(worker_input.task_id.str(), 'analysis_${worker_input.subtask_id}/schema_report.json')

	mut schema_report := vsupport.jmap()
	schema_report['analysis_id'] = json2.Any(analysis_id.str())
	schema_report['schema'] = json2.Any(schema_info)
	schema_report['row_count'] = json2.Any(row_count)
	schema_report['issues'] = json2.Any(vsupport.strings_to_any(issues))
	schema_report['assumptions'] = json2.Any(vsupport.strings_to_any(assumptions))
	schema_report['analysis_steps'] = json2.Any(vsupport.strings_to_any(analysis_steps))
	schema_report['expected_outputs'] = json2.Any(vsupport.strings_to_any(expected_outputs))

	core.upload_text(core.settings().minio_artifacts_bucket, script_key, analysis_script, 'text/x-python', {}) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to upload analysis artifacts: ${err.msg()}'
			error_code: 'UPLOAD_FAILED'
			error_message: err.msg()
			output_data: {
				'analysis_id':      json2.Any(analysis_id.str())
				'schema_inferred':  json2.Any(schema_info)
				'row_count':        json2.Any(row_count)
				'issues':           json2.Any(vsupport.strings_to_any(issues))
				'expected_outputs': json2.Any(vsupport.strings_to_any(expected_outputs))
				'analysis_steps':   json2.Any(vsupport.strings_to_any(analysis_steps))
				'assumptions':      json2.Any(vsupport.strings_to_any(assumptions))
			}
			validation_notes: ['Rows: ${row_count}', 'Columns: ${schema_info.len}', 'Data issues detected: ${issues.len}']
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: tokens}
		}
	}
	core.upload_bytes(core.settings().minio_artifacts_bucket, schema_key, vsupport.encode_pretty(schema_report).bytes(), 'application/json', {}) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to upload analysis artifacts: ${err.msg()}'
			error_code: 'UPLOAD_FAILED'
			error_message: err.msg()
			output_data: {
				'analysis_id':      json2.Any(analysis_id.str())
				'schema_inferred':  json2.Any(schema_info)
				'row_count':        json2.Any(row_count)
				'issues':           json2.Any(vsupport.strings_to_any(issues))
				'expected_outputs': json2.Any(vsupport.strings_to_any(expected_outputs))
				'analysis_steps':   json2.Any(vsupport.strings_to_any(analysis_steps))
				'assumptions':      json2.Any(vsupport.strings_to_any(assumptions))
			}
			validation_notes: ['Rows: ${row_count}', 'Columns: ${schema_info.len}', 'Data issues detected: ${issues.len}']
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{tokens_total: tokens}
		}
	}

	output_keys := [script_key, schema_key]
	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: 'Data analysis complete. Schema inferred for ${schema_info.len} columns, ${row_count} rows. Script and schema report generated.'
		output_keys: output_keys
		output_data: {
			'analysis_id':      json2.Any(analysis_id.str())
			'schema_inferred':  json2.Any(schema_info)
			'row_count':        json2.Any(row_count)
			'issues':           json2.Any(vsupport.strings_to_any(issues))
			'expected_outputs': json2.Any(vsupport.strings_to_any(expected_outputs))
			'analysis_steps':   json2.Any(vsupport.strings_to_any(analysis_steps))
			'assumptions':      json2.Any(vsupport.strings_to_any(assumptions))
			'summary':          json2.Any('Analysed ${row_count} rows x ${schema_info.len} columns.')
		}
		validation_notes: ['Rows: ${row_count}', 'Columns: ${schema_info.len}', 'Data issues detected: ${issues.len}']
		confidence_estimate: 0.80
		resource_usage: schemas.ResourceUsage{tokens_total: tokens}
	}
}

fn infer_schema(raw_bytes []u8, content_type string) (map[string]json2.Any, []json2.Any, int, []string) {
	base_type := content_type.split(';')[0].trim_space().to_lower()
	mut issues := []string{}
	mut table := vsupport.TableData{}
	mut columns := []string{}
	mut rows := [][]string{}

	if base_type in ['text/csv', 'application/csv', 'text/plain'] {
		parsed := vsupport.csv_parse(raw_bytes.bytestr(), true) or {
			return vsupport.jmap(), []json2.Any{}, 0, ['Failed to parse data: ${err.msg()}']
		}
		table = parsed
		columns = table.columns.clone()
		rows = table.rows.clone()
	} else if base_type in ['application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'application/vnd.ms-excel'] {
		sheets := vsupport.xlsx_parse_sheets(raw_bytes) or {
			return vsupport.jmap(), []json2.Any{}, 0, ['Failed to parse data: ${err.msg()}']
		}
		first_sheet := sheets.keys()[0]
		rows = sheets[first_sheet]
		if rows.len > 0 {
			columns = rows[0].clone()
			rows = rows[1..].clone()
		}
		table = vsupport.TableData{columns: columns, rows: rows}
	} else if base_type in ['application/json', 'text/json'] {
		decoded := vsupport.decode_json(raw_bytes.bytestr()) or {
			return vsupport.jmap(), []json2.Any{}, 0, ['Failed to parse data: ${err.msg()}']
		}
		// JSON array of records
		mut records := []json2.Any{}
		decoded_any := json2.Any(decoded)
		records = vsupport.arr_from_jv(decoded_any)
		if records.len == 0 && !vsupport.jv_is_null(decoded_any) {
			return vsupport.jmap(), []json2.Any{}, 0, ['Failed to parse data: JSON root is not an array of records.']
		}
		if records.len == 0 {
			return vsupport.jmap(), []json2.Any{}, 0, ['The dataset contains no rows.']
		}
		mut key_set := map[string]bool{}
		for rec in records {
			obj := vsupport.obj_from_jv(rec)
			for k, _ in obj {
				key_set[k] = true
			}
		}
		mut keys := key_set.keys()
		keys.sort()
		columns = keys.clone()
		for rec in records {
			obj := vsupport.obj_from_jv(rec)
			mut row := []string{}
			for k in keys {
				row << jv_to_string(obj[k] or { json2.Any('') })
			}
			rows << row
		}
		table = vsupport.TableData{columns: columns, rows: rows}
	} else {
		parsed := vsupport.csv_parse(raw_bytes.bytestr(), true) or {
			return vsupport.jmap(), []json2.Any{}, 0, ['Failed to parse data: ${err.msg()}']
		}
		table = parsed
		columns = table.columns.clone()
		rows = table.rows.clone()
	}

	row_count := rows.len
	schema_info, schema_issues := vsupport.infer_schema(table)
	issues << schema_issues

	mut sample_rows := []json2.Any{}
	limit := if rows.len < 10 { rows.len } else { 10 }
	for i in 0 .. limit {
		mut rec := vsupport.jmap()
		for c, col in columns {
			val := if c < rows[i].len { rows[i][c] } else { '' }
			rec[col] = json2.Any(val)
		}
		sample_rows << json2.Any(rec)
	}
	return schema_info, sample_rows, row_count, issues
}

fn jv_to_string(v json2.Any) string {
	match v {
		string { return v }
		else { return vsupport.json_to_string(v) }
	}
}

fn parse_script_response(content string) map[string]json2.Any {
	decoded := vsupport.decode_json(content) or {
		return {
			'script':           json2.Any(content)
			'expected_outputs': json2.Any([]json2.Any{})
			'analysis_steps':   json2.Any([]json2.Any{})
			'assumptions':      json2.Any([]json2.Any{})
		}
	}
	return decoded
}

fn optional_text(v json2.Any) string {
	match v {
		string {
			return v.trim_space()
		}
		else { return '' }
	}
}

fn normalise_string_list_any(arr []json2.Any, default []string) []string {
	mut out := []string{}
	for v in arr {
		match v {
			string {
				trimmed := v.trim_space()
				if trimmed != '' {
					out << trimmed
				}
			}
			else {}
		}
	}
	if out.len == 0 && default.len > 0 {
		return default.clone()
	}
	return out
}

fn safe_numeric_value(v f64) ?f64 {
	if !math.is_finite(v) {
		return none
	}
	return v
}
