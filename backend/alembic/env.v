module alembic

import vsupport
import core
import json2
import os

const migration_version = '001'

pub fn run_migrations(mut db vsupport.DbSession) ! {
	ensure_schema_version_table(mut db)!
	current := current_version(mut db)!
	if current == migration_version {
		return
	}
	if current != '' {
		return error('migration chain mismatch: schema at ${current}, expected ${migration_version}')
	}
	upgrade(mut db)!
	vsupport.db_exec(mut db, "INSERT INTO schema_version (version, applied_at) VALUES ($1, NOW())", [migration_version])!
	vsupport.db_commit(mut db)!
}

fn ensure_schema_version_table(mut db vsupport.DbSession) ! {
	vsupport.db_exec(mut db, 'CREATE TABLE IF NOT EXISTS schema_version (version VARCHAR(32) PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW())', [])!
	vsupport.db_commit(mut db)!
}

pub fn current_version(mut db vsupport.DbSession) !string {
	rows := vsupport.db_query(mut db, 'SELECT version FROM schema_version ORDER BY applied_at DESC LIMIT 1', []) or { return '' }
	if rows.len == 0 {
		return ''
	}
	return vsupport.row_str(rows[0], 0)
}

pub fn upgrade(mut db vsupport.DbSession) ! {
	statements := initial_schema_statements()
	for stmt in statements {
		vsupport.db_exec(mut db, stmt, [])!
	}
}

pub fn downgrade(mut db vsupport.DbSession) ! {
	for table in ['agent_memory_entries', 'capability_definitions', 'task_plans', 'artifacts', 'task_events', 'subtasks', 'tasks'] {
		vsupport.db_exec(mut db, 'DROP TABLE IF EXISTS ${table}', [])!
	}
}
