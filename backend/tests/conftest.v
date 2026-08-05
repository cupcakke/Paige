module tests

import os
import vsupport

pub fn configure_test_env() {
	os.setenv('APP_ENV', 'test', true)
	os.setenv('APP_SECRET_KEY', 'test_secret_key_at_least_32_characters_long_for_tests', true)
	os.setenv('DATABASE_URL', 'postgresql+asyncpg://agentos:agentos_secret@localhost:5432/agentos_test', true)
	os.setenv('DATABASE_URL_SYNC', 'postgresql://agentos:agentos_secret@localhost:5432/agentos_test', true)
	os.setenv('REDIS_URL', 'redis://localhost:6379/15', true)
	os.setenv('CELERY_BROKER_URL', 'redis://localhost:6379/14', true)
	os.setenv('CELERY_RESULT_BACKEND', 'redis://localhost:6379/13', true)
	os.setenv('S3_ENDPOINT_URL', 'http://localhost:9000', true)
	os.setenv('S3_ACCESS_KEY_ID', 'minioadmin', true)
	os.setenv('S3_SECRET_ACCESS_KEY', 'minioadmin_secret', true)
	os.setenv('FIREWORKS_API_KEY', 'fw_test_key_placeholder', true)
	os.setenv('MINIO_ARTIFACTS_BUCKET', 'agentos-test-artifacts', true)
	os.setenv('MINIO_PLANS_BUCKET', 'agentos-test-plans', true)
	os.setenv('MINIO_INPUTS_BUCKET', 'agentos-test-inputs', true)
	os.setenv('SANDBOX_WORKDIR', '/tmp/agentos_test_sandbox', true)
}

pub fn sample_task_id() vsupport.Uuid {
	return vsupport.uuid_v4()
}
