@[has_globals]
module providers

import schemas

__global fireworks_provider_instance &FireworksProvider

pub fn get_fireworks_provider() &FireworksProvider {
	if isnil(fireworks_provider_instance) {
		fireworks_provider_instance = new_fireworks_provider()
	}
	return fireworks_provider_instance
}

pub fn get_provider(name ?string) &FireworksProvider {
	resolved := (name or { 'fireworks' }).to_lower()
	if resolved == 'fireworks' {
		return get_fireworks_provider()
	}
	panic('Unknown model provider: ${resolved}')
}

pub fn routed_chat_completion(request schemas.ChatCompletionRequest, preferred_provider ?string) !schemas.ChatCompletionResponse {
	mut provider := get_provider(preferred_provider)
	return provider.chat_completion(request)
}

pub fn routed_chat_completion_stream(request schemas.ChatCompletionRequest, preferred_provider ?string) ![]string {
	mut provider := get_provider(preferred_provider)
	return provider.chat_completion_stream(request)
}
