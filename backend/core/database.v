@[has_globals]
module core

import vsupport

pub struct Base {}

__global core_database_initialized bool

pub fn init_database() ! {
	if core_database_initialized {
		return
	}
	vsupport.db_connect(settings().async_database_url())!
	core_database_initialized = true
}

pub fn get_db() !&vsupport.DbSession {
	mut session := vsupport.db_open()!
	// session-level settings applied to every new connection
	vsupport.db_exec(mut session, "SET timezone = 'UTC'", []) or {}
	vsupport.db_exec(mut session, "SET statement_timeout = '60s'", []) or {}
	vsupport.db_exec(mut session, "SET lock_timeout = '10s'", []) or {}
	return session
}

pub fn get_db_context() !&vsupport.DbSession {
	return get_db()
}

pub fn check_db_health() bool {
	mut session := vsupport.db_open() or { return false }
	defer {
		vsupport.db_close(mut session) or {}
	}
	vsupport.db_exec(mut session, 'SELECT 1', []) or { return false }
	return true
}

pub fn dispose_engine() {
	vsupport.db_dispose() or {}
	core_database_initialized = false
}
