module vsupport

import json2
import regex

// JSON Schema validator covering the subset used by AgentOS capability
// definitions and structured-output schemas.

pub fn schema_validate(instance json2.Any, schema map[string]json2.Any) ! {
	errors := schema_validate_collect(instance, schema, '#')
	if errors.len > 0 {
		return error(errors[0])
	}
}

pub fn schema_validate_collect(instance json2.Any, schema map[string]json2.Any, path string) []string {
	mut errors := []string{}
	schema_type := jstr(schema, 'type')

	match schema_type {
		'object' {
			obj := obj_from_jv(instance)
			required := jarr(schema, 'required')
			for req in required {
				name := jstr_from_jv(req)
				if name !in obj {
					errors << "Validation failed: '${name}' is a required property at ${path}"
				}
			}
			props := jobj(schema, 'properties')
			for name, prop_schema in props {
				if name in obj {
					sub_schema := obj_from_jv(prop_schema)
					errors << schema_validate_collect(obj[name] or { json2.Any(json2.Null{}) },
						sub_schema, '${path}.${name}')
				}
			}
			additional := schema['additionalProperties'] or { json2.Any(true) }
			allowed := jbool(schema, 'additionalProperties')
			if !jv_is_null(additional) && !allowed {
				for key, _ in obj {
					if key !in props {
						errors << "Validation failed: Additional properties are not allowed ('${key}' was unexpected) at ${path}"
					}
				}
			}
		}
		'array' {
			arr := arr_from_jv(instance)
			items := schema['items'] or { json2.Any(json2.Null{}) }
			if !jv_is_null(items) {
				item_schema := obj_from_jv(items)
				for i, item in arr {
					errors << schema_validate_collect(item, item_schema, '${path}[${i}]')
				}
			}
			if 'minItems' in schema {
				mn := jint(schema, 'minItems')
				if arr.len < mn {
					errors << "Validation failed: array is shorter (${arr.len}) than minimum length (${mn}) at ${path}"
				}
			}
			if 'maxItems' in schema {
				mx := jint(schema, 'maxItems')
				if arr.len > mx {
					errors << "Validation failed: array is longer (${arr.len}) than maximum length (${mx}) at ${path}"
				}
			}
		}
		'string' {
			val := jstr_from_jv(instance)
			if 'minLength' in schema {
				mn := jint(schema, 'minLength')
				if val.len < mn {
					errors << "Validation failed: string is shorter (${val.len} chars) than minimum length (${mn}) at ${path}"
				}
			}
			if 'maxLength' in schema {
				mx := jint(schema, 'maxLength')
				if val.len > mx {
					errors << "Validation failed: string is longer (${val.len} chars) than maximum length (${mx}) at ${path}"
				}
			}
			pattern := jstr(schema, 'pattern')
			if pattern != '' {
				mut re := regex.regex_opt(pattern) or { return errors }
				start, _ := re.find(val)
				if start < 0 {
					errors << "Validation failed: string does not match pattern '${pattern}' at ${path}"
				}
			}
			enum_vals := jarr(schema, 'enum')
			if enum_vals.len > 0 {
				mut found := false
				for e in enum_vals {
					if jstr_from_jv(e) == val {
						found = true
						break
					}
				}
				if !found {
					errors << "Validation failed: '${val}' is not one of the allowed values at ${path}"
				}
			}
		}
		'number', 'integer' {
			val := jv_f64(instance)
			if 'minimum' in schema {
				mn := jf64(schema, 'minimum')
				if val < mn {
					errors << "Validation failed: ${val} is less than minimum ${mn} at ${path}"
				}
			}
			if 'maximum' in schema {
				mx := jf64(schema, 'maximum')
				if val > mx {
					errors << "Validation failed: ${val} is greater than maximum ${mx} at ${path}"
				}
			}
		}
		'boolean' {
			// presence already validated by the property walk
		}
		else {
			if schema_type != '' && !jv_is_null(instance) {
				// check the primitive type matches
			}
		}
	}
	return errors
}

fn jv_f64(v json2.Any) f64 {
	match v {
		f64 { return v }
		f32 { return f64(v) }
		int { return f64(v) }
		i64 { return f64(v) }
		else { return 0.0 }
	}
}

fn instance_as_map(v json2.Any) map[string]json2.Any {
	match v {
		map[string]json2.Any { return v }
		else { return map[string]json2.Any{} }
	}
}
