"""
AgentOS – Task read / write schemas.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, ConfigDict, Field


class TaskStatusUpdate(BaseModel):
    """Request body for manual status transitions (e.g. approve / cancel)."""

    action: str = Field(..., pattern="^(approve|cancel)$")
    reason: Optional[str] = Field(None, max_length=1000)


class TaskSummary(BaseModel):
    """Lightweight task representation for list endpoints."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    short_id: str
    title: str
    status: str
    task_category: Optional[str]
    risk_level: Optional[str]
    created_at: datetime
    updated_at: datetime
    started_at: Optional[datetime]
    completed_at: Optional[datetime]
    actual_cost_usd: Optional[float]
    total_tokens_used: Optional[int]
    requires_approval: bool


class TaskDetail(BaseModel):
    """Full task representation including plan and progress."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    short_id: str
    title: str
    description: Optional[str]
    status: str
    task_category: Optional[str]
    confidence_score: Optional[float]
    risk_level: Optional[str]
    required_capabilities: Optional[List[str]]
    estimated_cost_usd: Optional[float]
    estimated_latency_seconds: Optional[int]
    execution_tier: Optional[str]
    preferred_output_formats: Optional[List[str]]
    max_cost_usd: Optional[float]
    max_latency_seconds: Optional[int]
    max_retries: Optional[int]
    requires_approval: bool
    approval_reason: Optional[str]
    approved_at: Optional[datetime]
    actual_cost_usd: Optional[float]
    total_tokens_used: Optional[int]
    final_output_summary: Optional[str]
    final_manifest: Optional[Dict[str, Any]]
    known_limitations: Optional[List[Any]]
    retry_count: int
    repair_count: int
    error_code: Optional[str]
    error_message: Optional[str]
    correlation_id: Optional[str]
    created_at: datetime
    updated_at: datetime
    queued_at: Optional[datetime]
    started_at: Optional[datetime]
    completed_at: Optional[datetime]
    failed_at: Optional[datetime]


class SubtaskSummary(BaseModel):
    """Subtask state as seen in the task progress endpoint."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    label: str
    capability_class: str
    status: str
    execution_order: int
    dependency_ids: Optional[List[uuid.UUID]]
    confidence_estimate: Optional[float]
    result_summary: Optional[str]
    retry_count: int
    elapsed_seconds: Optional[float]
    error_message: Optional[str]
    started_at: Optional[datetime]
    completed_at: Optional[datetime]


class ReasoningTraceEvent(BaseModel):
    """A provider reasoning trace explicitly returned with a model response."""

    id: uuid.UUID
    event_type: str
    actor_type: str
    actor_id: Optional[str]
    subtask_id: Optional[uuid.UUID]
    occurred_at: datetime
    reasoning_trace: str
    metadata: Optional[Dict[str, Any]]


class TaskProgressResponse(BaseModel):
    """Real-time progress snapshot for a task."""

    model_config = ConfigDict(from_attributes=True)

    task_id: uuid.UUID
    status: str
    total_subtasks: int
    completed_subtasks: int
    failed_subtasks: int
    running_subtasks: int
    pending_subtasks: int
    subtasks: List[SubtaskSummary]
    reasoning_events: List[ReasoningTraceEvent] = Field(default_factory=list)
    estimated_cost_usd: Optional[float]
    actual_cost_usd: Optional[float]
