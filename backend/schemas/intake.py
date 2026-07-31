"""
AgentOS – Intake service request / response schemas.
"""

from __future__ import annotations

import uuid
from typing import List, Optional

from pydantic import BaseModel, ConfigDict, Field, HttpUrl, field_validator

from core.config import settings


class IntakeInputReference(BaseModel):
    """Reference to a single input item (file key, URL, or inline text)."""

    input_type: str = Field(..., pattern="^(file|url|text|image|video)$")
    # S3 object key for file/image/video inputs
    storage_key: Optional[str] = None
    # Original filename for file uploads
    original_filename: Optional[str] = None
    # MIME type
    content_type: Optional[str] = None
    # Size in bytes
    size_bytes: Optional[int] = None
    # For URL inputs
    url: Optional[str] = None
    # For inline text inputs
    text: Optional[str] = Field(None, max_length=100_000)
    # SHA-256 of uploaded content
    sha256_hex: Optional[str] = None


class IntakeRequest(BaseModel):
    """Schema for the initial task submission (JSON body portion)."""

    model_config = ConfigDict(str_strip_whitespace=True)

    title: str = Field(..., min_length=1, max_length=500)
    description: Optional[str] = Field(None, max_length=10_000)
    workspace_id: uuid.UUID = Field(...)
    preferred_output_formats: Optional[List[str]] = Field(
        default=None,
        description="e.g. ['markdown', 'pdf', 'json', 'xlsx']",
    )
    # Budget overrides (if not supplied, defaults from config are used)
    max_cost_usd: Optional[float] = Field(None, gt=0, le=1000.0)
    max_latency_seconds: Optional[int] = Field(None, gt=0, le=86400)
    max_retries: Optional[int] = Field(None, ge=0, le=10)
    # Whether the user wants a review gate before plan execution begins
    require_plan_approval: bool = False
    # Additional context (key-value metadata supplied by the caller)
    context: Optional[dict] = None
    # Correlation id for distributed tracing (caller-supplied; generated if absent)
    correlation_id: Optional[str] = Field(None, max_length=64)

    @field_validator("max_cost_usd")
    @classmethod
    def clamp_cost(cls, v: Optional[float]) -> Optional[float]:
        if v is not None and v > settings.DEFAULT_MAX_COST_USD * 10:
            raise ValueError(
                f"max_cost_usd cannot exceed {settings.DEFAULT_MAX_COST_USD * 10}"
            )
        return v


class IntakeResponse(BaseModel):
    """Returned immediately after a task is accepted and persisted."""

    task_id: uuid.UUID
    short_id: str
    status: str
    workspace_id: uuid.UUID
    correlation_id: str
    message: str = "Task accepted and queued for classification."

    model_config = ConfigDict(from_attributes=True)
