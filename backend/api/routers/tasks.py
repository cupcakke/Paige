"""
AgentOS – Task CRUD and lifecycle management router.
"""

from __future__ import annotations

import json
import uuid
from typing import List, Optional

from fastapi import APIRouter, BackgroundTasks, Depends, File, Form, HTTPException, Query, Request, UploadFile, status
from sqlalchemy import desc, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from api.dependencies import _client_ip, get_session, require_rate_limit
from core.config import settings
from core.logging_config import get_logger
from core.state_machine import TaskStatus, now_utc, validate_task_transition
from models.event import TaskEvent
from models.subtask import Subtask
from models.task import Task
from schemas.intake import IntakeRequest, IntakeResponse
from schemas.task import (
    ReasoningTraceEvent,
    SubtaskSummary,
    TaskDetail,
    TaskProgressResponse,
    TaskStatusUpdate,
    TaskSummary,
)
from services.intake.service import IntakeService

logger = get_logger(__name__)
router = APIRouter(prefix="/tasks", tags=["tasks"])


# ── Submit a new task ─────────────────────────────────────────────────────────

@router.post("/", response_model=IntakeResponse, status_code=status.HTTP_202_ACCEPTED,
             dependencies=[Depends(require_rate_limit)])
async def create_task(
    http_request: Request,
    background_tasks: BackgroundTasks,
    title: str = Form(..., max_length=500),
    description: Optional[str] = Form(None, max_length=10_000),
    preferred_output_formats: Optional[str] = Form(None),
    max_cost_usd: Optional[float] = Form(None),
    max_latency_seconds: Optional[int] = Form(None),
    require_plan_approval: bool = Form(False),
    context: Optional[str] = Form(None),
    correlation_id: Optional[str] = Form(None),
    files: Optional[List[UploadFile]] = File(None),
    db: AsyncSession = Depends(get_session),
) -> IntakeResponse:
    """
    Submit a new task. Accepts multipart/form-data with optional file uploads.

    Returns immediately with a task_id that can be used to poll for progress
    or subscribe to WebSocket events.
    """
    formats: Optional[List[str]] = None
    if preferred_output_formats:
        try:
            formats = json.loads(preferred_output_formats)
        except (json.JSONDecodeError, ValueError):
            formats = [s.strip() for s in preferred_output_formats.split(",") if s.strip()]

    ctx: Optional[dict] = None
    if context:
        try:
            ctx = json.loads(context)
        except (json.JSONDecodeError, ValueError):
            ctx = {"raw": context}

    intake_req = IntakeRequest(
        title=title,
        description=description,
        preferred_output_formats=formats,
        max_cost_usd=max_cost_usd,
        max_latency_seconds=max_latency_seconds,
        require_plan_approval=require_plan_approval,
        context=ctx,
        correlation_id=correlation_id,
    )

    intake_svc = IntakeService(db)
    response = await intake_svc.create_task(
        request=intake_req,
        uploaded_files=files or [],
        rate_limit_key=f"ip:{_client_ip(http_request)}",
    )
    await db.commit()

    # Kick off the background classification+planning pipeline
    background_tasks.add_task(_run_task_pipeline, str(response.task_id))

    return response


# ── List tasks ────────────────────────────────────────────────────────────────

@router.get("/", response_model=List[TaskSummary])
async def list_tasks(
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=20, ge=1, le=100),
    status_filter: Optional[str] = Query(None, alias="status"),
    db: AsyncSession = Depends(get_session),
) -> List[TaskSummary]:
    """List all tasks."""
    stmt = (
        select(Task)
        .order_by(desc(Task.created_at))
        .offset((page - 1) * page_size)
        .limit(page_size)
    )
    if status_filter:
        stmt = stmt.where(Task.status == status_filter)

    result = await db.execute(stmt)
    tasks = list(result.scalars().all())
    return [TaskSummary.model_validate(t) for t in tasks]


# ── Get task detail ───────────────────────────────────────────────────────────

@router.get("/{task_id}", response_model=TaskDetail)
async def get_task(
    task_id: uuid.UUID,
    db: AsyncSession = Depends(get_session),
) -> TaskDetail:
    """Get full task detail."""
    task = await _get_task_or_404(task_id, db)
    return TaskDetail.model_validate(task)


# ── Task progress ─────────────────────────────────────────────────────────────

