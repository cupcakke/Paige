module providers

import vsupport
import schemas
import json2

pub struct ProviderError {
pub:
	message    string
	provider   string
	status_code ?int
	retryable  bool
}

pub fn (e ProviderError) msg() string {
	return e.message
}

pub fn (e ProviderError) code() int {
	return 0
}

pub struct BaseProvider {}

pub fn provider_error(message string, provider string, status_code ?int, retryable bool) ProviderError {
	return ProviderError{
		message: message
		provider: provider
		status_code: status_code
		retryable: retryable
	}
}

pub fn (p &BaseProvider) provider_name() string {
	return 'base'
}

pub fn (p &BaseProvider) chat_completion(request schemas.ChatCompletionRequest) !schemas.ChatCompletionResponse {
	return error('chat_completion is not implemented by this provider')
}

pub fn (p &BaseProvider) chat_completion_stream(request schemas.ChatCompletionRequest) ![]string {
	return error('chat_completion_stream is not implemented by this provider')
}

pub fn (p &BaseProvider) structured_output(request schemas.ChatCompletionRequest, schema map[string]json2.Any) !schemas.ChatCompletionResponse {
	mut req := request
	mut rf := vsupport.jmap()
	rf['type'] = json2.Any('json_object')
	rf['schema'] = json2.Any(schema)
	req.response_format = rf.clone()
	return p.chat_completion(req)
}

pub fn (p &BaseProvider) embeddings(request schemas.EmbeddingRequest) !schemas.EmbeddingResponse {
	return error('embeddings is not implemented by this provider')
}

pub fn (p &BaseProvider) check_health() bool {
	return false
}
