
module core

import vsupport

pub fn get_session(ctx &vsupport.Ctx) &vsupport.DbSession {
	return ctx.session()
}

pub fn propagate_correlation_id(request vsupport.HttpRequest) {
	cid := request.header('x-correlation-id')
	if cid != '' {
		vsupport.set_correlation_id(cid)
	}
}

pub fn client_ip(request vsupport.HttpRequest) string {
	forwarded := request.header('x-forwarded-for')
	if forwarded != '' {
		return forwarded.split(',')[0].trim_space()
	}
	host := request.client_host
	if host != '' {
		return host
	}
	return 'unknown'
}

pub fn require_rate_limit(request vsupport.HttpRequest) ! {
	if !settings().redis_enabled() {
		return
	}
	count := increment_rate_counter('ip:${client_ip(request)}:api_rpm', 60)!
	if count > settings().rate_limit_requests_per_minute {
		return vsupport.http_error(429, 'Rate limit exceeded: ${settings().rate_limit_requests_per_minute} requests per minute.')
	}
}
