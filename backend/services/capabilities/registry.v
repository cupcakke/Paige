module capabilities

import vsupport
import json2

pub const research = 'research'

pub const document_extraction = 'document_extraction'

pub const browser_automation = 'browser_automation'

pub const data_analysis = 'data_analysis'

pub const code_generation = 'code_generation'

pub const code_execution = 'code_execution'

pub const multimodal_analysis = 'multimodal_analysis'

pub const verification = 'verification'

pub const synthesis = 'synthesis'

pub fn all_capability_classes() []string {
	return [research, document_extraction, browser_automation, data_analysis, code_generation, code_execution, multimodal_analysis, verification, synthesis]
}

pub fn get_capability_definition(capability_class string) !map[string]json2.Any {
	registry := capability_registry()
	if defn := registry[capability_class] {
		return vsupport.obj_from_jv(defn)
	}
	return error("Unknown capability class: '${capability_class}'. Valid classes: ${all_capability_classes()}")
}

pub fn list_capability_definitions() map[string]json2.Any {
	return capability_registry()
}

pub fn get_input_schema(capability_class string) !map[string]json2.Any {
	defn := get_capability_definition(capability_class)!
	return vsupport.jobj(defn, 'input_schema')
}

pub fn get_output_schema(capability_class string) !map[string]json2.Any {
	defn := get_capability_definition(capability_class)!
	return vsupport.jobj(defn, 'output_schema')
}

pub fn capability_requires_approval(capability_class string) !bool {
	defn := get_capability_definition(capability_class)!
	return vsupport.jbool(defn, 'requires_approval')
}

pub fn get_risk_class(capability_class string) !string {
	defn := get_capability_definition(capability_class)!
	return vsupport.jstr(defn, 'risk_class')
}

fn str_arr(arr []string) json2.Any {
	mut out := []json2.Any{}
	for v in arr {
		out << json2.Any(v)
	}
	return json2.Any(out)
}

