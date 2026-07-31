"""
AgentOS – Artifact ORM model.

An Artifact is any file or document produced or consumed during task execution.
Each artifact carries provenance metadata, a content hash, and a reference to
its location in object storage.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING, Optional

from sqlalchemy import DateTime, Float, ForeignKey, Index, Integer, String, Text, func
from sqlalchemy.dialects.postgresql import JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from core.database import Base

if TYPE_CHECKING:
    from models.subtask import Subtask
    from models.task import Task


class Artifact(Base):
    __tablename__ = "artifacts"
    __table_args__ = (
        Index("ix_artifacts_task_id_created_at", "task_id", "created_at"),
        Index("ix_artifacts_artifact_type", "artifact_type"),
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

    # ── Identity ──────────────────────────────────────────────────────────────
    filename: Mapped[str] = mapped_column(String(500), nullable=False)
    display_name: Mapped[Optional[str]] = mapped_column(String(500), nullable=True)

    # ── Storage location ──────────────────────────────────────────────────────
    # S3 bucket name
    bucket: Mapped[str] = mapped_column(String(200), nullable=False)
    # S3 object key
    storage_key: Mapped[str] = mapped_column(String(1024), nullable=False)

    # ── Content metadata ──────────────────────────────────────────────────────
    content_type: Mapped[str] = mapped_column(
        String(200), nullable=False, default="application/octet-stream"
    )
    size_bytes: Mapped[Optional[int]] = mapped_column(Integer, nullable=True)
    sha256_hex: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)

    # ── Artifact classification ───────────────────────────────────────────────
    artifact_type: Mapped[str] = mapped_column(String(60), nullable=False)
    # e.g. "plan", "report", "code", "spreadsheet", "chart", "log",
    #      "screenshot", "manifest", "test_result", "input", "source"

    # ── Provenance ────────────────────────────────────────────────────────────
    # Which worker/stage produced this artifact
    producer: Mapped[Optional[str]] = mapped_column(String(100), nullable=True)
    # Source URL when artifact was retrieved from the web
    source_url: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    # Timestamp of retrieval (for web sources)
    retrieved_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    # Confidence score assigned by the producing worker
    confidence: Mapped[Optional[float]] = mapped_column(Float, nullable=True)
    # Publisher / author metadata (for web sources)
    publisher_metadata: Mapped[Optional[dict]] = mapped_column(JSONB, nullable=True)
    # Arbitrary provenance / lineage metadata
    provenance: Mapped[Optional[dict]] = mapped_column(JSONB, nullable=True)

    # ── Safety ────────────────────────────────────────────────────────────────
    # True after artifact has been scanned and cleared for promotion
    is_safe: Mapped[Optional[bool]] = mapped_column(
        nullable=True  # None = not yet scanned
    )
    safety_scan_result: Mapped[Optional[dict]] = mapped_column(JSONB, nullable=True)

    # ── Download link cache ───────────────────────────────────────────────────
    presigned_url: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    presigned_url_expires_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )

    # ── Timestamps ────────────────────────────────────────────────────────────
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.now()
    )

    # ── Relationships ─────────────────────────────────────────────────────────
    task: Mapped["Task"] = relationship("Task", back_populates="artifacts", lazy="select")
    subtask: Mapped[Optional["Subtask"]] = relationship(
        "Subtask", back_populates="artifacts", lazy="select"
    )

    def __repr__(self) -> str:
        return (
            f"<Artifact id={self.id} filename={self.filename!r} "
            f"type={self.artifact_type!r}>"
        )
