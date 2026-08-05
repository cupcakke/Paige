"""
AgentOS – Worker input / result schemas.

Every worker receives a WorkerInput and must return a WorkerResult.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, ConfigDict, Field


class ToolCallRecord(BaseModel):
    """Record of a single tool / capability invocation made by a worker."""

    tool_name: str
    invoked_at: datetime
    input_summary: Optional[str] = None
    output_summary: Optional[str] = None
    elapsed_ms: Optional[int] = None
    success: bool = True
    error: Optional[str] = None
    tokens_used: Optional[int] = None
    reasoning_trace: Optional[str] = None


class EvidenceReference(BaseModel):
    """Pointer to a source that backs a factual claim in the worker result."""

    source_url: Optional[str] = None
    storage_key: Optional[str] = None
    excerpt: Optional[str] = None
    retrieval_timestamp: Optional[datetime] = None
    content_hash: Optional[str] = None
    confidence: float = Field(default=1.0, ge=0.0, le=1.0)
    publisher_name: Optional[str] = None


class ResourceUsage(BaseModel):
    """CPU / memory / token usage metrics for a worker execution."""

    cpu_seconds: Optional[float] = None
    memory_peak_mb: Optional[float] = None
    disk_written_bytes: Optional[int] = None
    tokens_prompt: Optional[int] = None
    tokens_completion: Optional[int] = None
    tokens_total: Optional[int] = None
    cost_usd: Optional[float] = None
    elapsed_wall_seconds: Optional[float] = None


class WorkerInput(BaseModel):
    """Minimal scoped context delivered to each worker."""

    model_config = ConfigDict(str_strip_whitespace=True)

    subtask_id: uuid.UUID
    task_id: uuid.UUID
    capability_class: str
    objective: str
    inputs: Dict[str, Any] = Field(default_factory=dict)
    acceptance_criteria: List[str] = Field(default_factory=list)
    max_retries: int = 3
    max_time_budget_seconds: int = 300
    max_cost_budget_usd: float = 1.0
    risk_level: str = "low"
    worker_config: Dict[str, Any] = Field(default_factory=dict)
    correlation_id: Optional[str] = None


class WorkerResult(BaseModel):
    """Strict structured result returned by every worker."""

    model_config = ConfigDict(str_strip_whitespace=True)

    subtask_id: uuid.UUID
    status: str = Field(..., pattern="^(completed|failed|needs_repair)$")
    # Short human-readable summary of what was produced
    summary: Optional[str] = None
    # S3 keys of generated output artifacts
    output_keys: List[str] = Field(default_factory=list)
    # Inline structured output (for small payloads)
    output_data: Optional[Dict[str, Any]] = None
    # Evidence backing factual claims
    evidence_references: List[EvidenceReference] = Field(default_factory=list)
    # Audit log of tool calls made during execution
    tool_call_records: List[ToolCallRecord] = Field(default_factory=list)
    # Notes from the worker's own internal validation checks
    validation_notes: List[str] = Field(default_factory=list)
    # Worker-assessed confidence in the result (0–1)
    confidence_estimate: float = Field(default=0.5, ge=0.0, le=1.0)
    # Error details when status is "failed" or "needs_repair"
    error_code: Optional[str] = None
    error_message: Optional[str] = None
    error_details: Optional[Dict[str, Any]] = None
    # Elapsed wall-clock time
    elapsed_seconds: Optional[float] = None
    # Detailed resource usage
    resource_usage: Optional[ResourceUsage] = None
