@[has_globals]
module orchestrator

import core
import vsupport
import json2

pub struct CeleryApp {
pub:
	enabled bool
}

__global celery_app_instance CeleryApp

pub fn get_celery_app() CeleryApp {
	if !celery_app_instance.enabled {
		celery_app_instance = CeleryApp{
			enabled: core.settings().task_queue_enabled()
		}
	}
	return celery_app_instance
}

// send_task enqueues a task invocation onto the configured Redis broker.
pub fn send_task(name string, args []string, queue string) !string {
	cfg := core.settings()
	if !cfg.task_queue_enabled() {
		return error('Celery is not configured. Set CELERY_BROKER_URL and CELERY_RESULT_BACKEND before scheduling background tasks.')
	}
	task_id := vsupport.uuid_hex(32)
	mut payload := vsupport.jmap()
	payload['id'] = json2.Any(task_id)
	payload['task'] = json2.Any(name)
	mut task_args := []json2.Any{}
	for a in args {
		task_args << json2.Any(a)
	}
	payload['args'] = json2.Any(task_args)
	payload['kwargs'] = json2.Any(vsupport.jmap())
	payload['queue'] = json2.Any(queue)
	vsupport.redis_rpush(queue, vsupport.encode(payload))!
	return task_id
}

// revoke removes a queued task from the broker by publishing a revoke
// control message; running tasks are flagged for termination.
pub fn revoke(task_id string) ! {
	cfg := core.settings()
	if !cfg.task_queue_enabled() {
		return
	}
	mut payload := vsupport.jmap()
	payload['method'] = json2.Any('revoke')
	payload['destination'] = json2.Any([]json2.Any{})
	mut arguments := vsupport.jmap()
	arguments['task_id'] = json2.Any(task_id)
	arguments['terminate'] = json2.Any(true)
	arguments['signal'] = json2.Any('SIGTERM')
	payload['arguments'] = json2.Any(arguments)
	vsupport.redis_rpush('control', vsupport.encode(payload))!
}
