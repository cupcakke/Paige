"""
AgentOS – Orchestrator service.

Reads the task graph, schedules runnable subtasks, honours dependency
completion, enforces tenant limits, applies per-task budgets, and caps
concurrent isolated executions.

The orchestrator uses a queue-based worker model (Celery) with configurable
concurrency controls at global, tenant, task, and capability levels.
"""

from __future__ import annotations

import uuid
from typing import Dict, List, Optional, Set

from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.redis_client import acquire_lock, get_redis
from core.state_machine import SubtaskStatus, TaskStatus, now_utc, validate_task_transition
from models.event import TaskEvent
from models.plan import TaskPlan
from models.subtask import Subtask
from models.task import Task
from services.orchestrator.budget import check_budget

logger = get_logger(__name__)

# ── Queue routing by capability class ────────────────────────────────────────
_CAPABILITY_QUEUE: Dict[str, str] = {
    "research":             "research",
    "document_extraction":  "default",
    "browser_automation":   "browser",
    "data_analysis":        "default",
    "code_generation":      "default",
    "code_execution":       "code_exec",
    "multimodal_analysis":  "multimodal",
    "verification":         "verification",
    "synthesis":            "synthesis",
}

_CAPABILITY_TASK_NAME: Dict[str, str] = {
    "research":             "services.orchestrator.tasks.run_subtask_research",
    "document_extraction":  "services.orchestrator.tasks.run_subtask_default",
    "browser_automation":   "services.orchestrator.tasks.run_subtask_browser",
    "data_analysis":        "services.orchestrator.tasks.run_subtask_default",
    "code_generation":      "services.orchestrator.tasks.run_subtask_default",
    "code_execution":       "services.orchestrator.tasks.run_subtask_code_exec",
    "multimodal_analysis":  "services.orchestrator.tasks.run_subtask_multimodal",
    "verification":         "services.orchestrator.tasks.run_subtask_verification",
    "synthesis":            "services.orchestrator.tasks.run_subtask_synthesis",
}


