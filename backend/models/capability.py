from __future__ import annotations

import uuid
from datetime import datetime
from typing import Optional

from sqlalchemy import Boolean, DateTime, Integer, String, Text, UniqueConstraint, func
from sqlalchemy.dialects.postgresql import JSONB, UUID
from sqlalchemy.orm import Mapped, mapped_column

from core.database import Base


class CapabilityDefinition(Base):
    __tablename__ = "capability_definitions"
    __table_args__ = (
        UniqueConstraint("name", "version", name="uq_capability_name_version"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True),
        primary_key=True,
        default=uuid.uuid4,
    )

    name: Mapped[str] = mapped_column(
        String(100),
        nullable=False,
        index=True,
    )
    version: Mapped[str] = mapped_column(
        String(20),
        nullable=False,
        default="1.0.0",
    )
    display_name: Mapped[str] = mapped_column(
        String(200),
        nullable=False,
    )
    description: Mapped[Optional[str]] = mapped_column(
        Text,
        nullable=True,
    )

    input_schema: Mapped[dict[str, object]] = mapped_column(
        JSONB,
        nullable=False,
    )
    output_schema: Mapped[dict[str, object]] = mapped_column(
        JSONB,
        nullable=False,
    )

    risk_class: Mapped[str] = mapped_column(
        String(20),
        nullable=False,
        default="low",
    )
    requires_approval: Mapped[bool] = mapped_column(
        Boolean,
        nullable=False,
        default=False,
    )
    allowed_network_destinations: Mapped[Optional[list[str]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    allowed_filesystem_paths: Mapped[Optional[list[str]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    allowed_package_sources: Mapped[Optional[list[str]]] = mapped_column(
        JSONB,
        nullable=True,
    )
    permitted_task_categories: Mapped[Optional[list[str]]] = mapped_column(
        JSONB,
        nullable=True,
    )

    max_concurrent_global: Mapped[Optional[int]] = mapped_column(
        Integer,
        nullable=True,
    )
    max_concurrent_per_tenant: Mapped[Optional[int]] = mapped_column(
        Integer,
        nullable=True,
    )
    max_concurrent_per_task: Mapped[Optional[int]] = mapped_column(
        Integer,
        nullable=True,
    )

    is_active: Mapped[bool] = mapped_column(
        Boolean,
        nullable=False,
        default=True,
    )
    deprecated: Mapped[bool] = mapped_column(
        Boolean,
        nullable=False,
        default=False,
    )
    deprecation_message: Mapped[Optional[str]] = mapped_column(
        Text,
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

    def __repr__(self) -> str:
        return (
            f"<CapabilityDefinition name={self.name!r} version={self.version!r}>"
        )