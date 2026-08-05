module routers

import vsupport
import backend.services.capabilities
import json2

pub fn capabilities_router() vsupport.Router {
	mut router := vsupport.new_router()
	router.get('/', capabilities_list)
	router.get('/{name}', capabilities_get)
	return router
}

fn capability_info_from_defn(defn map[string]json2.Any) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['name'] = vsupport.jget(defn, 'name')
	out['version'] = vsupport.jget(defn, 'version')
	out['display_name'] = vsupport.jget(defn, 'display_name')
	out['description'] = vsupport.jget(defn, 'description')
	out['risk_class'] = vsupport.jget(defn, 'risk_class')
	out['requires_approval'] = vsupport.jget(defn, 'requires_approval')
	out['input_schema'] = vsupport.jget(defn, 'input_schema')
	out['output_schema'] = vsupport.jget(defn, 'output_schema')
	out['max_concurrent_global'] = vsupport.jget(defn, 'max_concurrent_global')
	out['max_concurrent_per_tenant'] = vsupport.jget(defn, 'max_concurrent_per_tenant')
	return out
}

fn capabilities_list(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	registry := capabilities.list_capability_definitions()
	mut results := []json2.Any{}
	for _, defn in registry {
		results << json2.Any(capability_info_from_defn(vsupport.obj_from_jv(defn)))
	}
	return vsupport.json_response_arr(results, 200)
}

fn capabilities_get(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	name := req.path_param('name')
	defn := capabilities.get_capability_definition(name) or {
		return vsupport.json_response({
			'detail': json2.Any("Capability '${name}' not found.")
		}, 404)
	}
	return vsupport.json_response(capability_info_from_defn(defn), 200)
}
