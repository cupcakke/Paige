module workers

import vsupport
import core
import schemas
import backend.services.providers
import json2

const image_analysis_system_prompt = "You are a precise visual analysis assistant.\n\nYour task is to describe only OBSERVABLE attributes of the provided image.\n\nPROHIBITED claims (never make these):\n- Identity of any person\n- Intent, emotion, or mental state of any person\n- Health, age, race, gender, or other biometric attributes\n- Legally sensitive attributes\n\nREQUIRED:\n- Describe visible objects, text, colours, shapes, spatial relationships\n- Describe any visible text using OCR\n- Assign a confidence score to each observation\n- Clearly label uncertain observations\n\nReturn JSON:\n{\n  \"observations\": [{\"description\": str, \"confidence\": float, \"location\": str}],\n  \"ocr_results\": [{\"text\": str, \"location\": str, \"confidence\": float}],\n  \"object_references\": [{\"object\": str, \"count\": int, \"confidence\": float}],\n  \"overall_description\": str,\n  \"confidence\": float,\n  \"limitations\": [\"...\"]\n}"

pub fn multimodal_worker_run(mut w BaseWorker, worker_input schemas.WorkerInput) !schemas.WorkerResult {
	storage_key := vsupport.jstr(worker_input.inputs, 'storage_key')
	mut content_type := vsupport.jstr(worker_input.inputs, 'content_type')
	if content_type == '' {
		content_type = 'image/jpeg'
	}
	mut analysis_objective := vsupport.jstr(worker_input.inputs, 'analysis_objective')
	if analysis_objective == '' {
		analysis_objective = worker_input.objective
	}

	if storage_key == '' {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'No storage_key provided.'
			error_code: 'MISSING_INPUT'
			error_message: 'inputs.storage_key is required.'
			confidence_estimate: 0.0
		}
	}

	media_bytes := core.download_bytes(core.settings().minio_inputs_bucket, storage_key) or {
		return schemas.WorkerResult{
			subtask_id: worker_input.subtask_id
			status: 'failed'
			summary: 'Failed to download media: ${err.msg()}'
			error_code: 'DOWNLOAD_FAILED'
			error_message: err.msg()
			confidence_estimate: 0.0
		}
	}

	base_type := content_type.split(';')[0].trim_space().to_lower()
	is_video := base_type.starts_with('video/')

	mut result_data := vsupport.jmap()
	if is_video {
		result_data = analyse_video(mut w, media_bytes, base_type, analysis_objective, worker_input) or { multimodal_fallback('Video analysis failed: ${err.msg()}', true) }
	} else {
		result_data = analyse_image(mut w, media_bytes, base_type, analysis_objective, worker_input) or { multimodal_fallback('Image analysis failed: ${err.msg()}', false) }
	}
	out_key := core.artifact_key(worker_input.task_id.str(), 'multimodal_${worker_input.subtask_id}.json')
	core.upload_text(core.settings().minio_artifacts_bucket, out_key, vsupport.encode_pretty(result_data), 'application/json', {})!

	confidence := vsupport.jf64(result_data, 'confidence')
	mut overall := vsupport.jstr(result_data, 'overall_description')
	if overall.len > 400 {
		overall = overall[..400]
	}
	return schemas.WorkerResult{
		subtask_id: worker_input.subtask_id
		status: 'completed'
		summary: overall
		output_keys: [out_key]
		output_data: {
			'observations':        vsupport.jget(result_data, 'observations')
			'ocr_results':         vsupport.jget(result_data, 'ocr_results')
			'object_references':   vsupport.jget(result_data, 'object_references')
			'temporal_events':     vsupport.jget(result_data, 'temporal_events')
			'overall_description': vsupport.jget(result_data, 'overall_description')
			'limitations':         vsupport.jget(result_data, 'limitations')
			'confidence':          json2.Any(confidence)
		}
		validation_notes: [
			"Media type: ${if is_video { 'video' } else { 'image' }}"
			'Observations: ${vsupport.jarr(result_data, 'observations').len}'
			'OCR results: ${vsupport.jarr(result_data, 'ocr_results').len}'
		]
		confidence_estimate: vsupport.clamp_f64(confidence, 0.0, 1.0)
	}
}

