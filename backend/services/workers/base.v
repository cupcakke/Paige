module workers

import vsupport
import core
import schemas
import backend.services.providers
import json2

pub struct BaseWorker {
pub mut:
	tool_calls []schemas.ToolCallRecord
}

pub fn (mut w BaseWorker) record_tool_call(tool_name string, input_summary ?string, output_summary ?string,
	elapsed_ms ?int, success bool, error ?string, tokens_used ?int, reasoning_trace ?string) {
	w.tool_calls << schemas.ToolCallRecord{
		tool_name: tool_name
		invoked_at: vsupport.now_utc()
		input_summary: input_summary
		output_summary: output_summary
		elapsed_ms: elapsed_ms
		success: success
		error: error
		tokens_used: tokens_used
		reasoning_trace: reasoning_trace
	}
}

pub fn (mut w BaseWorker) llm_call(system_prompt string, user_prompt string, response_format map[string]json2.Any, temperature f64, max_tokens ?int) !(string, int) {
	start := vsupport.monotonic_ms()
	req := schemas.ChatCompletionRequest{
		messages: [
			schemas.ChatMessage{role: 'system', content: json2.Any(system_prompt)}
			schemas.ChatMessage{role: 'user', content: json2.Any(user_prompt)}
		]
		temperature: temperature
		max_tokens: max_tokens or { core.settings().fireworks_max_tokens }
		response_format: response_format
		reasoning_effort: 'max'
		reasoning_history: 'preserved'
	}
	response := providers.routed_chat_completion(req, none) or {
		elapsed := int(vsupport.monotonic_ms() - start)
		w.record_tool_call('llm_chat_completion', "system='${system_prompt[..80]}' user='${user_prompt[..80]}'", none, elapsed, false, err.msg(), none, none)
		return err
	}
	elapsed := int(vsupport.monotonic_ms() - start)
	w.record_tool_call('llm_chat_completion', "system='${system_prompt[..80]}' user='${user_prompt[..80]}'",
		'tokens=${response.usage.total_tokens} finish=${response.finish_reason}', elapsed, true, none, response.usage.total_tokens, response.reasoning_trace)
	return response.content, response.usage.total_tokens
}

pub fn (mut w BaseWorker) execute(worker_input schemas.WorkerInput, run_fn fn (mut w BaseWorker, input schemas.WorkerInput) !schemas.WorkerResult) !schemas.WorkerResult {
	w.tool_calls = []schemas.ToolCallRecord{}
	start := vsupport.monotonic_ms()
	result := run_fn(mut w, worker_input) or {
		elapsed := f64(vsupport.monotonic_ms() - start) / 1000.0
		mut error_details := vsupport.jmap()
		error_details['exception_type'] = json2.Any('WorkerException')
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Worker failed: ${err.msg()}'
			error_code: 'WORKER_UNHANDLED_EXCEPTION'
			error_message: err.msg()
			error_details: error_details
			tool_call_records: w.tool_calls.clone()
			elapsed_seconds: elapsed
			confidence_estimate: 0.0
			resource_usage: schemas.ResourceUsage{elapsed_wall_seconds: elapsed}
		}
	}
	elapsed := f64(vsupport.monotonic_ms() - start) / 1000.0
	mut final := result
	final.elapsed_seconds = elapsed
	mut calls := w.tool_calls.clone()
	calls << result.tool_call_records
	final.tool_call_records = calls
	return final
}
