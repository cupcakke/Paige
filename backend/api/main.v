module api

import vsupport
import core
import backend.api.routers
import json2 as _
import os

pub fn create_app() &vsupport.App {
	cfg := core.settings()
	core.configure_logging(cfg.app_log_level, cfg.is_production())

	if cfg.redis_enabled() {
		core.configure_redis()
	}
	if cfg.object_storage_enabled() {
		core.configure_storage()
	}

	mut app := vsupport.new_app()
	app.request_ids = true
	app.db_enabled = true
	app.db_factory = core.get_db
	app.cors = vsupport.CorsConfig{
		enabled: true
		origins: cfg.cors_origins_list()
		allow_credentials: true
		expose_headers: ['X-Request-ID', 'X-Correlation-ID']
	}
	app.gzip_min_size = 1024

	app.startup_hooks << startup_hook
	app.shutdown_hooks << shutdown_hook

	app.include_router('/health', routers.health_router())
	app.include_router('/api/v1/tasks', routers.tasks_router())
	app.include_router('/api/v1/artifacts', routers.artifacts_router())
	app.include_router('/api/v1/capabilities', routers.capabilities_router())
	app.include_router('', routers.websocket_router())

	app.get('/metrics', metrics_handler)
	app.get('/sw.js', service_worker_handler)
	app.get('/', frontend_handler)

	return app
}

fn startup_hook() {
	cfg := core.settings()
	core.get_logger('main').info('AgentOS starting up', 'env', cfg.app_env, 'version', '1.0.0')
	if !core.check_db_health() {
		panic('Database health check failed at startup.')
	}
	if cfg.redis_enabled() && !core.check_redis_health() {
		panic('Redis health check failed at startup.')
	}
	if cfg.object_storage_enabled() {
		for bucket in [cfg.minio_artifacts_bucket, cfg.minio_plans_bucket, cfg.minio_inputs_bucket] {
			core.ensure_bucket(bucket) or {
				core.get_logger('main').warning('Could not ensure S3 bucket', 'bucket', bucket, 'error', err.msg())
			}
		}
	}
	os.mkdir_all(cfg.sandbox_workdir) or {}
	core.get_logger('main').info('AgentOS startup complete')
}

fn shutdown_hook() {
	core.get_logger('main').info('AgentOS shutting down')
	core.dispose_engine()
	core.close_redis()
	core.get_logger('main').info('AgentOS shutdown complete')
}

fn metrics_handler(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	return vsupport.text_response(metrics_text(), 200, 'text/plain; version=0.0.4; charset=utf-8')
}

fn metrics_text() string {
	return '# HELP agentos_http_requests_total Total HTTP requests\n# TYPE agentos_http_requests_total counter\nagentos_http_requests_total 0\n# HELP agentos_http_request_duration_seconds HTTP request latency\n# TYPE agentos_http_request_duration_seconds histogram\nagentos_http_request_duration_seconds_bucket{le="+Inf"} 0\nagentos_http_request_duration_seconds_count 0\n'
}

fn service_worker_handler(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut headers := map[string]string{}
	headers['Cache-Control'] = 'no-store'
	return vsupport.text_response("self.addEventListener('install', event => self.skipWaiting());self.addEventListener('activate', event => self.registration.unregister());", 200, 'application/javascript')
}

fn frontend_handler(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	frontend_path := os.join_path(vsupport.get_repo_root(), 'index.html')
	mut headers := map[string]string{}
	headers['Cache-Control'] = 'no-store'
	if !os.exists(frontend_path) {
		return vsupport.text_response('Frontend client is missing: ${frontend_path}', 500, 'text/plain')
	}
	return vsupport.file_response(frontend_path, 'text/html', headers)
}

pub fn run_server() {
	cfg := core.settings()
	mut app := create_app()
	app.listen_and_serve(cfg.app_host, cfg.app_port) or {
		panic('server failed: ${err.msg()}')
	}
}
