"""
AgentOS – Celery task definitions for the orchestrator.

Each task dispatches the appropriate worker, handles retries with exponential
back-off, enforces budget limits, and records audit events via the orchestrator
service.  All database interactions use a synchronous SQLAlchemy session so
they work within Celery's sync context.
"""

from __future__ import annotations

import asyncio
import json
import uuid
from typing import Any, Dict

from celery import Task
from celery.utils.log import get_task_logger

from core.config import settings
from services.orchestrator.celery_app import celery_app

logger = get_task_logger(__name__)

# ── Worker registry ──────────────────────────────────────────────────────────
# Maps capability_class → worker class (imported lazily to avoid circular deps)

WORKER_REGISTRY: Dict[str, str] = {
    "research":             "services.workers.research.ResearchWorker",
    "document_extraction":  "services.workers.document.DocumentExtractionWorker",
    "browser_automation":   "services.workers.browser.BrowserAutomationWorker",
    "data_analysis":        "services.workers.data_analysis.DataAnalysisWorker",
    "code_generation":      "services.workers.code_generation.CodeGenerationWorker",
    "code_execution":       "services.workers.code_execution.CodeExecutionWorker",
    "multimodal_analysis":  "services.workers.multimodal.MultimodalAnalysisWorker",
    "verification":         "services.workers.verification.VerificationWorker",
    "synthesis":            "services.workers.synthesis.SynthesisWorker",
}


def _get_worker_instance(capability_class: str):
    """Import and instantiate the worker class for the given capability."""
    import importlib

    worker_path = WORKER_REGISTRY.get(capability_class)
    if not worker_path:
        raise ValueError(f"No worker registered for capability class: {capability_class!r}")

    module_path, class_name = worker_path.rsplit(".", 1)
    module = importlib.import_module(module_path)
    worker_cls = getattr(module, class_name)
    return worker_cls()


def _run_async(coro):
    """Run an async coroutine from a synchronous Celery task."""
    loop = asyncio.new_event_loop()
    try:
        return loop.run_until_complete(coro)
    finally:
        loop.close()


