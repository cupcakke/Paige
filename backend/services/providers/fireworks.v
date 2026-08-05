module providers

import vsupport
import core
import schemas
import json2
import time

const prompt_cost_per_1k = 0.0009

const completion_cost_per_1k = 0.0009

pub fn compute_cost(prompt_tokens int, completion_tokens int) f64 {
	return f64(prompt_tokens) * prompt_cost_per_1k / 1000.0 + f64(completion_tokens) * completion_cost_per_1k / 1000.0
}

fn is_retryable_status(status int) bool {
	return status == 429 || status == 500 || status == 502 || status == 503 || status == 504
}

fn extract_reasoning_trace(body map[string]json2.Any, choice map[string]json2.Any, message map[string]json2.Any) ?string {
	candidates := [
		message['reasoning_content'] or { json2.Any(json2.Null{}) }
		message['reasoning'] or { json2.Any(json2.Null{}) }
		choice['reasoning_content'] or { json2.Any(json2.Null{}) }
		choice['reasoning'] or { json2.Any(json2.Null{}) }
		body['reasoning_content'] or { json2.Any(json2.Null{}) }
		body['reasoning'] or { json2.Any(json2.Null{}) }
	]
	for value in candidates {
		if vsupport.jv_is_null(value) {
			continue
		}
		match value {
			string { return value }
			else { return vsupport.json_to_string(value) }
		}
	}
	return none
}

pub struct FireworksProvider {
pub mut:
	base_url      string
	default_model string
	timeout_s     int
	client        ?vsupport.HttpJsonClient
	closed        bool
}

pub fn new_fireworks_provider() &FireworksProvider {
	return &FireworksProvider{
		base_url: core.settings().fireworks_api_base_url.trim_right('/')
		default_model: core.settings().fireworks_default_model
		timeout_s: core.settings().fireworks_request_timeout
	}
}

pub fn (p &FireworksProvider) provider_name() string {
	return 'fireworks'
}

fn (p &FireworksProvider) get_client() !&vsupport.HttpJsonClient {
	if !core.settings().ai_provider_enabled() {
		return provider_error('AI inference is not configured. Add FIREWORKS_API_KEY before submitting tasks that require model execution.', 'fireworks', none, false)
	}
	mut headers := map[string]string{}
	headers['Authorization'] = 'Bearer ${core.settings().fireworks_api_key}'
	headers['Accept'] = 'application/json'
	headers['Content-Type'] = 'application/json'
	return vsupport.new_http_json_client(p.base_url, headers, p.timeout_s)
}

pub fn (mut p FireworksProvider) close() {
	p.closed = true
}

pub fn build_payload(request schemas.ChatCompletionRequest, default_max_tokens int) map[string]json2.Any {
	s := core.settings()
	mut model := request.model
	if model == none {
		model = s.fireworks_default_model
	}
	mut max_tokens := request.max_tokens
	if max_tokens == none {
		max_tokens = s.fireworks_max_tokens
	}
	mut top_k := request.top_k
	if top_k == none {
		top_k = s.fireworks_top_k
	}
	mut presence_penalty := request.presence_penalty
	if presence_penalty == none {
		presence_penalty = s.fireworks_presence_penalty
	}
	mut frequency_penalty := request.frequency_penalty
	if frequency_penalty == none {
		frequency_penalty = s.fireworks_frequency_penalty
	}
	mut reasoning_effort := request.reasoning_effort
	if reasoning_effort == none {
		reasoning_effort = s.fireworks_reasoning_effort
	}
	mut reasoning_history := request.reasoning_history
	if reasoning_history == none {
		reasoning_history = s.fireworks_reasoning_history
	}
	model_value := model or { '' }
	max_tokens_value := max_tokens or { 0 }
	top_k_value := top_k or { 0 }
	presence_penalty_value := presence_penalty or { 0.0 }
	frequency_penalty_value := frequency_penalty or { 0.0 }
	reasoning_effort_value := reasoning_effort or { '' }
	reasoning_history_value := reasoning_history or { '' }
	mut payload := vsupport.jmap()
	vsupport.jobj_set_str(mut payload, 'model', model_value)
	vsupport.jobj_set_int(mut payload, 'max_tokens', max_tokens_value)
	mut messages := []json2.Any{}
	for m in request.messages {
		messages << json2.Any(schemas.chat_message_to_json(&m))
	}
	payload['messages'] = json2.Any(messages)
	vsupport.jobj_set_int(mut payload, 'top_k', top_k_value)
	vsupport.jobj_set_f64(mut payload, 'presence_penalty', presence_penalty_value)
	vsupport.jobj_set_f64(mut payload, 'frequency_penalty', frequency_penalty_value)
	vsupport.jobj_set_str(mut payload, 'reasoning_effort', reasoning_effort_value)
	vsupport.jobj_set_str(mut payload, 'reasoning_history', reasoning_history_value)
	if t := request.temperature {
		payload['temperature'] = json2.Any(t)
	}
	if t := request.top_p {
		payload['top_p'] = json2.Any(t)
	}
	if request.stop.len > 0 {
		payload['stop'] = json2.Any(vsupport.strings_to_any(request.stop))
	}
	if request.stream {
		payload['stream'] = json2.Any(true)
	}
	if request.response_format.len > 0 {
		payload['response_format'] = json2.Any(request.response_format)
	}
	if request.tools.len > 0 {
		payload['tools'] = json2.Any(request.tools)
	}
	if !vsupport.jv_is_null(request.tool_choice) {
		payload['tool_choice'] = request.tool_choice
	}
	return payload
}

