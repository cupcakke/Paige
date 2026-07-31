"""
Tests for the task and subtask state machines.
"""

from __future__ import annotations

import pytest

from core.state_machine import (
    InvalidTransitionError,
    SubtaskStatus,
    TaskStatus,
    is_terminal_subtask_status,
    is_terminal_task_status,
    reachable_subtask_statuses,
    reachable_task_statuses,
    validate_subtask_transition,
    validate_task_transition,
)


class TestTaskStateMachine:
    def test_valid_transition_created_to_classifying(self):
        validate_task_transition(TaskStatus.CREATED, TaskStatus.CLASSIFYING)

    def test_valid_transition_classifying_to_planning(self):
        validate_task_transition(TaskStatus.CLASSIFYING, TaskStatus.PLANNING)

    def test_valid_transition_planning_to_awaiting_approval(self):
        validate_task_transition(TaskStatus.PLANNING, TaskStatus.AWAITING_APPROVAL)

    def test_valid_transition_awaiting_approval_to_queued(self):
        validate_task_transition(TaskStatus.AWAITING_APPROVAL, TaskStatus.QUEUED)

    def test_valid_transition_queued_to_running(self):
        validate_task_transition(TaskStatus.QUEUED, TaskStatus.RUNNING)

    def test_valid_transition_running_to_validating(self):
        validate_task_transition(TaskStatus.RUNNING, TaskStatus.VALIDATING)

    def test_valid_transition_validating_to_aggregating(self):
        validate_task_transition(TaskStatus.VALIDATING, TaskStatus.AGGREGATING)

    def test_valid_transition_aggregating_to_reviewing(self):
        validate_task_transition(TaskStatus.AGGREGATING, TaskStatus.REVIEWING)

    def test_valid_transition_reviewing_to_completed(self):
        validate_task_transition(TaskStatus.REVIEWING, TaskStatus.COMPLETED)

    def test_valid_transition_running_to_failed(self):
        validate_task_transition(TaskStatus.RUNNING, TaskStatus.FAILED)

    def test_valid_transition_any_to_cancelled(self):
        for status in (
            TaskStatus.CREATED,
            TaskStatus.CLASSIFYING,
            TaskStatus.PLANNING,
            TaskStatus.AWAITING_APPROVAL,
            TaskStatus.QUEUED,
            TaskStatus.RUNNING,
        ):
            validate_task_transition(status, TaskStatus.CANCELLED)

    def test_invalid_transition_completed_to_running(self):
        with pytest.raises(InvalidTransitionError) as exc_info:
            validate_task_transition(TaskStatus.COMPLETED, TaskStatus.RUNNING)
        assert "task" in str(exc_info.value)
        assert exc_info.value.current == "COMPLETED"
        assert exc_info.value.requested == "RUNNING"

    def test_invalid_transition_failed_to_completed(self):
        with pytest.raises(InvalidTransitionError):
            validate_task_transition(TaskStatus.FAILED, TaskStatus.COMPLETED)

    def test_invalid_transition_created_to_completed(self):
        with pytest.raises(InvalidTransitionError):
            validate_task_transition(TaskStatus.CREATED, TaskStatus.COMPLETED)

    def test_terminal_states(self):
        assert is_terminal_task_status(TaskStatus.COMPLETED)
        assert is_terminal_task_status(TaskStatus.FAILED)
        assert is_terminal_task_status(TaskStatus.CANCELLED)
        assert not is_terminal_task_status(TaskStatus.RUNNING)
        assert not is_terminal_task_status(TaskStatus.QUEUED)

    def test_reachable_statuses_from_created(self):
        reachable = reachable_task_statuses(TaskStatus.CREATED)
        assert TaskStatus.CLASSIFYING in reachable
        assert TaskStatus.CANCELLED in reachable
        assert TaskStatus.COMPLETED not in reachable

    def test_reachable_statuses_from_terminal(self):
        for terminal in (TaskStatus.COMPLETED, TaskStatus.FAILED, TaskStatus.CANCELLED):
            assert len(reachable_task_statuses(terminal)) == 0


class TestSubtaskStateMachine:
    def test_valid_transition_pending_to_queued(self):
        validate_subtask_transition(SubtaskStatus.PENDING, SubtaskStatus.QUEUED)

    def test_valid_transition_queued_to_running(self):
        validate_subtask_transition(SubtaskStatus.QUEUED, SubtaskStatus.RUNNING)

    def test_valid_transition_running_to_validating(self):
        validate_subtask_transition(SubtaskStatus.RUNNING, SubtaskStatus.VALIDATING)

    def test_valid_transition_validating_to_completed(self):
        validate_subtask_transition(SubtaskStatus.VALIDATING, SubtaskStatus.COMPLETED)

    def test_valid_transition_validating_to_repairing(self):
        validate_subtask_transition(SubtaskStatus.VALIDATING, SubtaskStatus.REPAIRING)

    def test_invalid_transition_completed_to_running(self):
        with pytest.raises(InvalidTransitionError):
            validate_subtask_transition(SubtaskStatus.COMPLETED, SubtaskStatus.RUNNING)

    def test_invalid_transition_pending_to_completed(self):
        with pytest.raises(InvalidTransitionError):
            validate_subtask_transition(SubtaskStatus.PENDING, SubtaskStatus.COMPLETED)

    def test_terminal_states(self):
        assert is_terminal_subtask_status(SubtaskStatus.COMPLETED)
        assert is_terminal_subtask_status(SubtaskStatus.FAILED)
        assert is_terminal_subtask_status(SubtaskStatus.CANCELLED)
        assert is_terminal_subtask_status(SubtaskStatus.SKIPPED)
        assert not is_terminal_subtask_status(SubtaskStatus.RUNNING)

    def test_error_message_contains_statuses(self):
        with pytest.raises(InvalidTransitionError) as exc_info:
            validate_subtask_transition(SubtaskStatus.COMPLETED, SubtaskStatus.QUEUED)
        error_msg = str(exc_info.value)
        assert "COMPLETED" in error_msg
        assert "QUEUED" in error_msg