class OrchestratorService:
    """Schedules and manages subtask execution for a task."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def schedule_task(self, task: Task) -> None:
        """
        Transition a task to RUNNING and dispatch all immediately runnable
        subtasks to the Celery queue.

        This method is idempotent: if subtasks are already queued or running,
        it will not re-dispatch them.
        """
        validate_task_transition(TaskStatus(task.status), TaskStatus.RUNNING)
        task.status = TaskStatus.RUNNING.value
        from datetime import datetime, timezone
        task.started_at = now_utc()
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_STATUS_CHANGED",
                actor_type="orchestrator",
                from_status=TaskStatus.QUEUED.value,
                to_status=TaskStatus.RUNNING.value,
                reason="Execution started by orchestrator",
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        await self._dispatch_ready_subtasks(task)

    async def advance_task(self, task: Task) -> None:
        """
        Called after one or more subtasks complete.  Dispatches any newly
        runnable subtasks and transitions the task to AGGREGATING when all
        subtasks are terminal.
        """
        await self._dispatch_ready_subtasks(task)
        await self._check_task_completion(task)

    async def _dispatch_ready_subtasks(self, task: Task) -> None:
        """
        Find all PENDING subtasks whose dependencies are COMPLETED and dispatch
        them to the Celery queue.
        """
        # Load all subtasks for this task
        result = await self._db.execute(
            select(Subtask)
            .where(Subtask.task_id == task.id)
            .order_by(Subtask.execution_order)
        )
        all_subtasks: List[Subtask] = list(result.scalars().all())

        completed_ids: Set[str] = {
            str(s.id)
            for s in all_subtasks
            if s.status == SubtaskStatus.COMPLETED.value
        }
        active_count = sum(
            1
            for s in all_subtasks
            if s.status in (SubtaskStatus.QUEUED.value, SubtaskStatus.RUNNING.value)
        )

        # Enforce task-level concurrency
        max_concurrent = min(
            settings.ORCHESTRATOR_TASK_CONCURRENCY,
            task.workspace.policy.get("task_concurrency", settings.ORCHESTRATOR_TENANT_CONCURRENCY)
            if task.workspace and task.workspace.policy
            else settings.ORCHESTRATOR_TASK_CONCURRENCY,
        )

        for subtask in all_subtasks:
            if subtask.status != SubtaskStatus.PENDING.value:
                continue
            if active_count >= max_concurrent:
                break

            # Check all dependencies are completed
            deps = subtask.dependency_ids or []
            if deps and not all(str(dep_id) in completed_ids for dep_id in deps):
                continue

            # Budget check before dispatching
            try:
                await check_budget(str(task.id), task.max_cost_usd or settings.DEFAULT_MAX_COST_USD)
            except Exception as exc:
                logger.warning(
                    "Budget exceeded before dispatching subtask",
                    task_id=str(task.id),
                    subtask_id=str(subtask.id),
                    error=str(exc),
                )
                subtask.status = SubtaskStatus.FAILED.value
                subtask.error_code = "BUDGET_EXCEEDED"
                subtask.error_message = str(exc)
                subtask.failed_at = now_utc()
                self._db.add(subtask)
                continue

            # Dispatch to Celery
            celery_task_name = _CAPABILITY_TASK_NAME.get(
                subtask.capability_class,
                "services.orchestrator.tasks.run_subtask_default",
            )
            queue = _CAPABILITY_QUEUE.get(subtask.capability_class, "default")

            from services.orchestrator.celery_app import celery_app

            celery_result = celery_app.send_task(
                celery_task_name,
                args=[str(subtask.id), str(task.id)],
                queue=queue,
                task_id=str(uuid.uuid4()),
            )

            # Transition subtask to QUEUED
            subtask.status = SubtaskStatus.QUEUED.value
            subtask.queued_at = now_utc()
            subtask.celery_task_id = celery_result.id
            subtask.worker_type = subtask.capability_class
            self._db.add(subtask)

            self._db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    subtask_id=subtask.id,
                    event_type="SUBTASK_STATUS_CHANGED",
                    actor_type="orchestrator",
                    from_status=SubtaskStatus.PENDING.value,
                    to_status=SubtaskStatus.QUEUED.value,
                    reason=f"Dispatched to {queue} queue",
                    event_metadata={"celery_task_id": celery_result.id, "queue": queue},
                    correlation_id=subtask.correlation_id,
                    occurred_at=now_utc(),
                )
            )

            active_count += 1
            logger.info(
                "Subtask dispatched",
                subtask_id=str(subtask.id),
                label=subtask.label,
                queue=queue,
                celery_task_id=celery_result.id,
            )

        await self._db.flush()

    async def _check_task_completion(self, task: Task) -> None:
        """
        Transition the task to AGGREGATING when all subtasks are terminal.
        """
        result = await self._db.execute(
            select(Subtask).where(Subtask.task_id == task.id)
        )
        all_subtasks: List[Subtask] = list(result.scalars().all())

        terminal_statuses = {
            SubtaskStatus.COMPLETED.value,
            SubtaskStatus.FAILED.value,
            SubtaskStatus.CANCELLED.value,
            SubtaskStatus.SKIPPED.value,
        }
        non_terminal = [s for s in all_subtasks if s.status not in terminal_statuses]

        if non_terminal:
            return  # Still running

        all_completed = all(
            s.status == SubtaskStatus.COMPLETED.value for s in all_subtasks
        )

        if not all_completed:
            # Some subtasks failed without recovery; check if repair budget is exceeded
            failed = [s for s in all_subtasks if s.status == SubtaskStatus.FAILED.value]
            logger.warning(
                "Task has failed subtasks",
                task_id=str(task.id),
                failed_count=len(failed),
            )

        # Move to AGGREGATING regardless – aggregator will handle partial results
        if task.status == TaskStatus.RUNNING.value:
            validate_task_transition(TaskStatus(task.status), TaskStatus.AGGREGATING)
            task.status = TaskStatus.AGGREGATING.value
            self._db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    event_type="TASK_STATUS_CHANGED",
                    actor_type="orchestrator",
                    from_status=TaskStatus.RUNNING.value,
                    to_status=TaskStatus.AGGREGATING.value,
                    reason=f"All subtasks terminal. Completed: {sum(1 for s in all_subtasks if s.status == SubtaskStatus.COMPLETED.value)}/{len(all_subtasks)}",
                    correlation_id=task.correlation_id,
                    occurred_at=now_utc(),
                )
            )
            await self._db.flush()

    async def cancel_task(self, task: Task, reason: str = "Cancelled by user") -> None:
        """Cancel a running task and all its queued subtasks."""
        if task.status in (
            TaskStatus.COMPLETED.value,
            TaskStatus.CANCELLED.value,
            TaskStatus.FAILED.value,
        ):
            return

        # Revoke queued Celery tasks
        result = await self._db.execute(
            select(Subtask).where(
                Subtask.task_id == task.id,
                Subtask.status.in_(
                    [SubtaskStatus.QUEUED.value, SubtaskStatus.RUNNING.value]
                ),
            )
        )
        active_subtasks: List[Subtask] = list(result.scalars().all())

        from services.orchestrator.celery_app import celery_app

        for subtask in active_subtasks:
            if subtask.celery_task_id:
                try:
                    celery_app.control.revoke(subtask.celery_task_id, terminate=True)
                except Exception as exc:
                    logger.warning("Failed to revoke Celery task", error=str(exc))
            subtask.status = SubtaskStatus.CANCELLED.value
            self._db.add(subtask)

        prev_status = task.status
        task.status = TaskStatus.CANCELLED.value
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_STATUS_CHANGED",
                actor_type="user",
                from_status=prev_status,
                to_status=TaskStatus.CANCELLED.value,
                reason=reason,
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        logger.info("Task cancelled", task_id=str(task.id), reason=reason)
