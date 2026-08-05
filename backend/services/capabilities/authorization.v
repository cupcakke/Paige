module capabilities

import vsupport
import json2

const risk_rank = {
	'low':      0
	'medium':   1
	'high':     2
	'critical': 3
}

const executable_statuses = ['RUNNING', 'REPAIRING', 'VALIDATING']

pub struct AuthorizationError {
pub:
	reason          string
	capability_class string
}

pub fn (e AuthorizationError) msg() string {
	return "Capability '${e.capability_class}' not authorized: ${e.reason}"
}

pub fn (e AuthorizationError) code() int {
	return 0
}

pub fn authorize_capability(capability_class string, task_status string, task_category ?string,
	risk_level ?string, tenant_policy map[string]json2.Any, is_repair bool) ! {
	for c in all_capability_classes() {
		if c == capability_class {
			break
		}
		if c == all_capability_classes()[all_capability_classes().len - 1] && capability_class != c {
			return AuthorizationError{reason: "Unknown capability class: '${capability_class}'", capability_class: capability_class}
		}
	}
	found := capability_class in all_capability_classes()
	if !found {
		return AuthorizationError{reason: "Unknown capability class: '${capability_class}'", capability_class: capability_class}
	}
	if task_status !in executable_statuses {
		return AuthorizationError{
			reason: "Capabilities may not be invoked when task is in status '${task_status}'"
			capability_class: capability_class
		}
	}
	defn := get_capability_definition(capability_class)!
	cap_risk := vsupport.jstr(defn, 'risk_class')
	task_risk_rank := risk_rank[risk_level or { 'low' }] or { 0 }
	cap_risk_rank := risk_rank[cap_risk] or { 0 }
	if cap_risk_rank > task_risk_rank + 1 {
		return AuthorizationError{
			reason: "Capability risk class '${cap_risk}' exceeds task risk level '${risk_level or { 'low' }}' by more than one tier"
			capability_class: capability_class
		}
	}
	if tenant_policy.len > 0 {
		denied := string_list_from_json(vsupport.jarr(tenant_policy, 'denied_capabilities'))
		if capability_class in denied {
			return AuthorizationError{reason: 'Denied by workspace policy', capability_class: capability_class}
		}
		allowed_raw := vsupport.jarr(tenant_policy, 'allowed_capabilities')
		if allowed_raw.len > 0 {
			allowed := string_list_from_json(allowed_raw)
			if capability_class !in allowed {
				return AuthorizationError{reason: 'Not in workspace allowlist', capability_class: capability_class}
			}
		}
		max_policy_risk := vsupport.jstr(tenant_policy, 'max_risk_level')
		if max_policy_risk != '' {
			if cap_risk_rank > (risk_rank[max_policy_risk] or { 3 }) {
				return AuthorizationError{
					reason: "Capability risk class '${cap_risk}' exceeds workspace max risk level '${max_policy_risk}'"
					capability_class: capability_class
				}
			}
		}
	}
}

pub fn validate_network_destination(capability_class string, destination string, tenant_policy map[string]json2.Any) ! {
	defn := get_capability_definition(capability_class)!
	cap_allowed := string_list_from_json(vsupport.jarr(defn, 'allowed_network_destinations'))
	if '*' !in cap_allowed && destination !in cap_allowed {
		return AuthorizationError{
			reason: "Network destination '${destination}' not in capability allowlist"
			capability_class: capability_class
		}
	}
	if tenant_policy.len > 0 {
		tenant_allowed := vsupport.jarr(tenant_policy, 'allowed_network_destinations')
		if tenant_allowed.len > 0 {
			allowed := string_list_from_json(tenant_allowed)
			if '*' !in allowed && destination !in allowed {
				return AuthorizationError{
					reason: "Network destination '${destination}' not in workspace policy allowlist"
					capability_class: capability_class
				}
			}
		}
	}
}

pub fn validate_filesystem_path(capability_class string, path string, tenant_policy map[string]json2.Any) ! {
	defn := get_capability_definition(capability_class)!
	cap_allowed_paths := string_list_from_json(vsupport.jarr(defn, 'allowed_filesystem_paths'))
	mut allowed := false
	for prefix in cap_allowed_paths {
		if path.starts_with(prefix) {
			allowed = true
			break
		}
	}
	if !allowed {
		return AuthorizationError{
			reason: "Filesystem path '${path}' not in capability allowlist: ${cap_allowed_paths}"
			capability_class: capability_class
		}
	}
	if tenant_policy.len > 0 {
		tenant_paths := vsupport.jarr(tenant_policy, 'allowed_filesystem_paths')
		if tenant_paths.len > 0 {
			paths := string_list_from_json(tenant_paths)
			mut tenant_allowed := false
			for prefix in paths {
				if path.starts_with(prefix) {
					tenant_allowed = true
					break
				}
			}
			if !tenant_allowed {
				return AuthorizationError{
					reason: "Filesystem path '${path}' not in workspace policy allowlist"
					capability_class: capability_class
				}
			}
		}
	}
}

fn string_list_from_json(arr []json2.Any) []string {
	mut out := []string{}
	for v in arr {
		match v {
			string { out << v }
			else {}
		}
	}
	return out
}