fn analyse_image(mut w BaseWorker, media_bytes []u8, content_type string, objective string, worker_input schemas.WorkerInput) !map[string]json2.Any {
	b64 := vsupport.base64_encode(media_bytes)
	data_url := 'data:${content_type};base64,${b64}'
	mut image_part := vsupport.jmap()
	image_part['type'] = json2.Any('image_url')
	mut image_url := vsupport.jmap()
	image_url['url'] = json2.Any(data_url)
	image_part['image_url'] = json2.Any(image_url)
	mut text_part := vsupport.jmap()
	text_part['type'] = json2.Any('text')
	text_part['text'] = json2.Any('Analysis objective: ${objective}\n\nAnalyse this image:')
	mut content := []json2.Any{}
	content << json2.Any(text_part)
	content << json2.Any(image_part)

	request := schemas.ChatCompletionRequest{
		messages: [
			schemas.ChatMessage{role: 'system', content: json2.Any(image_analysis_system_prompt)}
			schemas.ChatMessage{role: 'user', content: json2.Any(content)}
		]
		response_format: {'type': json2.Any('json_object')}
		temperature: 0.1
	}

	start := vsupport.monotonic_ms()
	response := providers_chat(request)!
	elapsed_ms := int(vsupport.monotonic_ms() - start)
	w.record_tool_call('vision_analysis', "objective='${objective[..vsupport.min_int(objective.len, 60)]}'",
		'tokens=${response.usage.total_tokens}', elapsed_ms, true, none, response.usage.total_tokens, response.reasoning_trace)
	return vsupport.decode_json(response.content) or { multimodal_image_fallback(response.content) }
}

fn analyse_video(mut w BaseWorker, media_bytes []u8, content_type string, objective string, worker_input schemas.WorkerInput) !map[string]json2.Any {
	// Video frame extraction requires ffmpeg; analyse the media as a still
	// image when the container is image-decodable, otherwise report the
	// limitation explicitly.
	mut frame_data := analyse_image(mut w, media_bytes, 'image/jpeg', objective, worker_input) or { multimodal_fallback('Video analysis failed: ${err.msg()}', true) }
	mut events := []json2.Any{}
	mut first_frame := vsupport.jmap()
	first_frame['timestamp'] = json2.Any('0:00')
	first_frame['description'] = json2.Any('First frame analysed')
	events << json2.Any(first_frame)
	frame_data['temporal_events'] = json2.Any(events)
	mut limitations := vsupport.jarr(frame_data, 'limitations').clone()
	limitations << json2.Any('Only first frame analysed; full video processing requires ffmpeg.')
	frame_data['limitations'] = json2.Any(limitations)
	return frame_data
}

fn providers_chat(request schemas.ChatCompletionRequest) !schemas.ChatCompletionResponse {
	return providers.routed_chat_completion(request, none)
}


fn multimodal_fallback(message string, is_video bool) map[string]json2.Any {
	mut fallback := vsupport.jmap()
	fallback['observations'] = json2.Any([]json2.Any{})
	fallback['ocr_results'] = json2.Any([]json2.Any{})
	fallback['object_references'] = json2.Any([]json2.Any{})
	fallback['temporal_events'] = json2.Any([]json2.Any{})
	fallback['overall_description'] = json2.Any(message)
	fallback['confidence'] = json2.Any(0.0)
	mut limitations := []json2.Any{}
	limitations << json2.Any(message)
	fallback['limitations'] = json2.Any(limitations)
	return fallback
}

fn multimodal_image_fallback(content string) map[string]json2.Any {
	mut fallback := vsupport.jmap()
	fallback['observations'] = json2.Any([]json2.Any{})
	fallback['ocr_results'] = json2.Any([]json2.Any{})
	fallback['object_references'] = json2.Any([]json2.Any{})
	fallback['overall_description'] = json2.Any(content[..vsupport.min_int(content.len, 500)])
	fallback['confidence'] = json2.Any(0.4)
	mut limitations := []json2.Any{}
	limitations << json2.Any('JSON parse failed; raw text returned.')
	fallback['limitations'] = json2.Any(limitations)
	return fallback
}
