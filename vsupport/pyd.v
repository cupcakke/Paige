module vsupport

import json2

import regex

pub fn validation_error(detail string) HttpError {
	return HttpError{status: 422, detail: detail}
}

pub fn validate_required(v string, field string) ! {
	if v.trim_space() == '' {
		return validation_error('${field} is required')
	}
}

pub fn validate_str_length(v string, min_len int, max_len int, field string) ! {
	if v.len < min_len {
		return validation_error('${field} must be at least ${min_len} characters long')
	}
	if v.len > max_len {
		return validation_error('${field} must be at most ${max_len} characters long')
	}
}

pub fn validate_int_range(v int, min_val int, max_val int, field string) ! {
	if v < min_val {
		return validation_error('${field} must be at least ${min_val}')
	}
	if v > max_val {
		return validation_error('${field} must be at most ${max_val}')
	}
}

pub fn validate_float_range(v f64, min_val f64, max_val f64, field string) ! {
	if v < min_val {
		return validation_error('${field} must be at least ${min_val}')
	}
	if v > max_val {
		return validation_error('${field} must be at most ${max_val}')
	}
}

pub fn validate_pattern(v string, pattern string, field string) ! {
	mut re := regex.regex_opt(pattern) or { return }
	start, _ := re.find(v)
	if start < 0 {
		return validation_error('${field} does not match required pattern')
	}
}

pub fn validate_one_of(v string, allowed []string, field string) ! {
	for a in allowed {
		if a == v {
			return
		}
	}
	return validation_error('${field} must be one of: ${allowed.join(', ')}')
}

pub fn validate_json_obj(v map[string]json2.Any, required_fields []string, field string) ! {
	for req in required_fields {
		if req !in v {
			return validation_error('${field}.${req} is required')
		}
	}
}
