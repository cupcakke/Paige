"""
AgentOS – Planner request / response schemas.
"""

from __future__ import annotations

import uuid
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, ConfigDict, Field


class SubtaskSpec(BaseModel):
    """Specification for a single node in the execution DAG."""

    model_config = ConfigDict(str_strip_whitespace=True)

    id: uuid.UUID = Field(default_factory=uuid.uuid4)
    label: str = Field(..., min_length=1, max_length=200)
    objective: str = Field(..., min_length=1)
    dependency_ids: List[uuid.UUID] = Field(default_factory=list)
    parallel_with_ids: List[uuid.UUID] = Field(default_factory=list)
    capability_class: str = Field(...)
    inputs: Optional[Dict[str, Any]] = None
    expected_outputs: Optional[Dict[str, Any]] = None
    acceptance_criteria: Optional[List[str]] = None
    max_retries: int = Field(default=3, ge=0, le=10)
    max_time_budget_seconds: int = Field(default=300, ge=10, le=7200)
    max_cost_budget_usd: float = Field(default=1.0, ge=0.0, le=100.0)
    risk_level: str = Field(default="low", pattern="^(low|medium|high|critical)$")
    worker_config: Optional[Dict[str, Any]] = None
    execution_order: int = Field(default=0, ge=0)


class PlanCandidate(BaseModel):
    """A single candidate execution plan with its score."""

    subtasks: List[SubtaskSpec]
    plan_score: float = Field(..., ge=0.0, le=1.0)
    utility_score: float = Field(..., ge=0.0, le=1.0)
    reliability_score: float = Field(..., ge=0.0, le=1.0)
    cost_score: float = Field(..., ge=0.0, le=1.0)
    latency_score: float = Field(..., ge=0.0, le=1.0)
    risk_score: float = Field(..., ge=0.0, le=1.0)
    confidence_score: float = Field(..., ge=0.0, le=1.0)
    estimated_cost_usd: float = Field(default=0.0, ge=0.0)
    estimated_latency_seconds: int = Field(default=0, ge=0)
    reasoning: Optional[str] = None


class PlanningResult(BaseModel):
    """Output of the strategic planner."""

    selected_plan: PlanCandidate
    alternative_plans: List[PlanCandidate] = Field(default_factory=list)
    total_subtasks: int
    parallel_groups: int
    critical_path_length: int
    plan_document_key: Optional[str] = None


class PlanResponse(BaseModel):
    """Public response when returning a task plan."""

    model_config = ConfigDict(from_attributes=True)

    task_id: uuid.UUID
    total_subtasks: int
    parallel_groups: Optional[int]
    critical_path_length: Optional[int]
    estimated_cost_usd: Optional[float]
    estimated_latency_seconds: Optional[int]
    plan_score: Optional[float]
    plan_document_url: Optional[str] = None
