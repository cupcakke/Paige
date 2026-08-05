@[has_globals]
module core

import vsupport
import sync

__global app_settings AppSettings
__global settings_loaded bool
__global settings_mu sync.Mutex

pub struct AppSettings {
pub:
	app_name    string
	app_env     string
	app_debug   bool
	app_secret_key string
	app_host    string
	app_port    int
	app_workers int
	app_log_level string
	app_cors_origins string

	database_url        string
	database_url_sync   string
	database_pool_size  int
	database_max_overflow int
	database_pool_timeout int
	database_pool_recycle int

	redis_url           string
	redis_max_connections int

	celery_broker_url    string
	celery_result_backend string
	celery_task_soft_time_limit int
	celery_task_time_limit int
	celery_worker_max_tasks_per_child int
	celery_worker_prefetch_multiplier int

	s3_endpoint_url  string
	s3_access_key_id string
	s3_secret_access_key string
	s3_region        string
	s3_use_ssl       bool
	minio_artifacts_bucket string
	minio_plans_bucket string
	minio_inputs_bucket string
	artifact_url_expiry_seconds int
	max_upload_size_bytes int

	fireworks_api_key string
	fireworks_api_base_url string
	fireworks_default_model string
	fireworks_max_tokens int
	fireworks_top_k int
	fireworks_temperature f64
	fireworks_presence_penalty f64
	fireworks_frequency_penalty f64
	fireworks_reasoning_effort string
	fireworks_reasoning_history string
	fireworks_request_timeout int
	fireworks_max_retries int
	fireworks_retry_min_wait int
	fireworks_retry_max_wait int

	rate_limit_requests_per_minute int
	rate_limit_uploads_per_hour int
	rate_limit_tasks_per_hour int

	sandbox_cpu_limit f64
	sandbox_memory_limit_mb int
	sandbox_disk_quota_mb int
	sandbox_wall_clock_timeout_seconds int
	sandbox_process_limit int
	sandbox_network_policy string
	sandbox_base_image string
	sandbox_workdir string

	default_max_cost_usd f64
	default_max_latency_seconds int
	default_max_retries int
	default_max_repair_attempts int

	orchestrator_global_concurrency int
	orchestrator_tenant_concurrency int
	orchestrator_task_concurrency int
	orchestrator_code_exec_concurrency int
	orchestrator_browser_concurrency int

	otel_enabled bool
	otel_exporter_otlp_endpoint string
	otel_service_name string

	playwright_browsers_path string
	browser_max_navigation_timeout_ms int
	browser_max_pages_per_session int
}

