module core

import vsupport
import json2

pub fn configure_storage() {
	s := settings()
	vsupport.s3_configure(s.s3_endpoint_url, s.s3_access_key_id, s.s3_secret_access_key,
		s.s3_region, s.s3_use_ssl)
}

pub fn ensure_bucket(bucket string) ! {
	client := vsupport.s3_client()!
	client.head_bucket(bucket) or {
		if err.msg() == 'NoSuchBucket' {
			client.create_bucket(bucket)!
			return
		}
		return err
	}
}

pub fn check_storage_health() bool {
	if !settings().object_storage_enabled() {
		return true
	}
	client := vsupport.s3_client() or { return false }
	client.list_buckets() or { return false }
	return true
}

pub fn upload_bytes(bucket string, key string, data []u8, content_type string, metadata map[string]string) !(string, string) {
	sha256 := vsupport.sha256_hex(data)
	client := vsupport.s3_client()!
	client.put_object(bucket, key, data, content_type, metadata)!
	return key, sha256
}

pub fn upload_file_object(bucket string, key string, data []u8, content_type string, metadata map[string]string) !(string, string) {
	return upload_bytes(bucket, key, data, content_type, metadata)
}

pub fn upload_text(bucket string, key string, text string, content_type string, metadata map[string]string) !(string, string) {
	return upload_bytes(bucket, key, text.bytes(), content_type, metadata)
}

pub fn download_bytes(bucket string, key string) ![]u8 {
	client := vsupport.s3_client()!
	return client.get_object(bucket, key)
}

pub fn download_text(bucket string, key string) !string {
	raw := download_bytes(bucket, key)!
	return raw.bytestr()
}

pub fn object_exists(bucket string, key string) bool {
	client := vsupport.s3_client() or { return false }
	return client.object_exists(bucket, key)
}

pub fn delete_object(bucket string, key string) ! {
	client := vsupport.s3_client()!
	client.delete_object(bucket, key)!
}

pub fn generate_presigned_download_url(bucket string, key string, expiry_seconds int) !string {
	client := vsupport.s3_client()!
	return client.presigned_get(bucket, key, expiry_seconds)
}

pub fn generate_presigned_upload_url(bucket string, key string, content_type string, expiry_seconds int, max_size_bytes int) !map[string]json2.Any {
	client := vsupport.s3_client()!
	return client.presigned_post(bucket, key, content_type, expiry_seconds, max_size_bytes)
}

pub fn artifact_key(task_id string, filename string) string {
	return 'tasks/${task_id}/artifacts/${filename}'
}

pub fn plan_key(task_id string) string {
	return 'tasks/${task_id}/plan.json'
}

pub fn input_key(task_id string, original_filename string) string {
	_, ext := vsupport.splitext(original_filename)
	uid := vsupport.uuid_hex(8)
	return 'tasks/${task_id}/inputs/${uid}${ext}'
}

pub fn subtask_output_key(task_id string, subtask_id string, filename string) string {
	return 'tasks/${task_id}/subtasks/${subtask_id}/outputs/${filename}'
}

pub fn memory_key(workspace_id string, entry_id string) string {
	return 'workspaces/${workspace_id}/memory/${entry_id}.json'
}
