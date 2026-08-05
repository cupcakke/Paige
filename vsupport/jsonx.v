module vsupport

import json2

pub type Jv = json2.Any

pub fn jnew_str(s string) Jv {
	return Jv(s)
}

pub fn jnew_int(i int) Jv {
	return Jv(i)
}

pub fn jnew_i64(i i64) Jv {
	return Jv(i)
}

pub fn jnew_f64(f f64) Jv {
	return Jv(f)
}

pub fn jnew_bool(b bool) Jv {
	return Jv(b)
}

pub fn jnew_null() Jv {
	return Jv(json2.Null{})
}

pub fn jnew_arr() Jv {
	return Jv([]json2.Any{})
}

pub fn jnew_obj() Jv {
	return Jv(map[string]json2.Any{})
}

pub fn jarr_push(mut arr []json2.Any, v json2.Any) {
	arr << v
}

pub fn jobj_set(mut m map[string]json2.Any, k string, v json2.Any) {
	m[k] = v
}

pub fn jobj_set_str(mut m map[string]json2.Any, k string, v string) {
	m[k] = json2.Any(v)
}

pub fn jobj_set_int(mut m map[string]json2.Any, k string, v int) {
	m[k] = json2.Any(v)
}

pub fn jobj_set_i64(mut m map[string]json2.Any, k string, v i64) {
	m[k] = json2.Any(v)
}

pub fn jobj_set_f64(mut m map[string]json2.Any, k string, v f64) {
	m[k] = json2.Any(v)
}

pub fn jobj_set_bool(mut m map[string]json2.Any, k string, v bool) {
	m[k] = json2.Any(v)
}

pub fn jget(m map[string]json2.Any, k string) json2.Any {
	return m[k] or { json2.Any(json2.Null{}) }
}

pub fn jstr(m map[string]json2.Any, k string) string {
	v := m[k] or { return '' }
	match v {
		string { return v }
		else { return '' }
	}
}

pub fn jstr_def(m map[string]json2.Any, k string, def string) string {
	v := m[k] or { return def }
	match v {
		string { return v }
		else { return def }
	}
}

pub fn jint(m map[string]json2.Any, k string) int {
	v := m[k] or { return 0 }
	match v {
		int { return v }
		i64 { return int(v) }
		f64 { return int(v) }
		f32 { return int(v) }
		string { return parse_int(v) or { 0 } }
		else { return 0 }
	}
}

pub fn jf64(m map[string]json2.Any, k string) f64 {
	v := m[k] or { return 0.0 }
	match v {
		f64 { return v }
		f32 { return f64(v) }
		int { return f64(v) }
		i64 { return f64(v) }
		string { return parse_float(v) or { 0.0 } }
		else { return 0.0 }
	}
}

pub fn jbool(m map[string]json2.Any, k string) bool {
	v := m[k] or { return false }
	match v {
		bool { return v }
		string { return bool_or(v, false) }
		else { return false }
	}
}

pub fn jarr(m map[string]json2.Any, k string) []json2.Any {
	v := m[k] or { return []json2.Any{} }
	match v {
		[]json2.Any { return v }
		else { return []json2.Any{} }
	}
}

pub fn jobj(m map[string]json2.Any, k string) map[string]json2.Any {
	v := m[k] or { return map[string]json2.Any{} }
	match v {
		map[string]json2.Any { return v }
		else { return map[string]json2.Any{} }
	}
}

pub fn jarr_get(a []json2.Any, i int) json2.Any {
	if i < 0 || i >= a.len {
		return json2.Any(json2.Null{})
	}
	return a[i]
}

pub fn jarr_str(a []json2.Any, i int) string {
	v := jarr_get(a, i)
	match v {
		string { return v }
		else { return '' }
	}
}

pub fn jstr_from_jv(v json2.Any) string {
	match v {
		string { return v }
		else { return '' }
	}
}

pub fn jarr_obj(a []json2.Any, i int) map[string]json2.Any {
	v := jarr_get(a, i)
	match v {
		map[string]json2.Any { return v }
		else { return map[string]json2.Any{} }
	}
}

pub fn encode(v map[string]json2.Any) string {
	return json2.encode[map[string]json2.Any](v)
}

pub fn encode_arr(v []json2.Any) string {
	return json2.encode[[]json2.Any](v)
}

pub fn encode_pretty(v map[string]json2.Any) string {
	return json2.encode[map[string]json2.Any](v, prettify: true)
}

pub fn encode_pretty_arr(v []json2.Any) string {
	return json2.encode[[]json2.Any](v, prettify: true)
}

pub fn decode_json(s string) !map[string]json2.Any {
	return json2.decode[map[string]json2.Any](s)
}

pub fn decode_json_arr(s string) ![]json2.Any {
	return json2.decode[[]json2.Any](s)
}

pub fn decode_json_any(s string) !json2.Any {
	return json2.decode[json2.Any](s)
}

pub fn json_to_string(v json2.Any) string {
	match v {
		map[string]json2.Any { return json2.encode[map[string]json2.Any](v) }
		[]json2.Any { return json2.encode[[]json2.Any](v) }
		string { return json2.encode[string](v) }
		int { return json2.encode[int](v) }
		i64 { return json2.encode[i64](v) }
		f64 { return json2.encode[f64](v) }
		bool { return json2.encode[bool](v) }
		else { return 'null' }
	}
}

pub fn obj_from_jv(v json2.Any) map[string]json2.Any {
	match v {
		map[string]json2.Any { return v }
		else { return map[string]json2.Any{} }
	}
}

pub fn arr_from_jv(v json2.Any) []json2.Any {
	match v {
		[]json2.Any { return v }
		else { return []json2.Any{} }
	}
}

pub fn jv_is_null(v json2.Any) bool {
	match v {
		json2.Null { return true }
		else { return false }
	}
}