pub fn load_settings() !AppSettings {
	vsupport.load_dotenv('.env')
	app_env := vsupport.env_or('APP_ENV', 'development')
	if app_env !in ['development', 'staging', 'production', 'test'] {
		return error('APP_ENV must be one of development/staging/production/test, got: ${app_env}')
	}
	app_log_level := vsupport.env_or('APP_LOG_LEVEL', 'info').to_lower()
	if app_log_level !in ['debug', 'info', 'warning', 'error', 'critical'] {
		return error('APP_LOG_LEVEL must be one of debug/info/warning/error/critical, got: ${app_log_level}')
	}
	database_url := vsupport.env_or('DATABASE_URL', '')
	if database_url == '' {
		return error('DATABASE_URL is required')
	}
	return AppSettings{
		app_name: vsupport.env_or('APP_NAME', 'AgentOS')
		app_env: app_env
		app_debug: vsupport.env_bool('APP_DEBUG', false)
		app_secret_key: vsupport.env_or('APP_SECRET_KEY', vsupport.uuid_hex(48))
		app_host: vsupport.env_or('APP_HOST', '0.0.0.0')
		app_port: vsupport.env_int('APP_PORT', 8000)
		app_workers: vsupport.env_int('APP_WORKERS', 4)
		app_log_level: app_log_level
		app_cors_origins: vsupport.env_or('APP_CORS_ORIGINS', 'http://localhost:3000')

		database_url: database_url
		database_url_sync: vsupport.env_or('DATABASE_URL_SYNC', '')
		database_pool_size: vsupport.env_int('DATABASE_POOL_SIZE', 20)
		database_max_overflow: vsupport.env_int('DATABASE_MAX_OVERFLOW', 40)
		database_pool_timeout: vsupport.env_int('DATABASE_POOL_TIMEOUT', 30)
		database_pool_recycle: vsupport.env_int('DATABASE_POOL_RECYCLE', 1800)

		redis_url: vsupport.env_or('REDIS_URL', '')
		redis_max_connections: vsupport.env_int('REDIS_MAX_CONNECTIONS', 50)

		celery_broker_url: vsupport.env_or('CELERY_BROKER_URL', '')
		celery_result_backend: vsupport.env_or('CELERY_RESULT_BACKEND', '')
		celery_task_soft_time_limit: vsupport.env_int('CELERY_TASK_SOFT_TIME_LIMIT', 3600)
		celery_task_time_limit: vsupport.env_int('CELERY_TASK_TIME_LIMIT', 7200)
		celery_worker_max_tasks_per_child: vsupport.env_int('CELERY_WORKER_MAX_TASKS_PER_CHILD', 100)
		celery_worker_prefetch_multiplier: vsupport.env_int('CELERY_WORKER_PREFETCH_MULTIPLIER', 1)

		s3_endpoint_url: vsupport.env_or('S3_ENDPOINT_URL', '')
		s3_access_key_id: vsupport.env_or('S3_ACCESS_KEY_ID', '')
		s3_secret_access_key: vsupport.env_or('S3_SECRET_ACCESS_KEY', '')
		s3_region: vsupport.env_or('S3_REGION', 'us-east-1')
		s3_use_ssl: vsupport.env_bool('S3_USE_SSL', false)
		minio_artifacts_bucket: vsupport.env_or('MINIO_ARTIFACTS_BUCKET', 'agentos-artifacts')
		minio_plans_bucket: vsupport.env_or('MINIO_PLANS_BUCKET', 'agentos-plans')
		minio_inputs_bucket: vsupport.env_or('MINIO_INPUTS_BUCKET', 'agentos-inputs')
		artifact_url_expiry_seconds: vsupport.env_int('ARTIFACT_URL_EXPIRY_SECONDS', 3600)
		max_upload_size_bytes: vsupport.env_int('MAX_UPLOAD_SIZE_BYTES', 100 * 1024 * 1024)

		fireworks_api_key: vsupport.env_or('FIREWORKS_API_KEY', '')
		fireworks_api_base_url: vsupport.env_or('FIREWORKS_API_BASE_URL', 'https://api.fireworks.ai/inference/v1')
		fireworks_default_model: vsupport.env_or('FIREWORKS_DEFAULT_MODEL', 'accounts/fireworks/models/glm-5p2')
		fireworks_max_tokens: vsupport.env_int('FIREWORKS_MAX_TOKENS', 16384)
		fireworks_top_k: vsupport.env_int('FIREWORKS_TOP_K', 40)
		fireworks_temperature: vsupport.env_float('FIREWORKS_TEMPERATURE', 0.7)
		fireworks_presence_penalty: vsupport.env_float('FIREWORKS_PRESENCE_PENALTY', 0.0)
		fireworks_frequency_penalty: vsupport.env_float('FIREWORKS_FREQUENCY_PENALTY', 0.0)
		fireworks_reasoning_effort: vsupport.env_or('FIREWORKS_REASONING_EFFORT', 'max')
		fireworks_reasoning_history: vsupport.env_or('FIREWORKS_REASONING_HISTORY', 'preserved')
		fireworks_request_timeout: vsupport.env_int('FIREWORKS_REQUEST_TIMEOUT', 120)
		fireworks_max_retries: vsupport.env_int('FIREWORKS_MAX_RETRIES', 3)
		fireworks_retry_min_wait: vsupport.env_int('FIREWORKS_RETRY_MIN_WAIT', 1)
		fireworks_retry_max_wait: vsupport.env_int('FIREWORKS_RETRY_MAX_WAIT', 30)

		rate_limit_requests_per_minute: vsupport.env_int('RATE_LIMIT_REQUESTS_PER_MINUTE', 60)
		rate_limit_uploads_per_hour: vsupport.env_int('RATE_LIMIT_UPLOADS_PER_HOUR', 20)
		rate_limit_tasks_per_hour: vsupport.env_int('RATE_LIMIT_TASKS_PER_HOUR', 30)

		sandbox_cpu_limit: vsupport.env_float('SANDBOX_CPU_LIMIT', 2.0)
		sandbox_memory_limit_mb: vsupport.env_int('SANDBOX_MEMORY_LIMIT_MB', 512)
		sandbox_disk_quota_mb: vsupport.env_int('SANDBOX_DISK_QUOTA_MB', 256)
		sandbox_wall_clock_timeout_seconds: vsupport.env_int('SANDBOX_WALL_CLOCK_TIMEOUT_SECONDS', 120)
		sandbox_process_limit: vsupport.env_int('SANDBOX_PROCESS_LIMIT', 32)
		sandbox_network_policy: vsupport.env_or('SANDBOX_NETWORK_POLICY', 'none')
		sandbox_base_image: vsupport.env_or('SANDBOX_BASE_IMAGE', 'python:3.11-slim')
		sandbox_workdir: vsupport.env_or('SANDBOX_WORKDIR', '/tmp/agentos_sandbox')

		default_max_cost_usd: vsupport.env_float('DEFAULT_MAX_COST_USD', 5.0)
		default_max_latency_seconds: vsupport.env_int('DEFAULT_MAX_LATENCY_SECONDS', 300)
		default_max_retries: vsupport.env_int('DEFAULT_MAX_RETRIES', 3)
		default_max_repair_attempts: vsupport.env_int('DEFAULT_MAX_REPAIR_ATTEMPTS', 2)

		orchestrator_global_concurrency: vsupport.env_int('ORCHESTRATOR_GLOBAL_CONCURRENCY', 32)
		orchestrator_tenant_concurrency: vsupport.env_int('ORCHESTRATOR_TENANT_CONCURRENCY', 8)
		orchestrator_task_concurrency: vsupport.env_int('ORCHESTRATOR_TASK_CONCURRENCY', 4)
		orchestrator_code_exec_concurrency: vsupport.env_int('ORCHESTRATOR_CODE_EXEC_CONCURRENCY', 4)
		orchestrator_browser_concurrency: vsupport.env_int('ORCHESTRATOR_BROWSER_CONCURRENCY', 2)

		otel_enabled: vsupport.env_bool('OTEL_ENABLED', false)
		otel_exporter_otlp_endpoint: vsupport.env_or('OTEL_EXPORTER_OTLP_ENDPOINT', 'http://localhost:4317')
		otel_service_name: vsupport.env_or('OTEL_SERVICE_NAME', 'agentos-backend')

		playwright_browsers_path: vsupport.env_or('PLAYWRIGHT_BROWSERS_PATH', '/ms-playwright')
		browser_max_navigation_timeout_ms: vsupport.env_int('BROWSER_MAX_NAVIGATION_TIMEOUT_MS', 30000)
		browser_max_pages_per_session: vsupport.env_int('BROWSER_MAX_PAGES_PER_SESSION', 5)
	}
}