@router.get("/{task_id}/progress", response_model=TaskProgressResponse)
async def get_task_progress(
    task_id: uuid.UUID,
    db: AsyncSession = Depends(get_session),
) -> TaskProgressResponse:
    """Get real-time progress snapshot including all subtask statuses."""
    task = await _get_task_or_404(task_id, db, include_plan=True)

    subtasks_result = await db.execute(
        select(Subtask)
        .where(Subtask.task_id == task.id)
        .order_by(Subtask.execution_order)
    )
    subtasks = list(subtasks_result.scalars().all())

    from core.state_machine import SubtaskStatus

    completed = sum(1 for s in subtasks if s.status == SubtaskStatus.COMPLETED.value)
    failed = sum(1 for s in subtasks if s.status == SubtaskStatus.FAILED.value)
    running = sum(1 for s in subtasks if s.status == SubtaskStatus.RUNNING.value)
    pending = sum(1 for s in subtasks if s.status == SubtaskStatus.PENDING.value)

    # Load plan for totals
    plan = task.plan
    total = plan.total_subtasks if plan else len(subtasks)

    reasoning_result = await db.execute(
        select(TaskEvent)
        .where(
            TaskEvent.task_id == task.id,
            TaskEvent.event_type == "MODEL_REASONING",
        )
        .order_by(TaskEvent.occurred_at)
    )
    reasoning_events = [
        ReasoningTraceEvent(
            id=event.id,
            event_type=event.event_type,
            actor_type=event.actor_type,
            actor_id=event.actor_id,
            subtask_id=event.subtask_id,
            occurred_at=event.occurred_at,
            reasoning_trace=(event.event_metadata or {}).get("reasoning_trace", ""),
            metadata=event.event_metadata,
        )
        for event in reasoning_result.scalars().all()
        if (event.event_metadata or {}).get("reasoning_trace")
    ]

    return TaskProgressResponse(
        task_id=task.id,
        status=task.status,
        total_subtasks=total,
        completed_subtasks=completed,
        failed_subtasks=failed,
        running_subtasks=running,
        pending_subtasks=pending,
        subtasks=[SubtaskSummary.model_validate(s) for s in subtasks],
        reasoning_events=reasoning_events,
        estimated_cost_usd=task.estimated_cost_usd,
        actual_cost_usd=task.actual_cost_usd,
    )


# ── Approve / cancel a task ───────────────────────────────────────────────────

@router.post("/{task_id}/action", response_model=TaskDetail)
async def task_action(
    task_id: uuid.UUID,
    body: TaskStatusUpdate,
    background_tasks: BackgroundTasks,
    db: AsyncSession = Depends(get_session),
) -> TaskDetail:
    """
    Approve or cancel a task.

    - approve: transitions AWAITING_APPROVAL → QUEUED and resumes execution
    - cancel: stops all subtasks and marks the task CANCELLED
    """
    task = await _get_task_or_404(task_id, db)

    if body.action == "approve":
        if task.status != TaskStatus.AWAITING_APPROVAL.value:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=f"Task is in {task.status!r}; only AWAITING_APPROVAL tasks can be approved.",
            )
        validate_task_transition(TaskStatus(task.status), TaskStatus.QUEUED)
        task.status = TaskStatus.QUEUED.value
        task.approved_at = now_utc()
        db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="APPROVAL_GRANTED",
                actor_type="user",
                actor_id="user",
                from_status=TaskStatus.AWAITING_APPROVAL.value,
                to_status=TaskStatus.QUEUED.value,
                reason=body.reason or "User approved",
                occurred_at=now_utc(),
            )
        )
        background_tasks.add_task(_resume_task_execution, str(task.id))

    elif body.action == "cancel":
        from services.orchestrator.service import OrchestratorService
        orch = OrchestratorService(db)
        await orch.cancel_task(task, reason=body.reason or "Cancelled by user")

    else:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Unknown action: {body.action!r}. Valid: approve, cancel.",
        )

    await db.flush()
    return TaskDetail.model_validate(task)


# ── Task events ────────────────────────────────────────────────────────────────

@router.get("/{task_id}/events")
async def get_task_events(
    task_id: uuid.UUID,
    limit: int = Query(default=100, ge=1, le=500),
    db: AsyncSession = Depends(get_session),
) -> list:
    """Get the ordered audit event log for a task."""
    await _get_task_or_404(task_id, db)
    result = await db.execute(
        select(TaskEvent)
        .where(TaskEvent.task_id == task_id)
        .order_by(TaskEvent.occurred_at)
        .limit(limit)
    )
    events = list(result.scalars().all())
    return [
        {
            "id": str(e.id),
            "event_type": e.event_type,
            "actor_type": e.actor_type,
            "actor_id": e.actor_id,
            "from_status": e.from_status,
            "to_status": e.to_status,
            "reason": e.reason,
            "occurred_at": e.occurred_at.isoformat(),
            "metadata": e.event_metadata,
        }
        for e in events
    ]


# ── Helpers ────────────────────────────────────────────────────────────────────

async def _get_task_or_404(
    task_id: uuid.UUID,
    db: AsyncSession,
    *,
    include_plan: bool = False,
) -> Task:
    """Load a task, raising 404 if it does not exist."""
    stmt = select(Task).where(Task.id == task_id)
    if include_plan:
        # Relationship access must not trigger an implicit IO operation on an
        # AsyncSession; load the one-to-one plan as part of this query.
        stmt = stmt.options(selectinload(Task.plan))
    result = await db.execute(stmt)
    task: Optional[Task] = result.scalar_one_or_none()
    if task is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found.")
    return task


