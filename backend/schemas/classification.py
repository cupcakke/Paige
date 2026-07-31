"""
AgentOS – Task classification schemas.
"""

from __future__ import annotations

from typing import List, Optional

from pydantic import BaseModel, ConfigDict, Field


class ClassificationResult(BaseModel):
    """Validated output from the task classifier."""

    model_config = ConfigDict(str_strip_whitespace=True)

    task_category: str = Field(
        ...,
        description=(
            "One of: direct_response, information_retrieval, document_analysis, "
            "structured_data_processing, software_generation, web_interaction, "
            "code_execution, multimodal_analysis, composite_workflow"
        ),
    )
    confidence_score: float = Field(..., ge=0.0, le=1.0)
    risk_level: str = Field(..., pattern="^(low|medium|high|critical)$")
    required_capabilities: List[str] = Field(default_factory=list)
    estimated_cost_usd: float = Field(default=0.0, ge=0.0)
    estimated_latency_seconds: int = Field(default=0, ge=0)
    execution_tier: str = Field(
        ...,
        description=(
            "One of: instant (direct LLM reply), simple (single-step), "
            "multi_step (DAG workflow), supervised (requires approval)"
        ),
    )
    # Human-readable explanation of the routing decision
    reasoning: Optional[str] = None
    # Flags that trigger additional policy checks
    requires_approval: bool = False
    approval_reasons: List[str] = Field(default_factory=list)

    @property
    def needs_plan(self) -> bool:
        """Return True if this task requires a multi-step execution plan."""
        return self.execution_tier in ("multi_step", "supervised")

    @property
    def is_direct_response(self) -> bool:
        """Return True if the task can be answered with a single LLM call."""
        return self.execution_tier == "instant"
