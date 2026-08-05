module routers

import vsupport
import core
import models
import schemas
import json2

pub fn artifacts_router() vsupport.Router {
	mut router := vsupport.new_router()
	router.get('/{artifact_id}', artifact_get)
	router.get('/task/{task_id}', artifact_list_by_task)
	return router
}

fn artifact_response_from_model(a &models.Artifact, download_url string) map[string]json2.Any {
	return schemas.artifact_response_to_json(a, download_url)
}

fn artifact_get(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	artifact_id := vsupport.uuid_parse(req.path_param('artifact_id')) or {
		return vsupport.json_response({'detail': json2.Any('Invalid artifact id.')}, 404)
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.artifact_select_cols()} FROM artifacts WHERE id = $1', [artifact_id.str()]) or {
		return vsupport.json_response({'detail': json2.Any('Artifact not found.')}, 404)
	}
	if rows.len == 0 {
		return vsupport.json_response({'detail': json2.Any('Artifact not found.')}, 404)
	}
	artifact := models.artifact_from_row(rows[0])
	download_url := core.generate_presigned_download_url(artifact.bucket, artifact.storage_key, core.settings().artifact_url_expiry_seconds) or { '' }
	return vsupport.json_response(artifact_response_from_model(&artifact, download_url), 200)
}

fn artifact_list_by_task(req vsupport.HttpRequest, ctx &vsupport.Ctx) !vsupport.HttpResponse {
	mut db := ctx.session()
	task_id := vsupport.uuid_parse(req.path_param('task_id')) or {
		return vsupport.json_response({'detail': json2.Any('Invalid task id.')}, 404)
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.artifact_select_cols()} FROM artifacts WHERE task_id = $1 AND (is_safe IS NULL OR is_safe = true) ORDER BY created_at', [task_id.str()]) or {
		return vsupport.json_response_arr([]json2.Any{}, 200)
	}
	mut responses := []json2.Any{}
	for row in rows {
		artifact := models.artifact_from_row(row)
		url := core.generate_presigned_download_url(artifact.bucket, artifact.storage_key, core.settings().artifact_url_expiry_seconds) or { '' }
		responses << json2.Any(artifact_response_from_model(&artifact, url))
	}
	return vsupport.json_response_arr(responses, 200)
}
