module tests

import backend.core
import vsupport

fn test_valid_transition_created_to_classifying() {
	core.validate_task_transition(core.task_status_created, core.task_status_classifying) or { assert false }
	assert true
}

fn test_valid_transition_classifying_to_planning() {
	core.validate_task_transition(core.task_status_classifying, core.task_status_planning) or { assert false }
	assert true
}

fn test_valid_transition_planning_to_awaiting_approval() {
	core.validate_task_transition(core.task_status_planning, core.task_status_awaiting_approval) or { assert false }
	assert true
}

fn test_valid_transition_awaiting_approval_to_queued() {
	core.validate_task_transition(core.task_status_awaiting_approval, core.task_status_queued) or { assert false }
	assert true
}

fn test_valid_transition_queued_to_running() {
	core.validate_task_transition(core.task_status_queued, core.task_status_running) or { assert false }
	assert true
}

fn test_valid_transition_running_to_validating() {
	core.validate_task_transition(core.task_status_running, core.task_status_validating) or { assert false }
	assert true
}

fn test_valid_transition_validating_to_aggregating() {
	core.validate_task_transition(core.task_status_validating, core.task_status_aggregating) or { assert false }
	assert true
}

fn test_valid_transition_aggregating_to_reviewing() {
	core.validate_task_transition(core.task_status_aggregating, core.task_status_reviewing) or { assert false }
	assert true
}

fn test_valid_transition_reviewing_to_completed() {
	core.validate_task_transition(core.task_status_reviewing, core.task_status_completed) or { assert false }
	assert true
}

fn test_valid_transition_running_to_failed() {
	core.validate_task_transition(core.task_status_running, core.task_status_failed) or { assert false }
	assert true
}

fn test_valid_transition_any_to_cancelled() {
	for status in [core.task_status_created, core.task_status_classifying, core.task_status_planning, core.task_status_awaiting_approval, core.task_status_queued, core.task_status_running] {
		core.validate_task_transition(status, core.task_status_cancelled) or { assert false }
	}
	assert true
}

fn test_invalid_transition_completed_to_running() {
	core.validate_task_transition(core.task_status_completed, core.task_status_running) or {
		assert err.msg().contains('task')
		assert err.msg().contains('COMPLETED')
		assert err.msg().contains('RUNNING')
		return
	}
	assert false
}

fn test_invalid_transition_failed_to_completed() {
	core.validate_task_transition(core.task_status_failed, core.task_status_completed) or { return }
	assert false
}

fn test_invalid_transition_created_to_completed() {
	core.validate_task_transition(core.task_status_created, core.task_status_completed) or { return }
	assert false
}

fn test_terminal_states() {
	assert core.is_terminal_task_status(core.task_status_completed)
	assert core.is_terminal_task_status(core.task_status_failed)
	assert core.is_terminal_task_status(core.task_status_cancelled)
	assert !core.is_terminal_task_status(core.task_status_running)
	assert !core.is_terminal_task_status(core.task_status_queued)
}

fn test_reachable_statuses_from_created() {
	reachable := core.reachable_task_statuses(core.task_status_created)
	assert core.task_status_classifying in reachable
	assert core.task_status_cancelled in reachable
	assert core.task_status_completed !in reachable
}

fn test_reachable_statuses_from_terminal() {
	for terminal in [core.task_status_completed, core.task_status_failed, core.task_status_cancelled] {
		assert core.reachable_task_statuses(terminal).len == 0
	}
}

fn test_subtask_valid_transition_pending_to_queued() {
	core.validate_subtask_transition(core.subtask_status_pending, core.subtask_status_queued) or { assert false }
	assert true
}

fn test_subtask_valid_transition_queued_to_running() {
	core.validate_subtask_transition(core.subtask_status_queued, core.subtask_status_running) or { assert false }
	assert true
}

fn test_subtask_valid_transition_running_to_validating() {
	core.validate_subtask_transition(core.subtask_status_running, core.subtask_status_validating) or { assert false }
	assert true
}

fn test_subtask_valid_transition_validating_to_completed() {
	core.validate_subtask_transition(core.subtask_status_validating, core.subtask_status_completed) or { assert false }
	assert true
}

fn test_subtask_valid_transition_validating_to_repairing() {
	core.validate_subtask_transition(core.subtask_status_validating, core.subtask_status_repairing) or { assert false }
	assert true
}

fn test_subtask_invalid_transition_completed_to_running() {
	core.validate_subtask_transition(core.subtask_status_completed, core.subtask_status_running) or { return }
	assert false
}

fn test_subtask_invalid_transition_pending_to_completed() {
	core.validate_subtask_transition(core.subtask_status_pending, core.subtask_status_completed) or { return }
	assert false
}

fn test_subtask_terminal_states() {
	assert core.is_terminal_subtask_status(core.subtask_status_completed)
	assert core.is_terminal_subtask_status(core.subtask_status_failed)
	assert core.is_terminal_subtask_status(core.subtask_status_cancelled)
	assert core.is_terminal_subtask_status(core.subtask_status_skipped)
	assert !core.is_terminal_subtask_status(core.subtask_status_running)
}

fn test_subtask_error_message_contains_statuses() {
	core.validate_subtask_transition(core.subtask_status_completed, core.subtask_status_queued) or {
		assert err.msg().contains('COMPLETED')
		assert err.msg().contains('QUEUED')
		return
	}
	assert false
}

fn test_uuid_helpers() {
	u := vsupport.uuid_v4()
	assert u.str().len == 36
	parsed := vsupport.uuid_parse(u.str()) or { vsupport.Uuid{} }
	assert parsed.str() == u.str()
}
