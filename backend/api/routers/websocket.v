module routers

import vsupport
import core
import models
import json2

pub fn websocket_router() vsupport.Router {
	mut router := vsupport.new_router()
	router.ws('/ws/tasks/{task_id}', task_progress_ws)
	return router
}

fn task_progress_ws(mut conn vsupport.WsConn, params map[string]string) {
	task_id_raw := params['task_id'] or { '' }
	vsupport.uuid_parse(task_id_raw) or {
		conn.send_close(1008) or {}
		return
	}

	mut db := core.get_db() or {
		conn.send_close(1011) or {}
		return
	}
	rows := vsupport.db_query(mut db, 'SELECT ${models.task_select_cols()} FROM tasks WHERE id = $1', [task_id_raw]) or {
		vsupport.db_close(mut db) or {}
		conn.send_close(1008) or {}
		return
	}
	vsupport.db_close(mut db) or {}
	if rows.len == 0 {
		conn.send_close(1008) or {}
		return
	}

	mut status := ''
	if rows.len > 0 {
		task := models.task_from_row(rows[0])
		status = task.status
	}
	mut initial := vsupport.jmap()
	initial['event'] = json2.Any('task_status')
	initial['task_id'] = json2.Any(task_id_raw)
	initial['status'] = json2.Any(status)
	initial['message'] = json2.Any('Connected to task progress stream.')
	conn.send_json(initial) or {}

	channel := 'task:${task_id_raw}:progress'
	mut subscriber := core.subscribe_messages(channel) or {
		conn.close()
		return
	}
	defer {
		subscriber.close()
	}

	mut last_ping := vsupport.monotonic_ms()
	for {
		messages := subscriber.next_message(30000) or { break }
		if messages.len > 0 {
			payload := messages[0]
			conn.send_json(vsupport.obj_from_jv(payload)) or { break }
			continue
		}
		if vsupport.monotonic_ms() - last_ping >= 30000 {
			mut ping := vsupport.jmap()
			ping['event'] = json2.Any('ping')
			conn.send_json(ping) or { break }
			last_ping = vsupport.monotonic_ms()
		}
	}
	conn.close()
}