async def _run_task_pipeline(task_id: str) -> None:
    """
    Background task: classify → plan → (await approval if needed) → schedule.

    Runs entirely asynchronously outside the HTTP request context.
    """
    import asyncio

    from core.database import AsyncSessionLocal
    from core.state_machine import TaskStatus, now_utc, validate_task_transition

    async with AsyncSessionLocal() as db:
        from sqlalchemy import select

        result = await db.execute(select(Task).where(Task.id == uuid.UUID(task_id)))
        task: Optional[Task] = result.scalar_one_or_none()
        if task is None:
            return

        try:
            # 1. Classify
            from services.classifier.service import ClassifierService
            classifier = ClassifierService(db)
            classification = await classifier.classify(task)
            await db.commit()

            # 2. Direct response (no plan needed)?
            if classification.is_direct_response:
                # Generate the answer inline and mark complete
                from schemas.provider import ChatCompletionRequest, ChatMessage
                from services.providers.router import routed_chat_completion

                req = ChatCompletionRequest(
                    messages=[
                        ChatMessage(role="system", content="You are a helpful assistant."),
                        ChatMessage(role="user", content=task.title + (f"\n\n{task.description}" if task.description else "")),
                    ]
                )
                resp = await routed_chat_completion(req)
                task.final_output_summary = resp.content
                task.actual_cost_usd = (task.actual_cost_usd or 0) + (resp.usage.cost_usd or 0)
                task.total_tokens_used = (task.total_tokens_used or 0) + resp.usage.total_tokens

                from models.event import TaskEvent
                from services.reasoning_trace import persist_reasoning_trace

                await persist_reasoning_trace(
                    db,
                    task_id=task.id,
                    reasoning_trace=resp.reasoning_trace,
                    actor_id="answer_generation",
                    correlation_id=task.correlation_id,
                    metadata={
                        "provider": resp.provider_choice.provider,
                        "model": resp.provider_choice.model,
                        "tokens_used": resp.usage.total_tokens,
                    },
                )

                # The state machine has no direct CLASSIFYING → COMPLETED edge;
                # walk through every intermediate hop so each transition is
                # valid and audited.
                for next_status, reason in (
                    (TaskStatus.QUEUED, "A kérés egyetlen modellválasszal teljesíthető"),
                    (TaskStatus.RUNNING, "A válasz előállítása elindult"),
                    (TaskStatus.AGGREGATING, "A válasz elkészült"),
                    (TaskStatus.REVIEWING, "A válasz ellenőrzésre kész"),
                    (TaskStatus.COMPLETED, "A válasz átadva"),
                ):
                    prev = TaskStatus(task.status)
                    validate_task_transition(prev, next_status)
                    task.status = next_status.value
                    if next_status == TaskStatus.COMPLETED:
                        task.completed_at = now_utc()
                    db.add(TaskEvent(
                        id=uuid.uuid4(), task_id=task.id,
                        event_type="TASK_STATUS_CHANGED", actor_type="system",
                        actor_id="pipeline", from_status=prev.value,
                        to_status=next_status.value, reason=reason,
                        occurred_at=now_utc(),
                    ))

                await db.commit()
                return

            # 3. Plan
            from services.planner.service import PlannerService
            planner = PlannerService(db)
            await planner.plan(task, classification)
            await db.commit()

            # 4. Approval gate?
            if classification.requires_approval or task.requires_approval:
                validate_task_transition(TaskStatus(task.status), TaskStatus.AWAITING_APPROVAL)
                task.status = TaskStatus.AWAITING_APPROVAL.value
                from models.event import TaskEvent
                db.add(TaskEvent(
                    id=uuid.uuid4(), task_id=task.id,
                    event_type="TASK_STATUS_CHANGED", actor_type="system",
                    from_status=TaskStatus.PLANNING.value,
                    to_status=TaskStatus.AWAITING_APPROVAL.value,
                    reason=task.approval_reason or "Approval required before execution",
                    occurred_at=now_utc(),
                ))
                await db.commit()
                return

            # 5. Queue and schedule
            validate_task_transition(TaskStatus(task.status), TaskStatus.QUEUED)
            task.status = TaskStatus.QUEUED.value
            task.queued_at = now_utc()
            await db.commit()

            from services.orchestrator.service import OrchestratorService
            orch = OrchestratorService(db)
            await orch.schedule_task(task)
            await db.commit()

        except Exception as exc:
            logger.error("Task pipeline failed", task_id=task_id, error=str(exc), exc_info=True)
            try:
                task.status = TaskStatus.FAILED.value
                task.error_code = "PIPELINE_ERROR"
                task.error_message = str(exc)
                task.failed_at = now_utc()
                await db.commit()
            except Exception:
                pass


async def _resume_task_execution(task_id: str) -> None:
    """Resume execution of an approved task."""
    from core.database import AsyncSessionLocal

    async with AsyncSessionLocal() as db:
        from sqlalchemy import select

        result = await db.execute(select(Task).where(Task.id == uuid.UUID(task_id)))
        task: Optional[Task] = result.scalar_one_or_none()
        if task is None:
            return

        from services.orchestrator.service import OrchestratorService
        orch = OrchestratorService(db)
        await orch.schedule_task(task)
        await db.commit()
