module schemas

import vsupport
import json2

pub struct ChatMessage {
pub:
	role         string
	content      json2.Any
	name         ?string
	tool_call_id ?string
}

pub fn chat_message_from_json(m map[string]json2.Any) !ChatMessage {
	role := vsupport.jstr(m, 'role')
	vsupport.validate_one_of(role, ['system', 'user', 'assistant', 'tool'], 'role')!
	content := m['content'] or { json2.Any(json2.Null{}) }
	if vsupport.jv_is_null(content) {
		return vsupport.validation_error('content is required')
	}
	mut name := ?string(none)
	name_raw := vsupport.jstr(m, 'name')
	if name_raw != '' {
		name = name_raw
	}
	mut tool_call_id := ?string(none)
	tool_raw := vsupport.jstr(m, 'tool_call_id')
	if tool_raw != '' {
		tool_call_id = tool_raw
	}
	return ChatMessage{
		role: role
		content: content
		name: name
		tool_call_id: tool_call_id
	}
}

pub fn chat_message_to_json(m &ChatMessage) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['role'] = json2.Any(m.role)
	out['content'] = m.content
	if v := m.name {
		out['name'] = json2.Any(v)
	}
	if v := m.tool_call_id {
		out['tool_call_id'] = json2.Any(v)
	}
	return out
}

pub struct TokenUsage {
pub:
	prompt_tokens     int
	completion_tokens int
	total_tokens      int
	cost_usd          ?f64
}

pub fn token_usage_to_json(u &TokenUsage) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['prompt_tokens'] = json2.Any(u.prompt_tokens)
	out['completion_tokens'] = json2.Any(u.completion_tokens)
	out['total_tokens'] = json2.Any(u.total_tokens)
	if v := u.cost_usd {
		out['cost_usd'] = json2.Any(v)
	}
	return out
}

pub struct ProviderChoice {
pub:
	provider      string
	model         string
	routing_reason string
	fallback      bool
}

pub fn provider_choice_to_json(p &ProviderChoice) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['provider'] = json2.Any(p.provider)
	out['model'] = json2.Any(p.model)
	out['routing_reason'] = json2.Any(p.routing_reason)
	out['fallback'] = json2.Any(p.fallback)
	return out
}

pub struct ChatCompletionRequest {
pub:
	messages          []ChatMessage
	reasoning_effort  ?string
	reasoning_history ?string
pub mut:
	model             ?string
	max_tokens        ?int
	temperature       ?f64
	top_k             ?int
	top_p             ?f64
	presence_penalty  ?f64
	frequency_penalty ?f64
	stop              []string
	stream            bool
	response_format   map[string]json2.Any
	tools             []json2.Any
	tool_choice       json2.Any
}

pub struct ChatCompletionResponse {
pub:
	content          string
	reasoning_trace  ?string
	finish_reason    string
	usage            TokenUsage
	provider_choice  ProviderChoice
	model_response_id ?string
	structured_output map[string]json2.Any
	tool_calls       []json2.Any
}

pub struct EmbeddingRequest {
pub:
	input json2.Any
	model ?string
}

pub struct EmbeddingResponse {
pub:
	embeddings      [][]f64
	usage           TokenUsage
	provider_choice ProviderChoice
}
