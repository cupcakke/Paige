module schemas

import vsupport
import json2
import time

pub struct APIResponse {
pub:
	success bool
	data    json2.Any
	message string
	errors  []string
}

pub fn api_response(data json2.Any, message string, errors []string, success bool) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['success'] = json2.Any(success)
	out['data'] = data
	if message != '' {
		out['message'] = json2.Any(message)
	}
	if errors.len > 0 {
		out['errors'] = json2.Any(vsupport.strings_to_any(errors))
	}
	return out
}

pub fn api_response_success(data json2.Any, message string) map[string]json2.Any {
	return api_response(data, message, []string{}, true)
}

pub struct PaginatedResponse {
pub:
	items    []json2.Any
	total    int
	page     int
	page_size int
	has_next bool
	has_prev bool
}

pub fn paginated_response(items []json2.Any, total int, page int, page_size int) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['items'] = json2.Any(items)
	out['total'] = json2.Any(total)
	out['page'] = json2.Any(page)
	out['page_size'] = json2.Any(page_size)
	out['has_next'] = json2.Any(page * page_size < total)
	out['has_prev'] = json2.Any(page > 1)
	return out
}

pub struct ErrorDetail {
pub:
	code     string
	message  string
	field    string
	metadata map[string]json2.Any
}

pub fn error_detail_to_json(e ErrorDetail) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['code'] = json2.Any(e.code)
	out['message'] = json2.Any(e.message)
	if e.field != '' {
		out['field'] = json2.Any(e.field)
	}
	if e.metadata.len > 0 {
		out['metadata'] = json2.Any(e.metadata)
	}
	return out
}

pub fn error_response(errors []json2.Any, request_id string) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['success'] = json2.Any(false)
	out['errors'] = json2.Any(errors)
	if request_id != '' {
		out['request_id'] = json2.Any(request_id)
	}
	return out
}

pub struct TimestampMixin {
pub:
	created_at time.Time
	updated_at time.Time
}

pub struct UUIDResponse {
pub:
	id vsupport.Uuid
}
