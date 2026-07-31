"""
AgentOS – Shared Pydantic base types and response envelopes.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Any, Generic, List, Optional, TypeVar

from pydantic import BaseModel, ConfigDict, Field

T = TypeVar("T")


class APIResponse(BaseModel, Generic[T]):
    """Standard JSON envelope for all API responses."""

    success: bool = True
    data: Optional[T] = None
    message: Optional[str] = None
    errors: Optional[List[str]] = None

    model_config = ConfigDict(from_attributes=True)


class PaginatedResponse(BaseModel, Generic[T]):
    """Paginated list envelope."""

    items: List[T]
    total: int
    page: int
    page_size: int
    has_next: bool
    has_prev: bool

    model_config = ConfigDict(from_attributes=True)


class ErrorDetail(BaseModel):
    code: str
    message: str
    field: Optional[str] = None
    metadata: Optional[dict] = None


class ErrorResponse(BaseModel):
    success: bool = False
    errors: List[ErrorDetail]
    request_id: Optional[str] = None


class TimestampMixin(BaseModel):
    created_at: datetime
    updated_at: datetime


class UUIDResponse(BaseModel):
    id: uuid.UUID