pub fn parse_error_body(resp vsupport.HttpJsonResp) ProviderError {
	retryable := is_retryable_status(resp.status)
	mut message := resp.text
	obj := vsupport.obj_from_jv(resp.body)
	if obj.len > 0 {
		err_obj := vsupport.jobj(obj, 'error')
		if err_obj.len > 0 {
			msg := vsupport.jstr(err_obj, 'message')
			if msg != '' {
				message = msg
			}
		}
	}
	return provider_error(message, 'fireworks', resp.status, retryable)
}

pub fn (mut p FireworksProvider) chat_completion(request schemas.ChatCompletionRequest) !schemas.ChatCompletionResponse {
	payload := build_payload(request, core.settings().fireworks_max_tokens)
	client := p.get_client()!

	mut last_err := error('')
	max_retries := core.settings().fireworks_max_retries
	min_wait := core.settings().fireworks_retry_min_wait
	max_wait := core.settings().fireworks_retry_max_wait

	for attempt in 0 .. max_retries {
		resp := client.post_json('/chat/completions', payload) or {
			last_err = provider_error('Network error: ${err.msg()}', 'fireworks', none, true)
			if attempt + 1 < max_retries {
				wait := retry_wait(attempt, min_wait, max_wait)
				time.sleep(time.Duration(wait) * time.second)
				continue
			}
			return last_err
		}
		if resp.status != 200 {
			perr := parse_error_body(resp)
			if perr.retryable && attempt + 1 < max_retries {
				wait := retry_wait(attempt, min_wait, max_wait)
				time.sleep(time.Duration(wait) * time.second)
				continue
			}
			return perr
		}
		return parse_chat_response(request, resp)!
	}
	return last_err
}

fn retry_wait(attempt int, min_wait int, max_wait int) int {
	exponential := min_wait * (1 << u32(attempt))
	if exponential > max_wait {
		return max_wait
	}
	return exponential
}

