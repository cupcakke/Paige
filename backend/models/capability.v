module models

import vsupport
import json2
import time

pub struct CapabilityDefinition {
pub mut:
	id                        vsupport.Uuid
	name                      string
	version                   string
	display_name              string
	description               ?string
	input_schema              map[string]json2.Any
	output_schema             map[string]json2.Any
	risk_class                string
	requires_approval         bool
	allowed_network_destinations []string
	allowed_filesystem_paths  []string
	allowed_package_sources   []string
	permitted_task_categories []string
	max_concurrent_global     ?int
	max_concurrent_per_tenant ?int
	max_concurrent_per_task   ?int
	is_active                 bool
	deprecated                bool
	deprecation_message       ?string
	created_at                time.Time
	updated_at                time.Time
}

pub fn capability_cols() []vsupport.Column {
	return [
		vsupport.Column{name: 'id', typ: .col_uuid}
		vsupport.Column{name: 'name', typ: .col_str}
		vsupport.Column{name: 'version', typ: .col_str}
		vsupport.Column{name: 'display_name', typ: .col_str}
		vsupport.Column{name: 'description', typ: .col_str}
		vsupport.Column{name: 'input_schema', typ: .col_json}
		vsupport.Column{name: 'output_schema', typ: .col_json}
		vsupport.Column{name: 'risk_class', typ: .col_str}
		vsupport.Column{name: 'requires_approval', typ: .col_bool}
		vsupport.Column{name: 'allowed_network_destinations', typ: .col_json}
		vsupport.Column{name: 'allowed_filesystem_paths', typ: .col_json}
		vsupport.Column{name: 'allowed_package_sources', typ: .col_json}
		vsupport.Column{name: 'permitted_task_categories', typ: .col_json}
		vsupport.Column{name: 'max_concurrent_global', typ: .col_int}
		vsupport.Column{name: 'max_concurrent_per_tenant', typ: .col_int}
		vsupport.Column{name: 'max_concurrent_per_task', typ: .col_int}
		vsupport.Column{name: 'is_active', typ: .col_bool}
		vsupport.Column{name: 'deprecated', typ: .col_bool}
		vsupport.Column{name: 'deprecation_message', typ: .col_str}
		vsupport.Column{name: 'created_at', typ: .col_time}
		vsupport.Column{name: 'updated_at', typ: .col_time}
	]
}

pub fn capability_select_cols() string {
	return 'id, name, version, display_name, description, input_schema, output_schema, risk_class, requires_approval, allowed_network_destinations, allowed_filesystem_paths, allowed_package_sources, permitted_task_categories, max_concurrent_global, max_concurrent_per_tenant, max_concurrent_per_task, is_active, deprecated, deprecation_message, created_at, updated_at'
}

pub fn capability_from_row(r vsupport.PgRow) CapabilityDefinition {
	return CapabilityDefinition{
		id: vsupport.row_uuid(r, 0)
		name: vsupport.row_str(r, 1)
		version: vsupport.row_str(r, 2)
		display_name: vsupport.row_str(r, 3)
		description: vsupport.row_opt_str(r, 4)
		input_schema: vsupport.row_json_obj(r, 5)
		output_schema: vsupport.row_json_obj(r, 6)
		risk_class: vsupport.row_str(r, 7)
		requires_approval: vsupport.row_bool(r, 8)
		allowed_network_destinations: vsupport.row_json_arr_str(r, 9)
		allowed_filesystem_paths: vsupport.row_json_arr_str(r, 10)
		allowed_package_sources: vsupport.row_json_arr_str(r, 11)
		permitted_task_categories: vsupport.row_json_arr_str(r, 12)
		max_concurrent_global: vsupport.row_opt_int(r, 13)
		max_concurrent_per_tenant: vsupport.row_opt_int(r, 14)
		max_concurrent_per_task: vsupport.row_opt_int(r, 15)
		is_active: vsupport.row_bool(r, 16)
		deprecated: vsupport.row_bool(r, 17)
		deprecation_message: vsupport.row_opt_str(r, 18)
		created_at: vsupport.row_time(r, 19)
		updated_at: vsupport.row_time(r, 20)
	}
}

pub fn (t &CapabilityDefinition) insert_vals() map[string]string {
	mut v := map[string]string{}
	v['id'] = t.id.str()
	v['name'] = t.name
	v['version'] = t.version
	v['display_name'] = t.display_name
	if d := t.description {
		v['description'] = d
	}
	v['input_schema'] = vsupport.encode(t.input_schema)
	v['output_schema'] = vsupport.encode(t.output_schema)
	v['risk_class'] = t.risk_class
	v['requires_approval'] = vsupport.bool_sql(t.requires_approval)
	if t.allowed_network_destinations.len > 0 {
		v['allowed_network_destinations'] = vsupport.encode_arr(vsupport.strings_to_any(t.allowed_network_destinations))
	}
	if t.allowed_filesystem_paths.len > 0 {
		v['allowed_filesystem_paths'] = vsupport.encode_arr(vsupport.strings_to_any(t.allowed_filesystem_paths))
	}
	if t.allowed_package_sources.len > 0 {
		v['allowed_package_sources'] = vsupport.encode_arr(vsupport.strings_to_any(t.allowed_package_sources))
	}
	if t.permitted_task_categories.len > 0 {
		v['permitted_task_categories'] = vsupport.encode_arr(vsupport.strings_to_any(t.permitted_task_categories))
	}
	if c := t.max_concurrent_global {
		v['max_concurrent_global'] = '${c}'
	}
	if c := t.max_concurrent_per_tenant {
		v['max_concurrent_per_tenant'] = '${c}'
	}
	if c := t.max_concurrent_per_task {
		v['max_concurrent_per_task'] = '${c}'
	}
	v['is_active'] = vsupport.bool_sql(t.is_active)
	v['deprecated'] = vsupport.bool_sql(t.deprecated)
	if d := t.deprecation_message {
		v['deprecation_message'] = d
	}
	return v
}

pub fn (t &CapabilityDefinition) update_vals() map[string]string {
	mut v := t.insert_vals()
	v['updated_at'] = vsupport.time_sql(vsupport.now_utc())
	return v
}
