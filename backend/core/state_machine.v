module core

import vsupport
import time

pub type TaskStatus = string

pub const task_status_created = TaskStatus('CREATED')

pub const task_status_classifying = TaskStatus('CLASSIFYING')

pub const task_status_planning = TaskStatus('PLANNING')

pub const task_status_awaiting_approval = TaskStatus('AWAITING_APPROVAL')

pub const task_status_queued = TaskStatus('QUEUED')

pub const task_status_running = TaskStatus('RUNNING')

pub const task_status_validating = TaskStatus('VALIDATING')

pub const task_status_repairing = TaskStatus('REPAIRING')

pub const task_status_aggregating = TaskStatus('AGGREGATING')

pub const task_status_reviewing = TaskStatus('REVIEWING')

pub const task_status_completed = TaskStatus('COMPLETED')

pub const task_status_failed = TaskStatus('FAILED')

pub const task_status_cancelled = TaskStatus('CANCELLED')

pub const task_status_blocked = TaskStatus('BLOCKED')

pub type SubtaskStatus = string

pub const subtask_status_pending = SubtaskStatus('PENDING')

pub const subtask_status_queued = SubtaskStatus('QUEUED')

pub const subtask_status_running = SubtaskStatus('RUNNING')

pub const subtask_status_validating = SubtaskStatus('VALIDATING')

pub const subtask_status_repairing = SubtaskStatus('REPAIRING')

pub const subtask_status_completed = SubtaskStatus('COMPLETED')

pub const subtask_status_failed = SubtaskStatus('FAILED')

pub const subtask_status_cancelled = SubtaskStatus('CANCELLED')

pub const subtask_status_blocked = SubtaskStatus('BLOCKED')

pub const subtask_status_skipped = SubtaskStatus('SKIPPED')

pub fn task_status_from_value(v string) !TaskStatus {
	match v {
		'CREATED' { return task_status_created }
		'CLASSIFYING' { return task_status_classifying }
		'PLANNING' { return task_status_planning }
		'AWAITING_APPROVAL' { return task_status_awaiting_approval }
		'QUEUED' { return task_status_queued }
		'RUNNING' { return task_status_running }
		'VALIDATING' { return task_status_validating }
		'REPAIRING' { return task_status_repairing }
		'AGGREGATING' { return task_status_aggregating }
		'REVIEWING' { return task_status_reviewing }
		'COMPLETED' { return task_status_completed }
		'FAILED' { return task_status_failed }
		'CANCELLED' { return task_status_cancelled }
		'BLOCKED' { return task_status_blocked }
		else { return error("'${v}' is not a valid TaskStatus") }
	}
}

pub fn subtask_status_from_value(v string) !SubtaskStatus {
	match v {
		'PENDING' { return subtask_status_pending }
		'QUEUED' { return subtask_status_queued }
		'RUNNING' { return subtask_status_running }
		'VALIDATING' { return subtask_status_validating }
		'REPAIRING' { return subtask_status_repairing }
		'COMPLETED' { return subtask_status_completed }
		'FAILED' { return subtask_status_failed }
		'CANCELLED' { return subtask_status_cancelled }
		'BLOCKED' { return subtask_status_blocked }
		'SKIPPED' { return subtask_status_skipped }
		else { return error("'${v}' is not a valid SubtaskStatus") }
	}
}

pub struct InvalidTransitionError {
pub:
	current  string
	requested string
	entity   string
}

pub fn (e InvalidTransitionError) msg() string {
	return "Invalid ${e.entity} state transition: '${e.current}' -> '${e.requested}'"
}

pub fn (e InvalidTransitionError) code() int {
	return 0
}

fn task_transitions() map[string][]string {
	return {
		'CREATED':            ['CLASSIFYING', 'CANCELLED']
		'CLASSIFYING':        ['PLANNING', 'AWAITING_APPROVAL', 'QUEUED', 'FAILED', 'CANCELLED']
		'PLANNING':           ['AWAITING_APPROVAL', 'QUEUED', 'FAILED', 'CANCELLED']
		'AWAITING_APPROVAL':  ['QUEUED', 'CANCELLED', 'FAILED']
		'QUEUED':             ['RUNNING', 'CANCELLED', 'FAILED']
		'RUNNING':            ['VALIDATING', 'REPAIRING', 'AGGREGATING', 'FAILED', 'CANCELLED', 'BLOCKED']
		'VALIDATING':         ['AGGREGATING', 'REPAIRING', 'RUNNING', 'FAILED', 'CANCELLED']
		'REPAIRING':          ['RUNNING', 'QUEUED', 'VALIDATING', 'FAILED', 'CANCELLED']
		'AGGREGATING':        ['REVIEWING', 'FAILED', 'CANCELLED']
		'REVIEWING':          ['COMPLETED', 'REPAIRING', 'FAILED', 'CANCELLED']
		'COMPLETED':          []
		'FAILED':             []
		'CANCELLED':          []
		'BLOCKED':            ['RUNNING', 'CANCELLED', 'FAILED']
	}
}

fn subtask_transitions() map[string][]string {
	return {
		'PENDING':    ['QUEUED', 'CANCELLED', 'BLOCKED', 'SKIPPED']
		'QUEUED':     ['RUNNING', 'CANCELLED', 'FAILED']
		'RUNNING':    ['VALIDATING', 'REPAIRING', 'FAILED', 'CANCELLED', 'BLOCKED']
		'VALIDATING': ['COMPLETED', 'REPAIRING', 'FAILED', 'CANCELLED']
		'REPAIRING':  ['QUEUED', 'RUNNING', 'FAILED', 'CANCELLED']
		'COMPLETED':  []
		'FAILED':     []
		'CANCELLED':  []
		'BLOCKED':    ['QUEUED', 'CANCELLED']
		'SKIPPED':    []
	}
}

pub fn validate_task_transition(current TaskStatus, requested TaskStatus) ! {
	allowed := task_transitions()[current] or { []string{} }
	for a in allowed {
		if a == requested {
			return
		}
	}
	return InvalidTransitionError{
		current: current
		requested: requested
		entity: 'task'
	}
}

pub fn validate_subtask_transition(current SubtaskStatus, requested SubtaskStatus) ! {
	allowed := subtask_transitions()[current] or { []string{} }
	for a in allowed {
		if a == requested {
			return
		}
	}
	return InvalidTransitionError{
		current: current
		requested: requested
		entity: 'subtask'
	}
}

pub fn is_terminal_task_status(status TaskStatus) bool {
	allowed := task_transitions()[status] or { []string{} }
	return allowed.len == 0
}

pub fn is_terminal_subtask_status(status SubtaskStatus) bool {
	allowed := subtask_transitions()[status] or { []string{} }
	return allowed.len == 0
}

pub fn reachable_task_statuses(current TaskStatus) []string {
	return task_transitions()[current] or { []string{} }
}

pub fn reachable_subtask_statuses(current SubtaskStatus) []string {
	return subtask_transitions()[current] or { []string{} }
}

pub fn now_utc() time.Time {
	return vsupport.now_utc()
}