pub fn get_settings() &AppSettings {
	settings_mu.lock()
	if !settings_loaded {
		app_settings = load_settings() or { panic(err.msg()) }
		settings_loaded = true
	}
	settings_mu.unlock()
	return &app_settings
}

pub fn settings() &AppSettings {
	return get_settings()
}

pub fn (s &AppSettings) cors_origins_list() []string {
	mut out := []string{}
	for o in s.app_cors_origins.split(',') {
		trimmed := o.trim_space()
		if trimmed != '' {
			out << trimmed
		}
	}
	return out
}

pub fn (s &AppSettings) is_production() bool {
	return s.app_env == 'production'
}

pub fn (s &AppSettings) is_development() bool {
	return s.app_env == 'development'
}

pub fn (s &AppSettings) is_test() bool {
	return s.app_env == 'test'
}

pub fn (s &AppSettings) redis_enabled() bool {
	return s.redis_url != ''
}

pub fn (s &AppSettings) task_queue_enabled() bool {
	return s.celery_broker_url != '' && s.celery_result_backend != ''
}

pub fn (s &AppSettings) object_storage_enabled() bool {
	return s.s3_endpoint_url != '' && s.s3_access_key_id != '' && s.s3_secret_access_key != ''
}

pub fn (s &AppSettings) ai_provider_enabled() bool {
	return s.fireworks_api_key != ''
}

pub fn (s &AppSettings) sync_database_url() string {
	if s.database_url_sync != '' {
		return s.database_url_sync
	}
	mut url := s.database_url
	if url.starts_with('postgresql+asyncpg://') {
		url = url.replace_once('postgresql+asyncpg://', 'postgresql://')
	}
	if url.starts_with('postgres://') {
		url = url.replace_once('postgres://', 'postgresql://')
	}
	return url
}

pub fn (s &AppSettings) async_database_url() string {
	mut url := s.database_url
	if url.starts_with('postgresql://') {
		url = url.replace_once('postgresql://', 'postgresql+asyncpg://')
	} else if url.starts_with('postgres://') {
		url = url.replace_once('postgres://', 'postgresql+asyncpg://')
	}
	// strip sslmode query parameter (unsupported by the pure-V client)
	mut out := ''
	mut q := url.index('?') or { -1 }
	if q >= 0 {
		base := url[..q]
		query := url[q + 1..]
		mut kept := []string{}
		for pair in query.split('&') {
			if !pair.starts_with('sslmode=') {
				kept << pair
			}
		}
		out = if kept.len > 0 { base + '?' + kept.join('&') } else { base }
	} else {
		out = url
	}
	return out
}
