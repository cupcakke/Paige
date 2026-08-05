"""
Persistence for reasoning text explicitly returned by a model provider.

This module never creates or infers reasoning.  It stores a trace only when a
provider response contains an explicit reasoning field.
"""

from __future__ import annotations

import uuid
from typing import Any, Optional

from sqlalchemy.ext.asyncio import AsyncSession

from core.logging_config import get_logger
from core.redis_client import publish
from core.state_machine import now_utc
from core.config import settings
from models.event import TaskEvent

logger = get_logger(__name__)


async def persist_reasoning_trace(
    db: AsyncSession,
    *,
    task_id: uuid.UUID,
    reasoning_trace: Optional[str],
    actor_id: str,
    correlation_id: Optional[str] = None,
    subtask_id: Optional[uuid.UUID] = None,
    metadata: Optional[dict[str, Any]] = None,
) -> Optional[TaskEvent]:
    """
    Persist and broadcast an explicit provider reasoning trace.

    Empty or absent provider reasoning is intentionally ignored.  The returned
    event remains part of the caller's transaction and is not committed here.
    """
    if reasoning_trace is None or not reasoning_trace.strip():
        return None

    occurred_at = now_utc()
    event_metadata: dict[str, Any] = dict(metadata or {})
    event_metadata["reasoning_trace"] = reasoning_trace

    event = TaskEvent(
        id=uuid.uuid4(),
        task_id=task_id,
        subtask_id=subtask_id,
        event_type="MODEL_REASONING",
        actor_type="model",
        actor_id=actor_id,
        reason=None,
        event_metadata=event_metadata,
        correlation_id=correlation_id,
        occurred_at=occurred_at,
    )
    db.add(event)
    await db.flush()

    if settings.redis_enabled:
        try:
            await publish(
                f"task:{task_id}:progress",
                {
                    "event": "model_reasoning",
                    "task_id": str(task_id),
                    "subtask_id": str(subtask_id) if subtask_id else None,
                    "actor_id": actor_id,
                    "occurred_at": occurred_at.isoformat(),
                },
            )
        except Exception as exc:
            logger.warning(
                "Could not publish model reasoning progress event",
                task_id=str(task_id),
                error=str(exc),
            )

    return event