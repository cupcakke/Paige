"""
AgentOS – AgentMemoryEntry ORM model.

Long-term agent knowledge store with explicit retention policies, provenance
metadata, and soft-deletion support. Scoped globally (no tenant/workspace
concept) with optional linkage back to the task that produced an entry.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Optional

from sqlalchemy import Boolean, DateTime, Float, ForeignKey, Index, String, Text, func
from sqlalchemy.dialects.postgresql import JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column

from core.database import Base


class AgentMemoryEntry(Base):
    __tablename__ = "agent_memory_entries"
    __table_args__ = (
        Index("ix_memory_created_at", "created_at"),
        Index("ix_memory_category", "category"),
        Index("ix_memory_is_deleted", "is_deleted"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), primary_key=True, default=uuid.uuid4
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
        String(30), nullable=False, default="permanent"
    )
    # "task_lifetime" | "explicit_expiry" | "permanent"

    # ── Soft-delete ───────────────────────────────────────────────────────────
    is_deleted: Mapped[bool] = mapped_column(
        Boolean, nullable=False, default=False, index=True
    )
    deleted_at: Mapped[Optional[datetime]] = mapped_column(
        DateTime(timezone=True), nullable=True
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

    def __repr__(self) -> str:
        return (
            f"<AgentMemoryEntry id={self.id} category={self.category!r} "
            f"title={self.title[:40]!r}>"
        )