fn parse_chat_response(request schemas.ChatCompletionRequest, resp vsupport.HttpJsonResp) !schemas.ChatCompletionResponse {
	body := vsupport.obj_from_jv(resp.body)
	choices := vsupport.jarr(body, 'choices')
	if choices.len == 0 {
		return error('fireworks: response contained no choices')
	}
	choice := vsupport.jarr_obj(choices, 0)
	message := vsupport.jobj(choice, 'message')
	content := vsupport.jstr(message, 'content')
	reasoning_trace := extract_reasoning_trace(body, choice, message)
	mut finish_reason := vsupport.jstr(choice, 'finish_reason')
	if finish_reason == '' {
		finish_reason = 'stop'
	}
	raw_usage := vsupport.jobj(body, 'usage')
	prompt_tokens := vsupport.jint(raw_usage, 'prompt_tokens')
	completion_tokens := vsupport.jint(raw_usage, 'completion_tokens')
	usage := schemas.TokenUsage{
		prompt_tokens: prompt_tokens
		completion_tokens: completion_tokens
		total_tokens: prompt_tokens + completion_tokens
		cost_usd: compute_cost(prompt_tokens, completion_tokens)
	}
	mut structured := vsupport.jmap()
	if request.response_format.len > 0 && content != '' {
		decoded := vsupport.decode_json(content) or { vsupport.jmap() }
		structured = decoded.clone()
	}
	tool_calls := vsupport.jarr(message, 'tool_calls')
	return schemas.ChatCompletionResponse{
		content: content
		reasoning_trace: reasoning_trace
		finish_reason: finish_reason
		usage: usage
		provider_choice: schemas.ProviderChoice{
			provider: 'fireworks'
			model: vsupport.jstr(body, 'model')
			routing_reason: 'default_provider'
			fallback: false
		}
		model_response_id: vsupport.jstr(body, 'id')
		structured_output: structured
		tool_calls: tool_calls
	}
}

pub fn (mut p FireworksProvider) chat_completion_stream(request schemas.ChatCompletionRequest) ![]string {
	mut req := request
	req.stream = true
	payload := build_payload(req, core.settings().fireworks_max_tokens)
	client := p.get_client()!
	resp := client.post_json('/chat/completions', payload)!
	if resp.status != 200 {
		return parse_error_body(resp)
	}
	// The provider stream is buffered and yielded line by line, preserving
	// the semantics of the streaming endpoint.
	mut chunks := []string{}
	for line in resp.text.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed == '' || !trimmed.starts_with('data:') {
			continue
		}
		data_str := trimmed['data:'.len..].trim_space()
		if data_str == '[DONE]' {
			break
		}
		data := vsupport.decode_json_any(data_str) or { continue }
		obj := vsupport.obj_from_jv(data)
		choices := vsupport.jarr(obj, 'choices')
		if choices.len == 0 {
			continue
		}
		choice := vsupport.jarr_obj(choices, 0)
		delta := vsupport.jobj(choice, 'delta')
		chunk := vsupport.jstr(delta, 'content')
		if chunk != '' {
			chunks << chunk
		}
	}
	return chunks
}

pub fn (mut p FireworksProvider) embeddings(request schemas.EmbeddingRequest) !schemas.EmbeddingResponse {
	model := request.model or { 'nomic-ai/nomic-embed-text-v1.5' }
	mut inputs := []json2.Any{}
	match request.input {
		string {
			inputs << json2.Any(request.input)
		}
		[]json2.Any {
			inputs = request.input.clone()
		}
		else {
			inputs << json2.Any('')
		}
	}
	client := p.get_client()!
	mut payload := vsupport.jmap()
	payload['model'] = json2.Any(model)
	payload['input'] = json2.Any(inputs)
	resp := client.post_json('/embeddings', payload)!
	if resp.status != 200 {
		return parse_error_body(resp)
	}
	body := vsupport.obj_from_jv(resp.body)
	data := vsupport.jarr(body, 'data')
	mut embeddings := [][]f64{}
	for item in data {
		item_obj := vsupport.obj_from_jv(item)
		vec := vsupport.jarr(item_obj, 'embedding')
		mut row := []f64{}
		for v in vec {
			match v {
				f64 { row << v }
				f32 { row << f64(v) }
				int { row << f64(v) }
				i64 { row << f64(v) }
				else {}
			}
		}
		embeddings << row
	}
	raw_usage := vsupport.jobj(body, 'usage')
	prompt_tokens := vsupport.jint(raw_usage, 'prompt_tokens')
	usage := schemas.TokenUsage{
		prompt_tokens: prompt_tokens
		completion_tokens: 0
		total_tokens: prompt_tokens
	}
	return schemas.EmbeddingResponse{
		embeddings: embeddings
		usage: usage
		provider_choice: schemas.ProviderChoice{
			provider: 'fireworks'
			model: model
			routing_reason: 'embedding_request'
			fallback: false
		}
	}
}

pub fn (mut p FireworksProvider) check_health() bool {
	client := p.get_client() or { return false }
	resp := client.get('/models') or { return false }
	return resp.status == 200
}