fn capability_registry() map[string]json2.Any {
	mut registry := vsupport.jmap()

	mut research_def := vsupport.jmap()
	research_def['name'] = json2.Any(research)
	research_def['version'] = json2.Any('1.0.0')
	research_def['display_name'] = json2.Any('Web Research')
	research_def['description'] = json2.Any('Search the web, retrieve and extract content from URLs, deduplicate sources, and produce cross-verified factual summaries.')
	research_def['risk_class'] = json2.Any('medium')
	research_def['requires_approval'] = json2.Any(false)
	research_def['max_concurrent_global'] = json2.Any(16)
	research_def['max_concurrent_per_tenant'] = json2.Any(4)
	research_def['max_concurrent_per_task'] = json2.Any(2)
	research_def['allowed_network_destinations'] = str_arr(['*'])
	mut research_input := vsupport.jmap()
	research_input['type'] = json2.Any('object')
	mut research_input_req := []json2.Any{}
	research_input_req << json2.Any('query')
	research_input['required'] = json2.Any(research_input_req)
	mut research_props := vsupport.jmap()
	mut q_prop := vsupport.jmap()
	q_prop['type'] = json2.Any('string')
	q_prop['description'] = json2.Any('Search query')
	research_props['query'] = json2.Any(q_prop)
	mut ms_prop := vsupport.jmap()
	ms_prop['type'] = json2.Any('integer')
	ms_prop['minimum'] = json2.Any(1)
	ms_prop['maximum'] = json2.Any(20)
	ms_prop['default'] = json2.Any(5)
	research_props['max_sources'] = json2.Any(ms_prop)
	mut cv_prop := vsupport.jmap()
	cv_prop['type'] = json2.Any('boolean')
	cv_prop['default'] = json2.Any(false)
	research_props['require_cross_verification'] = json2.Any(cv_prop)
	research_input['properties'] = json2.Any(research_props)
	research_def['input_schema'] = json2.Any(research_input)
	mut research_output := vsupport.jmap()
	research_output['type'] = json2.Any('object')
	mut research_out_req := []json2.Any{}
	research_out_req << json2.Any('sources')
	research_out_req << json2.Any('summary')
	research_output['required'] = json2.Any(research_out_req)
	mut research_out_props := vsupport.jmap()
	mut sources_prop := vsupport.jmap()
	sources_prop['type'] = json2.Any('array')
	mut source_item := vsupport.jmap()
	source_item['type'] = json2.Any('object')
	mut source_item_req := []json2.Any{}
	source_item_req << json2.Any('url')
	source_item_req << json2.Any('title')
	source_item_req << json2.Any('content_hash')
	source_item['required'] = json2.Any(source_item_req)
	mut source_props := vsupport.jmap()
	source_props['url'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	source_props['title'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	source_props['extracted_text'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	source_props['content_hash'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	source_props['retrieval_timestamp'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	source_props['confidence'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('number')))
	source_item['properties'] = json2.Any(source_props)
	sources_prop['items'] = json2.Any(source_item)
	research_out_props['sources'] = json2.Any(sources_prop)
	research_out_props['summary'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	research_out_props['claims'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	research_output['properties'] = json2.Any(research_out_props)
	research_def['output_schema'] = json2.Any(research_output)
	registry[research] = json2.Any(research_def)

	mut doc_def := vsupport.jmap()
	doc_def['name'] = json2.Any(document_extraction)
	doc_def['version'] = json2.Any('1.0.0')
	doc_def['display_name'] = json2.Any('Document Extraction')
	doc_def['description'] = json2.Any('Extract text, structure, tables, and metadata from uploaded documents.')
	doc_def['risk_class'] = json2.Any('low')
	doc_def['requires_approval'] = json2.Any(false)
	doc_def['max_concurrent_global'] = json2.Any(16)
	doc_def['max_concurrent_per_tenant'] = json2.Any(8)
	doc_def['max_concurrent_per_task'] = json2.Any(4)
	doc_def['allowed_filesystem_paths'] = str_arr(['/tmp/agentos'])
	mut doc_input := vsupport.jmap()
	doc_input['type'] = json2.Any('object')
	mut doc_input_req := []json2.Any{}
	doc_input_req << json2.Any('storage_key')
	doc_input['required'] = json2.Any(doc_input_req)
	mut doc_props := vsupport.jmap()
	doc_props['storage_key'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	doc_props['content_type'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	doc_props['extract_tables'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('boolean'), json2.Any('default'), json2.Any(true)))
	doc_props['extract_images'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('boolean'), json2.Any('default'), json2.Any(false)))
	doc_input['properties'] = json2.Any(doc_props)
	doc_def['input_schema'] = json2.Any(doc_input)
	mut doc_output := vsupport.jmap()
	doc_output['type'] = json2.Any('object')
	mut doc_out_req := []json2.Any{}
	doc_out_req << json2.Any('text')
	doc_output['required'] = json2.Any(doc_out_req)
	mut doc_out_props := vsupport.jmap()
	doc_out_props['text'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	doc_out_props['page_count'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer')))
	doc_out_props['tables'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	doc_out_props['metadata'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('object')))
	doc_output['properties'] = json2.Any(doc_out_props)
	doc_def['output_schema'] = json2.Any(doc_output)
	registry[document_extraction] = json2.Any(doc_def)

	mut browser_def := vsupport.jmap()
	browser_def['name'] = json2.Any(browser_automation)
	browser_def['version'] = json2.Any('1.0.0')
	browser_def['display_name'] = json2.Any('Browser Automation')
	browser_def['description'] = json2.Any('Navigate websites, read rendered content, click, scroll, capture screenshots. Requires approval for form submission, purchases, or logins.')
	browser_def['risk_class'] = json2.Any('high')
	browser_def['requires_approval'] = json2.Any(false)
	browser_def['max_concurrent_global'] = json2.Any(4)
	browser_def['max_concurrent_per_tenant'] = json2.Any(2)
	browser_def['max_concurrent_per_task'] = json2.Any(1)
	browser_def['allowed_network_destinations'] = str_arr(['*'])
	mut browser_input := vsupport.jmap()
	browser_input['type'] = json2.Any('object')
	mut browser_input_req := []json2.Any{}
	browser_input_req << json2.Any('url')
	browser_input_req << json2.Any('actions')
	browser_input['required'] = json2.Any(browser_input_req)
	mut browser_props := vsupport.jmap()
	browser_props['url'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mut actions_prop := vsupport.jmap()
	actions_prop['type'] = json2.Any('array')
	mut action_item := vsupport.jmap()
	action_item['type'] = json2.Any('object')
	mut action_item_req := []json2.Any{}
	action_item_req << json2.Any('action_type')
	action_item['required'] = json2.Any(action_item_req)
	mut action_props := vsupport.jmap()
	mut at_prop := vsupport.jmap()
	at_prop['type'] = json2.Any('string')
	mut at_enum := []json2.Any{}
	for v in ['navigate', 'read_content', 'click', 'scroll', 'screenshot', 'extract_text', 'download'] {
		at_enum << json2.Any(v)
	}
	at_prop['enum'] = json2.Any(at_enum)
	action_props['action_type'] = json2.Any(at_prop)
	action_props['selector'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	action_props['value'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	action_item['properties'] = json2.Any(action_props)
	actions_prop['items'] = json2.Any(action_item)
	browser_props['actions'] = json2.Any(actions_prop)
	browser_input['properties'] = json2.Any(browser_props)
	browser_def['input_schema'] = json2.Any(browser_input)
	mut browser_output := vsupport.jmap()
	browser_output['type'] = json2.Any('object')
	mut browser_out_req := []json2.Any{}
	browser_out_req << json2.Any('action_log')
	browser_output['required'] = json2.Any(browser_out_req)
	mut browser_out_props := vsupport.jmap()
	browser_out_props['action_log'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	browser_out_props['final_url'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	browser_out_props['page_content'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	browser_out_props['screenshot_keys'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	browser_out_props['downloaded_file_keys'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	browser_output['properties'] = json2.Any(browser_out_props)
	browser_def['output_schema'] = json2.Any(browser_output)
	registry[browser_automation] = json2.Any(browser_def)

	mut data_def := vsupport.jmap()
	data_def['name'] = json2.Any(data_analysis)
	data_def['version'] = json2.Any('1.0.0')
	data_def['display_name'] = json2.Any('Data Analysis')
	data_def['description'] = json2.Any('Load structured data formats, infer schemas, run analysis, produce CSV/XLSX/HTML/chart deliverables.')
	data_def['risk_class'] = json2.Any('low')
	data_def['requires_approval'] = json2.Any(false)
	data_def['max_concurrent_global'] = json2.Any(8)
	data_def['max_concurrent_per_tenant'] = json2.Any(4)
	data_def['max_concurrent_per_task'] = json2.Any(2)
	data_def['allowed_filesystem_paths'] = str_arr(['/tmp/agentos'])
	mut data_input := vsupport.jmap()
	data_input['type'] = json2.Any('object')
	mut data_input_req := []json2.Any{}
	data_input_req << json2.Any('storage_key')
	data_input_req << json2.Any('analysis_objective')
	data_input['required'] = json2.Any(data_input_req)
	mut data_props := vsupport.jmap()
	data_props['storage_key'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	data_props['content_type'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	data_props['analysis_objective'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mut of_prop := vsupport.jmap()
	of_prop['type'] = json2.Any('array')
	mut of_enum := []json2.Any{}
	for v in ['csv', 'xlsx', 'html', 'chart', 'markdown'] {
		of_enum << json2.Any(v)
	}
	of_prop['items'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string'), json2.Any('enum'), json2.Any(of_enum)))
	data_props['output_formats'] = json2.Any(of_prop)
	data_input['properties'] = json2.Any(data_props)
	data_def['input_schema'] = json2.Any(data_input)
	mut data_output := vsupport.jmap()
	data_output['type'] = json2.Any('object')
	mut data_out_req := []json2.Any{}
	data_out_req << json2.Any('summary')
	data_output['required'] = json2.Any(data_out_req)
	mut data_out_props := vsupport.jmap()
	data_out_props['summary'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	data_out_props['output_keys'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	data_out_props['schema_inferred'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('object')))
	data_out_props['row_count'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer')))
	data_out_props['issues'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	data_output['properties'] = json2.Any(data_out_props)
	data_def['output_schema'] = json2.Any(data_output)
	registry[data_analysis] = json2.Any(data_def)

	mut code_gen_def := vsupport.jmap()
	code_gen_def['name'] = json2.Any(code_generation)
	code_gen_def['version'] = json2.Any('1.0.0')
	code_gen_def['display_name'] = json2.Any('Code Generation')
	code_gen_def['description'] = json2.Any('Convert a software-oriented subtask into complete source files, tests, and build artifacts.')
	code_gen_def['risk_class'] = json2.Any('medium')
	code_gen_def['requires_approval'] = json2.Any(true)
	code_gen_def['max_concurrent_global'] = json2.Any(8)
	code_gen_def['max_concurrent_per_tenant'] = json2.Any(2)
	code_gen_def['max_concurrent_per_task'] = json2.Any(1)
	code_gen_def['allowed_filesystem_paths'] = str_arr(['/tmp/agentos'])
	mut cg_input := vsupport.jmap()
	cg_input['type'] = json2.Any('object')
	mut cg_input_req := []json2.Any{}
	cg_input_req << json2.Any('specification')
	cg_input['required'] = json2.Any(cg_input_req)
	mut cg_props := vsupport.jmap()
	cg_props['specification'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	cg_props['language'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	cg_props['framework'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	cg_props['acceptance_criteria'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	cg_input['properties'] = json2.Any(cg_props)
	code_gen_def['input_schema'] = json2.Any(cg_input)
	mut cg_output := vsupport.jmap()
	cg_output['type'] = json2.Any('object')
	mut cg_out_req := []json2.Any{}
	cg_out_req << json2.Any('files')
	cg_output['required'] = json2.Any(cg_out_req)
	mut cg_out_props := vsupport.jmap()
	cg_out_props['files'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	cg_out_props['test_results'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('object')))
	cg_out_props['build_log'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	cg_out_props['lint_report'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	cg_output['properties'] = json2.Any(cg_out_props)
	code_gen_def['output_schema'] = json2.Any(cg_output)
	registry[code_generation] = json2.Any(code_gen_def)

	mut code_exec_def := vsupport.jmap()
	code_exec_def['name'] = json2.Any(code_execution)
	code_exec_def['version'] = json2.Any('1.0.0')
	code_exec_def['display_name'] = json2.Any('Secure Code Execution')
	code_exec_def['description'] = json2.Any('Run code in an ephemeral isolated sandbox with resource limits. Captures stdout/stderr, exit code, and generated artifacts.')
	code_exec_def['risk_class'] = json2.Any('high')
	code_exec_def['requires_approval'] = json2.Any(false)
	code_exec_def['max_concurrent_global'] = json2.Any(4)
	code_exec_def['max_concurrent_per_tenant'] = json2.Any(2)
	code_exec_def['max_concurrent_per_task'] = json2.Any(1)
	code_exec_def['allowed_filesystem_paths'] = str_arr(['/tmp/agentos'])
	mut ce_input := vsupport.jmap()
	ce_input['type'] = json2.Any('object')
	mut ce_input_req := []json2.Any{}
	ce_input_req << json2.Any('code')
	ce_input_req << json2.Any('language')
	ce_input['required'] = json2.Any(ce_input_req)
	mut ce_props := vsupport.jmap()
	ce_props['code'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mut lang_prop := vsupport.jmap()
	lang_prop['type'] = json2.Any('string')
	mut lang_enum := []json2.Any{}
	for v in ['python', 'javascript', 'bash', 'r'] {
		lang_enum << json2.Any(v)
	}
	lang_prop['enum'] = json2.Any(lang_enum)
	ce_props['language'] = json2.Any(lang_prop)
	ce_props['input_files'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	ce_props['timeout_seconds'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer'), json2.Any('maximum'), json2.Any(300)))
	ce_props['memory_limit_mb'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer'), json2.Any('maximum'), json2.Any(512)))
	ce_input['properties'] = json2.Any(ce_props)
	code_exec_def['input_schema'] = json2.Any(ce_input)
	mut ce_output := vsupport.jmap()
	ce_output['type'] = json2.Any('object')
	mut ce_out_req := []json2.Any{}
	ce_out_req << json2.Any('exit_code')
	ce_out_req << json2.Any('stdout')
	ce_output['required'] = json2.Any(ce_out_req)
	mut ce_out_props := vsupport.jmap()
	ce_out_props['exit_code'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer')))
	ce_out_props['stdout'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	ce_out_props['stderr'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	ce_out_props['elapsed_seconds'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('number')))
	ce_out_props['output_file_keys'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	ce_out_props['completion_manifest'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('object')))
	ce_output['properties'] = json2.Any(ce_out_props)
	code_exec_def['output_schema'] = json2.Any(ce_output)
	registry[code_execution] = json2.Any(code_exec_def)

	mut mm_def := vsupport.jmap()
	mm_def['name'] = json2.Any(multimodal_analysis)
	mm_def['version'] = json2.Any('1.0.0')
	mm_def['display_name'] = json2.Any('Multimodal Analysis')
	mm_def['description'] = json2.Any('Analyse images and videos, extract observable attributes, perform OCR, detect objects and temporal events.')
	mm_def['risk_class'] = json2.Any('medium')
	mm_def['requires_approval'] = json2.Any(false)
	mm_def['max_concurrent_global'] = json2.Any(4)
	mm_def['max_concurrent_per_tenant'] = json2.Any(2)
	mm_def['max_concurrent_per_task'] = json2.Any(1)
	mut mm_input := vsupport.jmap()
	mm_input['type'] = json2.Any('object')
	mut mm_input_req := []json2.Any{}
	mm_input_req << json2.Any('storage_key')
	mm_input_req << json2.Any('content_type')
	mm_input['required'] = json2.Any(mm_input_req)
	mut mm_props := vsupport.jmap()
	mm_props['storage_key'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mm_props['content_type'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mm_props['analysis_objective'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	mm_props['frame_sample_rate'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('integer')))
	mm_input['properties'] = json2.Any(mm_props)
	mm_def['input_schema'] = json2.Any(mm_input)
	mut mm_output := vsupport.jmap()
	mm_output['type'] = json2.Any('object')
	mut mm_out_req := []json2.Any{}
	mm_out_req << json2.Any('observations')
	mm_output['required'] = json2.Any(mm_out_req)
	mut mm_out_props := vsupport.jmap()
	mm_out_props['observations'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	mm_out_props['ocr_results'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	mm_out_props['temporal_events'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	mm_out_props['object_references'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	mm_out_props['confidence'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('number')))
	mm_output['properties'] = json2.Any(mm_out_props)
	mm_def['output_schema'] = json2.Any(mm_output)
	registry[multimodal_analysis] = json2.Any(mm_def)

	mut ver_def := vsupport.jmap()
	ver_def['name'] = json2.Any(verification)
	ver_def['version'] = json2.Any('1.0.0')
	ver_def['display_name'] = json2.Any('Result Verification')
	ver_def['description'] = json2.Any('Validate the output of a predecessor subtask against its acceptance criteria and produce a structured validation report.')
	ver_def['risk_class'] = json2.Any('low')
	ver_def['requires_approval'] = json2.Any(false)
	ver_def['max_concurrent_global'] = json2.Any(16)
	ver_def['max_concurrent_per_tenant'] = json2.Any(8)
	ver_def['max_concurrent_per_task'] = json2.Any(4)
	mut ver_input := vsupport.jmap()
	ver_input['type'] = json2.Any('object')
	mut ver_input_req := []json2.Any{}
	ver_input_req << json2.Any('subtask_id')
	ver_input_req << json2.Any('result_key')
	ver_input_req << json2.Any('acceptance_criteria')
	ver_input['required'] = json2.Any(ver_input_req)
	mut ver_props := vsupport.jmap()
	ver_props['subtask_id'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	ver_props['result_key'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	ver_props['acceptance_criteria'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	ver_props['confidence_threshold'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('number')))
	ver_input['properties'] = json2.Any(ver_props)
	ver_def['input_schema'] = json2.Any(ver_input)
	mut ver_output := vsupport.jmap()
	ver_output['type'] = json2.Any('object')
	mut ver_out_req := []json2.Any{}
	ver_out_req << json2.Any('passed')
	ver_out_req << json2.Any('checks')
	ver_output['required'] = json2.Any(ver_out_req)
	mut ver_out_props := vsupport.jmap()
	ver_out_props['passed'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('boolean')))
	ver_out_props['checks'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	ver_out_props['repair_recommendation'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	ver_out_props['confidence'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('number')))
	ver_output['properties'] = json2.Any(ver_out_props)
	ver_def['output_schema'] = json2.Any(ver_output)
	registry[verification] = json2.Any(ver_def)

	mut syn_def := vsupport.jmap()
	syn_def['name'] = json2.Any(synthesis)
	syn_def['version'] = json2.Any('1.0.0')
	syn_def['display_name'] = json2.Any('Result Synthesis')
	syn_def['description'] = json2.Any('Aggregate validated outputs from all predecessor subtasks into a final coherent deliverable with inline citations.')
	syn_def['risk_class'] = json2.Any('low')
	syn_def['requires_approval'] = json2.Any(false)
	syn_def['max_concurrent_global'] = json2.Any(8)
	syn_def['max_concurrent_per_tenant'] = json2.Any(4)
	syn_def['max_concurrent_per_task'] = json2.Any(1)
	mut syn_input := vsupport.jmap()
	syn_input['type'] = json2.Any('object')
	mut syn_input_req := []json2.Any{}
	syn_input_req << json2.Any('subtask_results')
	syn_input_req << json2.Any('output_formats')
	syn_input['required'] = json2.Any(syn_input_req)
	mut syn_props := vsupport.jmap()
	syn_props['subtask_results'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	syn_props['output_formats'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	syn_props['task_objective'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	syn_input['properties'] = json2.Any(syn_props)
	syn_def['input_schema'] = json2.Any(syn_input)
	mut syn_output := vsupport.jmap()
	syn_output['type'] = json2.Any('object')
	mut syn_out_req := []json2.Any{}
	syn_out_req << json2.Any('artifacts')
	syn_out_req << json2.Any('manifest')
	syn_output['required'] = json2.Any(syn_out_req)
	mut syn_out_props := vsupport.jmap()
	syn_out_props['artifacts'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	syn_out_props['manifest'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('object')))
	syn_out_props['summary'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('string')))
	syn_out_props['citations'] = json2.Any(vsupport.jmap(json2.Any('type'), json2.Any('array')))
	syn_output['properties'] = json2.Any(syn_out_props)
	syn_def['output_schema'] = json2.Any(syn_output)
	registry[synthesis] = json2.Any(syn_def)

	return registry
}
