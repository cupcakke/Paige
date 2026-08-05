module classifier

import vsupport
import core
import models
import schemas
import backend.services
import backend.services.providers
import json2

const approval_trigger_keywords = [
	'create account'
	'sign up'
	'spend money'
	'purchase'
	'buy'
	'send email'
	'send message'
	'post tweet'
	'post to'
	'delete'
	'destroy'
	'drop database'
	'production'
	'deploy to production'
	'alter production'
	'expose private'
	'share credentials'
	'legal'
	'contract'
	'irreversible'
]

const system_prompt = "You are a precise task-classification engine for an autonomous AI platform.\n\nYour role is to analyse the given task and produce a structured classification result.\n\nTask categories:\n- direct_response: Simple questions, definitions, quick calculations - can be answered in one LLM call.\n- information_retrieval: Requires web search, fact-checking, or knowledge lookup.\n- document_analysis: Requires reading, extracting, or summarising uploaded documents.\n- structured_data_processing: Requires parsing/transforming/analysing spreadsheets, CSVs, or databases.\n- software_generation: Requires writing, testing, or debugging a software application.\n- web_interaction: Requires navigating websites, form submission, or scraping.\n- code_execution: Requires running code in a sandbox to compute a result.\n- multimodal_analysis: Requires interpreting images or videos.\n- composite_workflow: Requires multiple of the above in a coordinated pipeline.\n\nExecution tiers:\n- instant: Single LLM call, no tools needed.\n- simple: One-step tool use (single capability invocation).\n- multi_step: A DAG of multiple subtasks with dependencies.\n- supervised: Multi-step but requires explicit user approval before starting.\n\nRisk levels:\n- low: Read-only, no external side-effects, easily reversible.\n- medium: Reads external data, may have minor side-effects.\n- high: Creates or modifies external data, has real-world consequences.\n- critical: Irreversible actions, financial transactions, identity, legal, or infrastructure changes.\n\nUse conservative routing: when in doubt, route to a higher-tier or flag for approval.\nMark requires_approval=true when the task would: create accounts, spend money, send external messages, alter production infrastructure, expose private data, or perform any irreversible action.\n\nReturn a JSON object matching the provided schema exactly."

pub struct ClassifierService {
mut:
	db &vsupport.DbSession = unsafe { nil }
}

pub fn new_classifier_service(db &vsupport.DbSession) &ClassifierService {
	return &ClassifierService{db: db}
}

pub fn (mut s ClassifierService) classify(mut task models.Task, actor_id ?string) !schemas.ClassificationResult {
	core.validate_task_transition(core.task_status_from_value(task.status)!, core.task_status_classifying)!
	task.status = core.task_status_classifying
	event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_STATUS_CHANGED'
		actor_type: 'system'
		actor_id: 'classifier'
		from_status: core.task_status_created
		to_status: core.task_status_classifying
		reason: 'Classification started'
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	input_summary := build_input_summary(task)
	user_content := 'Task title: ${task.title}\n\nTask description: ${task.description or { '(none)' }}\n\nInput summary: ${input_summary}\n\nWorkspace policy: requires_approval=${task.requires_approval}'

	combined_text := (task.title + ' ' + (task.description or { '' })).to_lower()
	mut preemptive_approval := false
	for kw in approval_trigger_keywords {
		if combined_text.contains(kw) {
			preemptive_approval = true
			break
		}
	}

	mut response_format := vsupport.jmap()
	response_format['type'] = json2.Any('json_object')
	response_format['schema'] = json2.Any(classification_schema())
	request := schemas.ChatCompletionRequest{
		messages: [
			schemas.ChatMessage{role: 'system', content: json2.Any(system_prompt)}
			schemas.ChatMessage{role: 'user', content: json2.Any(user_content)}
		]
		response_format: response_format
		reasoning_effort: 'max'
		reasoning_history: 'preserved'
	}

	response := providers.routed_chat_completion(request, none)!

	trace := response.reasoning_trace
	mut metadata := vsupport.jmap()
	metadata['provider'] = json2.Any(response.provider_choice.provider)
	metadata['model'] = json2.Any(response.provider_choice.model)
	metadata['tokens_used'] = json2.Any(response.usage.total_tokens)
	services.persist_reasoning_trace(mut s.db, task.id, trace, 'classifier', task.correlation_id, none, metadata) or {}

	mut raw := vsupport.decode_json(response.content) or {
		return error('Classifier returned non-JSON: ${err.msg()}')
	}

	if preemptive_approval && !vsupport.jbool(raw, 'requires_approval') {
		raw['requires_approval'] = json2.Any(true)
		mut reasons := vsupport.jarr(raw, 'approval_reasons').clone()
		reasons << json2.Any('Heuristic: task text contains potentially irreversible or externally visible action keywords.')
		raw['approval_reasons'] = json2.Any(reasons)
	}

	result := schemas.classification_from_json(raw)!

	task.task_category = result.task_category
	task.confidence_score = result.confidence_score
	task.risk_level = result.risk_level
	task.required_capabilities = result.required_capabilities
	task.estimated_cost_usd = result.estimated_cost_usd
	task.estimated_latency_seconds = result.estimated_latency_seconds
	task.execution_tier = result.execution_tier
	if result.requires_approval {
		task.requires_approval = true
		task.approval_reason = result.approval_reasons.join('; ')
	}

	task.total_tokens_used = (task.total_tokens_used or { 0 }) + response.usage.total_tokens
	task.actual_cost_usd = (task.actual_cost_usd or { 0.0 }) + (response.usage.cost_usd or { 0.0 })

	mut event_metadata := vsupport.jmap()
	event_metadata['task_category'] = json2.Any(result.task_category)
	event_metadata['confidence_score'] = json2.Any(result.confidence_score)
	event_metadata['risk_level'] = json2.Any(result.risk_level)
	event_metadata['execution_tier'] = json2.Any(result.execution_tier)
	event_metadata['requires_approval'] = json2.Any(result.requires_approval)
	event_metadata['tokens_used'] = json2.Any(response.usage.total_tokens)
	classified_event := models.TaskEvent{
		id: vsupport.uuid_v4()
		task_id: task.id
		event_type: 'TASK_CLASSIFIED'
		actor_type: 'system'
		actor_id: 'classifier'
		reason: 'Category=${result.task_category}, tier=${result.execution_tier}, risk=${result.risk_level}'
		event_metadata: event_metadata
		correlation_id: task.correlation_id
		occurred_at: core.now_utc()
	}
	vsupport.db_add(mut s.db, 'task_events', models.event_cols(), classified_event.insert_vals())!
	vsupport.db_flush(mut s.db)!

	return result
}

