"""
AgentOS – Task and subtask state machine with transactional transitions.

All state transitions are validated against the allowed-transitions map before
being persisted.  Every transition is recorded as an immutable audit event.
"""

from __future__ import annotations

import enum
from datetime import datetime, timezone
from typing import FrozenSet, Mapping, Optional, Tuple


# ── Task states ───────────────────────────────────────────────────────────────

class TaskStatus(str, enum.Enum):
    CREATED          = "CREATED"
    CLASSIFYING      = "CLASSIFYING"
    PLANNING         = "PLANNING"
    AWAITING_APPROVAL = "AWAITING_APPROVAL"
    QUEUED           = "QUEUED"
    RUNNING          = "RUNNING"
    VALIDATING       = "VALIDATING"
    REPAIRING        = "REPAIRING"
    AGGREGATING      = "AGGREGATING"
    REVIEWING        = "REVIEWING"
    COMPLETED        = "COMPLETED"
    FAILED           = "FAILED"
    CANCELLED        = "CANCELLED"
    BLOCKED          = "BLOCKED"


# ── Subtask states ─────────────────────────────────────────────────────────────

class SubtaskStatus(str, enum.Enum):
    PENDING      = "PENDING"
    QUEUED       = "QUEUED"
    RUNNING      = "RUNNING"
    VALIDATING   = "VALIDATING"
    REPAIRING    = "REPAIRING"
    COMPLETED    = "COMPLETED"
    FAILED       = "FAILED"
    CANCELLED    = "CANCELLED"
    BLOCKED      = "BLOCKED"
    SKIPPED      = "SKIPPED"


# ── Allowed task transitions ──────────────────────────────────────────────────

