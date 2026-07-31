"""
AgentOS – TaskEvent ORM model.

Every state transition and significant lifecycle moment is recorded as an
immutable append-only event.  Events are NEVER updated after insertion.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING, Optional

from sqlalchemy import DateTime, ForeignKey, Index, String, Text, func
from sqlalchemy.dialects.postgresql import JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from core.database import Base

if TYPE_CHECKING:
    from models.task import Task


class TaskEvent(Base):
    __tablename__ = "task_events"
    __table_args__ = (
        Index("ix_task_events_task_id_occurred_at", "task_id", "occurred_at"),
        Index("ix_task_events_correlation_id", "correlation_id"),
        Index("ix_task_events_event_type", "event_type"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), primary_key=True, default=uuid.uuid4
    )
    task_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("tasks.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    subtask_id: Mapped[Optional[uuid.UUID]] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("subtasks.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )

    # ── Event classification ───────────────────────────────────────────────────
    event_type: Mapped[str] = mapped_column(String(60), nullable=False)
    # e.g. "TASK_STATUS_CHANGED", "SUBTASK_STATUS_CHANGED", "APPROVAL_REQUESTED",
    #      "APPROVAL_GRANTED", "CAPABILITY_INVOKED", "VALIDATION_PASSED",
    #      "VALIDATION_FAILED", "REPAIR_INITIATED", "ARTIFACT_CREATED",
    #      "BUDGET_EXCEEDED", "CIRCUIT_BREAKER_OPENED", "CHECKPOINT_SAVED"

    # ── Actor ─────────────────────────────────────────────────────────────────
    actor_type: Mapped[str] = mapped_column(String(30), nullable=False)
    # "system" | "user" | "worker" | "orchestrator" | "validator" | "reviewer"
    actor_id: Mapped[Optional[str]] = mapped_column(String(200), nullable=True)

    # ── Transition detail ─────────────────────────────────────────────────────
    from_status: Mapped[Optional[str]] = mapped_column(String(30), nullable=True)
    to_status: Mapped[Optional[str]] = mapped_column(String(30), nullable=True)
    reason: Mapped[Optional[str]] = mapped_column(Text, nullable=True)

    # ── Arbitrary structured payload ──────────────────────────────────────────
    event_metadata: Mapped[Optional[dict]] = mapped_column(
        "metadata", JSONB, nullable=True
    )

    # ── Tracing ───────────────────────────────────────────────────────────────
    correlation_id: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)

    # ── Immutable timestamp ───────────────────────────────────────────────────
    occurred_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.now(), index=True
    )

    # ── Relationships ─────────────────────────────────────────────────────────
    task: Mapped["Task"] = relationship(
        "Task", back_populates="events", lazy="select"
    )

    def __repr__(self) -> str:
        return (
            f"<TaskEvent id={self.id} type={self.event_type!r} "
            f"task_id={self.task_id}>"
        )
