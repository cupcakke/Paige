module routers

import vsupport
import core
import json2

pub fn health_router() vsupport.Router {
	mut router := vsupport.new_router()
	router.get('/', health_liveness)
	router.get('/ready', health_readiness)
	return router
}

fn health_liveness(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut body := vsupport.jmap()
	body['status'] = json2.Any('healthy')
	body['timestamp'] = json2.Any(vsupport.iso_now())
	body['version'] = json2.Any('1.0.0')
	body['service'] = json2.Any(core.settings().app_name)
	body['components'] = json2.Any([]json2.Any{})
	return vsupport.json_response(body, 200)
}

fn health_readiness(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut results := []json2.Any{}
	db_healthy := core.check_db_health()
	redis_healthy := core.check_redis_health()
	storage_healthy := core.check_storage_health()
	names := ['database', 'redis', 'object_storage']
	health_values := [db_healthy, redis_healthy, storage_healthy]
	for i in 0 .. names.len {
		mut component := vsupport.jmap()
		component['name'] = json2.Any(names[i])
		component['healthy'] = json2.Any(health_values[i])
		component['latency_ms'] = json2.Any(0.0)
		results << json2.Any(component)
	}
	mut overall := true
	for r in results {
		obj := vsupport.obj_from_jv(r)
		if !vsupport.jbool(obj, 'healthy') {
			overall = false
			break
		}
	}
	mut body := vsupport.jmap()
	body['status'] = json2.Any(if overall { 'healthy' } else { 'degraded' })
	body['timestamp'] = json2.Any(vsupport.iso_now())
	body['version'] = json2.Any('1.0.0')
	body['service'] = json2.Any(core.settings().app_name)
	body['components'] = json2.Any(results)
	return vsupport.json_response(body, 200)
}