_TASK_TRANSITIONS: Mapping[TaskStatus, FrozenSet[TaskStatus]] = {
    TaskStatus.CREATED: frozenset({
        TaskStatus.CLASSIFYING,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.CLASSIFYING: frozenset({
        TaskStatus.PLANNING,
        TaskStatus.AWAITING_APPROVAL,
        TaskStatus.QUEUED,        # direct response – no plan needed
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.PLANNING: frozenset({
        TaskStatus.AWAITING_APPROVAL,
        TaskStatus.QUEUED,
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.AWAITING_APPROVAL: frozenset({
        TaskStatus.QUEUED,
        TaskStatus.CANCELLED,
        TaskStatus.FAILED,
    }),
    TaskStatus.QUEUED: frozenset({
        TaskStatus.RUNNING,
        TaskStatus.CANCELLED,
        TaskStatus.FAILED,
    }),
    TaskStatus.RUNNING: frozenset({
        TaskStatus.VALIDATING,
        TaskStatus.REPAIRING,
        TaskStatus.AGGREGATING,
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
        TaskStatus.BLOCKED,
    }),
    TaskStatus.VALIDATING: frozenset({
        TaskStatus.AGGREGATING,
        TaskStatus.REPAIRING,
        TaskStatus.RUNNING,       # re-dispatched after repair
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.REPAIRING: frozenset({
        TaskStatus.RUNNING,
        TaskStatus.QUEUED,
        TaskStatus.VALIDATING,
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.AGGREGATING: frozenset({
        TaskStatus.REVIEWING,
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.REVIEWING: frozenset({
        TaskStatus.COMPLETED,
        TaskStatus.REPAIRING,
        TaskStatus.FAILED,
        TaskStatus.CANCELLED,
    }),
    TaskStatus.COMPLETED:  frozenset(),   # terminal
    TaskStatus.FAILED:     frozenset(),   # terminal
    TaskStatus.CANCELLED:  frozenset(),   # terminal
    TaskStatus.BLOCKED: frozenset({
        TaskStatus.RUNNING,
        TaskStatus.CANCELLED,
        TaskStatus.FAILED,
    }),
}


# ── Allowed subtask transitions ────────────────────────────────────────────────

_SUBTASK_TRANSITIONS: Mapping[SubtaskStatus, FrozenSet[SubtaskStatus]] = {
    SubtaskStatus.PENDING: frozenset({
        SubtaskStatus.QUEUED,
        SubtaskStatus.CANCELLED,
        SubtaskStatus.BLOCKED,
        SubtaskStatus.SKIPPED,
    }),
    SubtaskStatus.QUEUED: frozenset({
        SubtaskStatus.RUNNING,
        SubtaskStatus.CANCELLED,
        SubtaskStatus.FAILED,
    }),
    SubtaskStatus.RUNNING: frozenset({
        SubtaskStatus.VALIDATING,
        SubtaskStatus.REPAIRING,
        SubtaskStatus.FAILED,
        SubtaskStatus.CANCELLED,
        SubtaskStatus.BLOCKED,
    }),
    SubtaskStatus.VALIDATING: frozenset({
        SubtaskStatus.COMPLETED,
        SubtaskStatus.REPAIRING,
        SubtaskStatus.FAILED,
        SubtaskStatus.CANCELLED,
    }),
    SubtaskStatus.REPAIRING: frozenset({
        SubtaskStatus.QUEUED,
        SubtaskStatus.RUNNING,
        SubtaskStatus.FAILED,
        SubtaskStatus.CANCELLED,
    }),
    SubtaskStatus.COMPLETED: frozenset(),
    SubtaskStatus.FAILED:    frozenset(),
    SubtaskStatus.CANCELLED: frozenset(),
    SubtaskStatus.BLOCKED: frozenset({
        SubtaskStatus.QUEUED,
        SubtaskStatus.CANCELLED,
    }),
    SubtaskStatus.SKIPPED: frozenset(),
}


# ── Validation helpers ────────────────────────────────────────────────────────

class InvalidTransitionError(ValueError):
    """Raised when a requested state transition is not allowed."""

    def __init__(self, current: str, requested: str, entity: str = "task") -> None:
        super().__init__(
            f"Invalid {entity} state transition: {current!r} → {requested!r}"
        )
        self.current = current
        self.requested = requested
        self.entity = entity


def validate_task_transition(
    current: TaskStatus,
    requested: TaskStatus,
) -> None:
    """
    Raise InvalidTransitionError if the transition is not permitted.

    This is a pure validation function – it does not perform any I/O.
    """
    allowed = _TASK_TRANSITIONS.get(current, frozenset())
    if requested not in allowed:
        raise InvalidTransitionError(current.value, requested.value, entity="task")


def validate_subtask_transition(
    current: SubtaskStatus,
    requested: SubtaskStatus,
) -> None:
    """
    Raise InvalidTransitionError if the subtask transition is not permitted.
    """
    allowed = _SUBTASK_TRANSITIONS.get(current, frozenset())
    if requested not in allowed:
        raise InvalidTransitionError(
            current.value, requested.value, entity="subtask"
        )


def is_terminal_task_status(status: TaskStatus) -> bool:
    """Return True if no further transitions are possible for a task."""
    return not bool(_TASK_TRANSITIONS.get(status, frozenset()))


def is_terminal_subtask_status(status: SubtaskStatus) -> bool:
    """Return True if no further transitions are possible for a subtask."""
    return not bool(_SUBTASK_TRANSITIONS.get(status, frozenset()))


def reachable_task_statuses(current: TaskStatus) -> FrozenSet[TaskStatus]:
    """Return the set of statuses reachable from the current task status."""
    return _TASK_TRANSITIONS.get(current, frozenset())


def reachable_subtask_statuses(
    current: SubtaskStatus,
) -> FrozenSet[SubtaskStatus]:
    """Return the set of statuses reachable from the current subtask status."""
    return _SUBTASK_TRANSITIONS.get(current, frozenset())


def now_utc() -> datetime:
    """Return the current moment in UTC (timezone-aware)."""
    return datetime.now(tz=timezone.utc)
