from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING, Any, Dict, List, Optional

from sqlalchemy import (
    Boolean,
    DateTime,
    Float,
    ForeignKey,
    Index,
    Integer,
    String,
    Text,
    func,
)
from sqlalchemy.dialects.postgresql import ARRAY, JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from core.database import Base
from core.state_machine import SubtaskStatus

if TYPE_CHECKING:
    from models.artifact import Artifact
    from models.task import Task


class Subtask(Base):
    __tablename__ = "subtasks"
    __table_args__ = (
        Index("ix_subtasks_task_id_status", "task_id", "status"),
        Index("ix_subtasks_task_id_order", "task_id", "execution_order"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True),
        primary_key=True,
        default=uuid.uuid4,
    )
    task_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("tasks.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )

    label: Mapped[str] = mapped_column(String(200), nullable=False)
    execution_order: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=0,
    )
    dependency_ids: Mapped[Optional[List[uuid.UUID]]] = mapped_column(
        ARRAY(UUID(as_uuid=True)),
        nullable=True,
    )
    parallel_with_ids: Mapped[Optional[List[uuid.UUID]]] = mapped_column(
        ARRAY(UUID(as_uuid=True)),
        nullable=True,
    )

    objective: Mapped[str] = mapped_column(Text, nullable=False)
    acceptance_criteria: Mapped[Optional[List[Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    inputs: Mapped[Optional[Dict[str, Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    expected_outputs: Mapped[Optional[Dict[str, Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    capability_class: Mapped[str] = mapped_column(
        String(60),
        nullable=False,
    )
    worker_config: Mapped[Optional[Dict[str, Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )

    max_retries: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=3,
    )
    max_time_budget_seconds: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=300,
    )
    max_cost_budget_usd: Mapped[float] = mapped_column(
        Float,
        nullable=False,
        default=1.0,
    )
    risk_level: Mapped[str] = mapped_column(
        String(20),
        nullable=False,
        default="low",
    )

    status: Mapped[str] = mapped_column(
        String(20),
        nullable=False,
        default=SubtaskStatus.PENDING.value,
        index=True,
    )

    result_key: Mapped[Optional[str]] = mapped_column(
        String(512),
        nullable=True,
    )
    result_summary: Mapped[Optional[str]] = mapped_column(
        Text,
        nullable=True,
    )
    confidence_estimate: Mapped[Optional[float]] = mapped_column(
        Float,
        nullable=True,
    )
    validation_notes: Mapped[Optional[List[Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    tool_call_records: Mapped[Optional[List[Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    resource_usage: Mapped[Optional[Dict[str, Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    evidence_references: Mapped[Optional[List[Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )

    retry_count: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=0,
    )
    repair_count: Mapped[int] = mapped_column(
        Integer,
        nullable=False,
        default=0,
    )
    celery_task_id: Mapped[Optional[str]] = mapped_column(
        String(200),
        nullable=True,
    )
    worker_type: Mapped[Optional[str]] = mapped_column(
        String(60),
        nullable=True,
    )
    correlation_id: Mapped[Optional[str]] = mapped_column(
        String(64),
        nullable=True,
    )

    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        nullable=False,
        server_default=func.now(),
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        nullable=False,
        server_default=func.now(),
        onupdate=func.now(),
    )
    queued_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )
    started_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )
    completed_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )
    failed_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )
    elapsed_seconds: Mapped[Optional[float]] = mapped_column(
        Float,
        nullable=True,
    )

    error_code: Mapped[Optional[str]] = mapped_column(
        String(60),
        nullable=True,
    )
    error_message: Mapped[Optional[str]] = mapped_column(
        Text,
        nullable=True,
    )
    error_details: Mapped[Optional[Dict[str, Any]]] = mapped_column(
        JSONB,
        nullable=True,
    )

    task: Mapped["Task"] = relationship(
        "Task",
        back_populates="subtasks",
        lazy="select",
    )
    artifacts: Mapped[List["Artifact"]] = relationship(
        "Artifact",
        back_populates="subtask",
        cascade="all, delete-orphan",
        lazy="select",
    )

    def __repr__(self) -> str:
        return (
            f"<Subtask id={self.id} label={self.label!r} status={self.status!r}>"
        )