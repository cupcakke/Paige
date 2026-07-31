"""
AgentOS – Validation engine schemas.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Any, Dict, List, Optional

from pydantic import BaseModel, ConfigDict, Field


class ValidationCheck(BaseModel):
    """A single validation check result."""

    check_name: str
    passed: bool
    details: Optional[str] = None
    evidence: Optional[str] = None
    severity: str = Field(default="error", pattern="^(info|warning|error|critical)$")


class ValidationReport(BaseModel):
    """Full validation report for one subtask result."""

    model_config = ConfigDict(str_strip_whitespace=True)

    subtask_id: uuid.UUID
    validated_at: datetime
    overall_passed: bool
    confidence_threshold_met: bool
    schema_valid: bool
    checks: List[ValidationCheck]
    failing_checks: List[str] = Field(default_factory=list)
    repair_recommendation: Optional[str] = None
    requires_user_escalation: bool = False
    escalation_reason: Optional[str] = None


class RepairSpec(BaseModel):
    """Specification for a repair subtask created after validation failure."""

    original_subtask_id: uuid.UUID
    failure_evidence: str
    affected_outputs: List[str]
    reproduction_command: Optional[str] = None
    repair_objective: str
    acceptance_criterion: str
    max_repair_attempts: int = Field(default=2, ge=1, le=5)


class ReviewResult(BaseModel):
    """Output of the independent review service."""

    model_config = ConfigDict(str_strip_whitespace=True)

    task_id: uuid.UUID
    reviewed_at: datetime
    passed: bool
    missing_requirements: List[str] = Field(default_factory=list)
    unsupported_claims: List[str] = Field(default_factory=list)
    incomplete_artifacts: List[str] = Field(default_factory=list)
    unmet_acceptance_criteria: List[str] = Field(default_factory=list)
    policy_violations: List[str] = Field(default_factory=list)
    unresolved_validation_failures: List[str] = Field(default_factory=list)
    corrective_subtasks: List[Dict[str, Any]] = Field(default_factory=list)
    review_summary: str
    confidence: float = Field(..., ge=0.0, le=1.0)