async def _execute_subtask_async(subtask_id: str, task_id: str) -> Dict[str, Any]:
    """
    Core async implementation of subtask execution.

    Loads the subtask from DB, runs the appropriate worker, records the result,
    and transitions state accordingly.
    """
    from sqlalchemy import select

    from core.database import AsyncSessionLocal
    from core.state_machine import SubtaskStatus, TaskStatus, now_utc, validate_subtask_transition
    from models.event import TaskEvent
    from models.subtask import Subtask
    from models.task import Task
    from schemas.worker import WorkerInput
    from services.orchestrator.budget import BudgetExceededError, check_budget, record_usage
    from services.validation.engine import ValidationEngine, create_repair_spec

    async with AsyncSessionLocal() as db:
        # Load subtask + task
        subtask_result = await db.execute(
            select(Subtask).where(Subtask.id == uuid.UUID(subtask_id))
        )
        subtask: Subtask = subtask_result.scalar_one()

        task_result = await db.execute(
            select(Task).where(Task.id == uuid.UUID(task_id))
        )
        task: Task = task_result.scalar_one()

        # Transition to RUNNING
        validate_subtask_transition(SubtaskStatus(subtask.status), SubtaskStatus.RUNNING)
        from datetime import datetime, timezone
        subtask.status = SubtaskStatus.RUNNING.value
        subtask.started_at = now_utc()
        db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                subtask_id=subtask.id,
                event_type="SUBTASK_STATUS_CHANGED",
                actor_type="orchestrator",
                actor_id="celery_worker",
                from_status=SubtaskStatus.QUEUED.value,
                to_status=SubtaskStatus.RUNNING.value,
                correlation_id=subtask.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await db.commit()

        # Build WorkerInput (minimal scoped context)
        worker_input = WorkerInput(
            subtask_id=subtask.id,
            task_id=task.id,
            capability_class=subtask.capability_class,
            objective=subtask.objective,
            inputs=subtask.inputs or {},
            acceptance_criteria=subtask.acceptance_criteria or [],
            max_retries=subtask.max_retries,
            max_time_budget_seconds=subtask.max_time_budget_seconds,
            max_cost_budget_usd=subtask.max_cost_budget_usd,
            risk_level=subtask.risk_level,
            worker_config=subtask.worker_config or {},
            correlation_id=subtask.correlation_id,
        )

        # Budget check
        try:
            await check_budget(str(task.id), task.max_cost_usd or 5.0)
        except BudgetExceededError as exc:
            subtask.status = SubtaskStatus.FAILED.value
            subtask.error_code = "BUDGET_EXCEEDED"
            subtask.error_message = str(exc)
            subtask.failed_at = now_utc()
            db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    subtask_id=subtask.id,
                    event_type="BUDGET_EXCEEDED",
                    actor_type="orchestrator",
                    from_status=SubtaskStatus.RUNNING.value,
                    to_status=SubtaskStatus.FAILED.value,
                    reason=str(exc),
                    correlation_id=subtask.correlation_id,
                    occurred_at=now_utc(),
                )
            )
            await db.commit()
            return {"status": "failed", "reason": "budget_exceeded"}

        # Run the worker
        worker = _get_worker_instance(subtask.capability_class)
        result = await worker.execute(worker_input)

        from services.reasoning_trace import persist_reasoning_trace

        for tool_call in result.tool_call_records:
            await persist_reasoning_trace(
                db,
                task_id=task.id,
                subtask_id=subtask.id,
                reasoning_trace=tool_call.reasoning_trace,
                actor_id=tool_call.tool_name,
                correlation_id=subtask.correlation_id,
                metadata={
                    "tool_name": tool_call.tool_name,
                    "tokens_used": tool_call.tokens_used,
                    "elapsed_ms": tool_call.elapsed_ms,
                },
            )

        # Record resource usage in budget tracker
        if result.resource_usage and result.resource_usage.cost_usd:
            await record_usage(
                task_id=str(task.id),
                cost_usd=result.resource_usage.cost_usd,
                tokens=result.resource_usage.tokens_total or 0,
            )

        # Update task-level cost counters in DB
        if result.resource_usage:
            task.actual_cost_usd = (task.actual_cost_usd or 0.0) + (
                result.resource_usage.cost_usd or 0.0
            )
            task.total_tokens_used = (task.total_tokens_used or 0) + (
                result.resource_usage.tokens_total or 0
            )

        # Validate the result
        validation_engine = ValidationEngine(db)
        validation_report = await validation_engine.validate_subtask_result(
            subtask=subtask,
            result=result,
            task_category=task.task_category,
        )

        if validation_report.overall_passed:
            subtask.status = SubtaskStatus.COMPLETED.value
            subtask.completed_at = now_utc()
            subtask.result_key = (
                result.output_keys[0] if result.output_keys else None
            )
            db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    subtask_id=subtask.id,
                    event_type="SUBTASK_STATUS_CHANGED",
                    actor_type="orchestrator",
                    from_status=SubtaskStatus.VALIDATING.value,
                    to_status=SubtaskStatus.COMPLETED.value,
                    reason="Validation passed",
                    correlation_id=subtask.correlation_id,
                    occurred_at=now_utc(),
                )
            )
        else:
            if validation_report.requires_user_escalation:
                subtask.status = SubtaskStatus.FAILED.value
                subtask.error_code = "VALIDATION_ESCALATED"
                subtask.error_message = validation_report.escalation_reason
                subtask.failed_at = now_utc()
            else:
                subtask.status = SubtaskStatus.REPAIRING.value
                subtask.retry_count += 1
                subtask.error_message = validation_report.repair_recommendation

            db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    subtask_id=subtask.id,
                    event_type="SUBTASK_STATUS_CHANGED",
                    actor_type="orchestrator",
                    from_status=SubtaskStatus.VALIDATING.value,
                    to_status=subtask.status,
                    reason=validation_report.repair_recommendation or "Validation failed",
                    correlation_id=subtask.correlation_id,
                    occurred_at=now_utc(),
                )
            )

        await db.commit()

        # Publish progress event to Redis pub/sub for WebSocket broadcast
        from core.redis_client import publish
        await publish(
            f"task:{task_id}:progress",
            {
                "event": "subtask_update",
                "subtask_id": subtask_id,
                "status": subtask.status,
                "label": subtask.label,
                "elapsed_seconds": result.elapsed_seconds,
                "confidence": result.confidence_estimate,
            },
        )

        # Advance the DAG: dispatch newly-unblocked subtasks, and transition
        # the task to AGGREGATING once all subtasks are terminal.
        from services.orchestrator.service import OrchestratorService

        orchestrator = OrchestratorService(db)
        await orchestrator.advance_task(task)
        await db.commit()

        # If aggregation is now due, run it inline so the task actually
        # reaches a terminal REVIEWING/COMPLETED state instead of stalling.
        if task.status == TaskStatus.AGGREGATING.value:
            from services.aggregator.service import AggregatorService

            try:
                await AggregatorService(db).aggregate(task)
                await db.commit()
            except Exception as exc:
                logger.error(
                    "Aggregation failed", task_id=task_id, error=str(exc), exc_info=True
                )
                task.status = TaskStatus.FAILED.value
                task.error_code = "AGGREGATION_ERROR"
                task.error_message = str(exc)
                task.failed_at = now_utc()
                await db.commit()

        return {
            "status": subtask.status,
            "validation_passed": validation_report.overall_passed,
            "confidence": result.confidence_estimate,
        }


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_default",
    bind=True,
    max_retries=3,
    default_retry_delay=30,
    acks_late=True,
    reject_on_worker_lost=True,
)
def run_subtask_default(self: Task, subtask_id: str, task_id: str) -> dict:
    """Generic subtask execution task (default queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        logger.error("Subtask failed: %s", exc, exc_info=True)
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 30)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_research",
    bind=True,
    max_retries=3,
    default_retry_delay=60,
    acks_late=True,
)
def run_subtask_research(self: Task, subtask_id: str, task_id: str) -> dict:
    """Research subtask execution (research queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 60)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_code_exec",
    bind=True,
    max_retries=2,
    default_retry_delay=30,
    acks_late=True,
    time_limit=settings.CELERY_TASK_TIME_LIMIT,
)
def run_subtask_code_exec(self: Task, subtask_id: str, task_id: str) -> dict:
    """Code execution subtask (code_exec queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 30)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_browser",
    bind=True,
    max_retries=2,
    default_retry_delay=30,
    acks_late=True,
)
def run_subtask_browser(self: Task, subtask_id: str, task_id: str) -> dict:
    """Browser automation subtask (browser queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 30)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_multimodal",
    bind=True,
    max_retries=2,
    default_retry_delay=30,
    acks_late=True,
)
def run_subtask_multimodal(self: Task, subtask_id: str, task_id: str) -> dict:
    """Multimodal analysis subtask (multimodal queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 30)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_verification",
    bind=True,
    max_retries=3,
    default_retry_delay=15,
    acks_late=True,
)
def run_subtask_verification(self: Task, subtask_id: str, task_id: str) -> dict:
    """Verification subtask (verification queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 15)


@celery_app.task(
    name="services.orchestrator.tasks.run_subtask_synthesis",
    bind=True,
    max_retries=2,
    default_retry_delay=30,
    acks_late=True,
)
def run_subtask_synthesis(self: Task, subtask_id: str, task_id: str) -> dict:
    """Synthesis subtask (synthesis queue)."""
    try:
        return _run_async(_execute_subtask_async(subtask_id, task_id))
    except Exception as exc:
        raise self.retry(exc=exc, countdown=2 ** self.request.retries * 30)
