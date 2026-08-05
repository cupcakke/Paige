module schemas

import vsupport
import models
import json2

pub fn artifact_response_to_json(a &models.Artifact, download_url string) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['id'] = json2.Any(a.id.str())
	out['task_id'] = json2.Any(a.task_id.str())
	if v := a.subtask_id {
		out['subtask_id'] = json2.Any(v.str())
	}
	out['filename'] = json2.Any(a.filename)
	if v := a.display_name {
		out['display_name'] = json2.Any(v)
	}
	out['content_type'] = json2.Any(a.content_type)
	if v := a.size_bytes {
		out['size_bytes'] = json2.Any(v)
	}
	if v := a.sha256_hex {
		out['sha256_hex'] = json2.Any(v)
	}
	out['artifact_type'] = json2.Any(a.artifact_type)
	if v := a.producer {
		out['producer'] = json2.Any(v)
	}
	if v := a.source_url {
		out['source_url'] = json2.Any(v)
	}
	if v := a.confidence {
		out['confidence'] = json2.Any(v)
	}
	if v := a.is_safe {
		out['is_safe'] = json2.Any(v)
	}
	if download_url != '' {
		out['download_url'] = json2.Any(download_url)
	}
	out['created_at'] = json2.Any(vsupport.isoformat(a.created_at))
	return out
}

pub fn artifact_manifest_entry_to_json(artifact_id vsupport.Uuid, filename string, artifact_type string,
	content_type string, size_bytes ?int, sha256_hex ?string, download_url ?string) map[string]json2.Any {
	mut out := vsupport.jmap()
	out['artifact_id'] = json2.Any(artifact_id.str())
	out['filename'] = json2.Any(filename)
	out['artifact_type'] = json2.Any(artifact_type)
	out['content_type'] = json2.Any(content_type)
	if v := size_bytes {
		out['size_bytes'] = json2.Any(v)
	}
	if v := sha256_hex {
		out['sha256_hex'] = json2.Any(v)
	}
	if v := download_url {
		out['download_url'] = json2.Any(v)
	}
	return out
}