pub fn build_input_summary(task &models.Task) string {
	refs := task.input_references.clone()
	mut parts := []string{}
	files := vsupport.jarr(refs, 'files')
	if files.len > 0 {
		mut file_list := []string{}
		for f in files {
			obj := vsupport.obj_from_jv(f)
			mut filename := vsupport.jstr(obj, 'original_filename')
			if filename == '' {
				filename = '?'
			}
			mut content_type := vsupport.jstr(obj, 'content_type')
			if content_type == '' {
				content_type = '?'
			}
			file_list << '${filename} (${content_type})'
		}
		parts << 'Uploaded files: ${file_list.join(', ')}'
	}
	urls := vsupport.jarr(refs, 'urls')
	if urls.len > 0 {
		mut url_list := []string{}
		for u in urls {
			match u {
				string { url_list << u }
				else {}
			}
		}
		parts << 'URLs: ${url_list.join(', ')}'
	}
	texts := vsupport.jarr(refs, 'texts')
	if texts.len > 0 {
		mut snippets := []string{}
		for t in texts {
			match t {
				string {
					truncated := if t.len > 100 { t[..100] } else { t }
					snippets << truncated
				}
				else {}
			}
		}
		parts << 'Inline text snippets: ${snippets.join(' | ')}'
	}
	if parts.len == 0 {
		return 'No additional inputs.'
	}
	return parts.join(' | ')
}

fn classification_schema() map[string]json2.Any {
	mut schema := vsupport.jmap()
	schema['type'] = json2.Any('object')
	required := ['task_category', 'confidence_score', 'risk_level', 'required_capabilities', 'estimated_cost_usd', 'estimated_latency_seconds', 'execution_tier', 'reasoning', 'requires_approval', 'approval_reasons']
	mut required_arr := []json2.Any{}
	for r in required {
		required_arr << json2.Any(r)
	}
	schema['required'] = json2.Any(required_arr)
	mut props := vsupport.jmap()
	mut cat_prop := vsupport.jmap()
	cat_prop['type'] = json2.Any('string')
	mut cat_enum := []json2.Any{}
	for c in schemas.classification_categories {
		cat_enum << json2.Any(c)
	}
	cat_prop['enum'] = json2.Any(cat_enum)
	props['task_category'] = json2.Any(cat_prop)
	mut conf_prop := vsupport.jmap()
	conf_prop['type'] = json2.Any('number')
	conf_prop['minimum'] = json2.Any(0.0)
	conf_prop['maximum'] = json2.Any(1.0)
	props['confidence_score'] = json2.Any(conf_prop)
	mut risk_prop := vsupport.jmap()
	risk_prop['type'] = json2.Any('string')
	mut risk_enum := []json2.Any{}
	for r in schemas.classification_risk_levels {
		risk_enum << json2.Any(r)
	}
	risk_prop['enum'] = json2.Any(risk_enum)
	props['risk_level'] = json2.Any(risk_prop)
	mut rc_prop := vsupport.jmap()
	rc_prop['type'] = json2.Any('array')
	mut rc_items := vsupport.jmap()
	rc_items['type'] = json2.Any('string')
	rc_prop['items'] = json2.Any(rc_items)
	props['required_capabilities'] = json2.Any(rc_prop)
	mut cost_prop := vsupport.jmap()
	cost_prop['type'] = json2.Any('number')
	cost_prop['minimum'] = json2.Any(0.0)
	props['estimated_cost_usd'] = json2.Any(cost_prop)
	mut lat_prop := vsupport.jmap()
	lat_prop['type'] = json2.Any('integer')
	lat_prop['minimum'] = json2.Any(0)
	props['estimated_latency_seconds'] = json2.Any(lat_prop)
	mut tier_prop := vsupport.jmap()
	tier_prop['type'] = json2.Any('string')
	mut tier_enum := []json2.Any{}
	for t in schemas.classification_tiers {
		tier_enum << json2.Any(t)
	}
	tier_prop['enum'] = json2.Any(tier_enum)
	props['execution_tier'] = json2.Any(tier_prop)
	mut reason_prop := vsupport.jmap()
	reason_prop['type'] = json2.Any('string')
	props['reasoning'] = json2.Any(reason_prop)
	mut ra_prop := vsupport.jmap()
	ra_prop['type'] = json2.Any('boolean')
	props['requires_approval'] = json2.Any(ra_prop)
	mut ar_prop := vsupport.jmap()
	ar_prop['type'] = json2.Any('array')
	mut ar_items := vsupport.jmap()
	ar_items['type'] = json2.Any('string')
	ar_prop['items'] = json2.Any(ar_items)
	props['approval_reasons'] = json2.Any(ar_prop)
	schema['properties'] = json2.Any(props)
	schema['additionalProperties'] = json2.Any(false)
	return schema
}
