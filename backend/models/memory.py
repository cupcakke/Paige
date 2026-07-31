"""
AgentOS – WorkspaceMemoryEntry ORM model.

Long-term workspace knowledge store with tenant isolation, explicit retention
policies, provenance metadata, and deletion support.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING, Optional

from sqlalchemy import Boolean, DateTime, Float, ForeignKey, Index, Integer, String, Text, func
from sqlalchemy.dialects.postgresql import JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column, relationship

from core.database import Base

if TYPE_CHECKING:
    from models.user import Workspace


class WorkspaceMemoryEntry(Base):
    __tablename__ = "workspace_memory_entries"
    __table_args__ = (
        Index("ix_memory_workspace_id_created_at", "workspace_id", "created_at"),
        Index("ix_memory_workspace_id_category", "workspace_id", "category"),
        Index("ix_memory_workspace_id_is_deleted", "workspace_id", "is_deleted"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), primary_key=True, default=uuid.uuid4
    )
    workspace_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("workspaces.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    # Task that produced this memory entry (optional)
    source_task_id: Mapped[Optional[uuid.UUID]] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("tasks.id", ondelete="SET NULL"),
        nullable=True,
        index=True,
    )

    # ── Content ───────────────────────────────────────────────────────────────
    category: Mapped[str] = mapped_column(String(60), nullable=False)
    # e.g. "fact", "preference", "procedure", "entity", "summary", "source"
    title: Mapped[str] = mapped_column(String(500), nullable=False)
    content: Mapped[str] = mapped_column(Text, nullable=False)
    # Optional embedding vector key for semantic retrieval
    embedding_key: Mapped[Optional[str]] = mapped_column(String(512), nullable=True)
    # Structured payload (entity attributes, source metadata, etc.)
    structured_data: Mapped[Optional[dict]] = mapped_column(JSONB, nullable=True)

    # ── Provenance ────────────────────────────────────────────────────────────
    source_type: Mapped[Optional[str]] = mapped_column(String(60), nullable=True)
    # e.g. "web_research", "document_extraction", "user_input", "task_output"
    source_reference: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    confidence: Mapped[Optional[float]] = mapped_column(Float, nullable=True)

    # ── Retention ─────────────────────────────────────────────────────────────
    # When None the entry never auto-expires
    expires_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    retention_policy: Mapped[str] = mapped_column(
        String(30), nullable=False, default="workspace_lifetime"
    )
    # "workspace_lifetime" | "task_lifetime" | "explicit_expiry" | "permanent"

    # ── Soft-delete ───────────────────────────────────────────────────────────
    is_deleted: Mapped[bool] = mapped_column(
        Boolean, nullable=False, default=False, index=True
    )
    deleted_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    deleted_by_id: Mapped[Optional[uuid.UUID]] = mapped_column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="SET NULL"),
        nullable=True,
    )

    # ── Timestamps ────────────────────────────────────────────────────────────
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), nullable=False, server_default=func.now()
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        nullable=False,
        server_default=func.now(),
        onupdate=func.now(),
    )

    # ── Relationship ──────────────────────────────────────────────────────────
    workspace: Mapped["Workspace"] = relationship(
        "Workspace", back_populates="memory_entries", lazy="select"
    )

    def __repr__(self) -> str:
        return (
            f"<WorkspaceMemoryEntry id={self.id} category={self.category!r} "
            f"title={self.title[:40]!r}>"
        )
