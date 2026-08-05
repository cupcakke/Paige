"""
AgentOS – Strategic planner service.

Transforms a complex task into a directed acyclic graph of typed subtasks.
Generates multiple candidate plans, scores them, selects the best, and
persists both the selected plan and its alternatives.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List, Optional

from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.state_machine import TaskStatus, now_utc, validate_task_transition
from core.storage import plan_key, upload_text
from models.event import TaskEvent
from models.plan import TaskPlan
from models.subtask import Subtask
from models.task import Task
from schemas.classification import ClassificationResult
from schemas.plan import PlanCandidate, PlanningResult, SubtaskSpec
from schemas.provider import ChatCompletionRequest, ChatMessage
from services.planner.graph import (
    critical_path_length,
    find_parallel_groups,
    topological_sort,
    validate_budget_constraints,
)
from services.providers.router import routed_chat_completion

logger = get_logger(__name__)

_PLANNER_SYSTEM_PROMPT = """You are an expert autonomous-agent task planner.

Given a complex task and its classification, produce 2 candidate execution plans.

Each plan must be a JSON array of subtask specifications. Every subtask must have:
- id: a UUID string
- label: short human-readable name (≤200 chars)
- objective: clear goal for the subtask
- dependency_ids: array of UUIDs of subtasks that must complete first ([] if none)
- capability_class: one of [research, document_extraction, browser_automation,
  data_analysis, code_generation, code_execution, multimodal_analysis,
  verification, synthesis]
- inputs: dict of scoped input references (S3 keys, inline values)
- expected_outputs: dict describing expected output artifacts
- acceptance_criteria: list of verifiable criteria the subtask output must meet
- max_retries: integer 1–5
- max_time_budget_seconds: integer 30–7200
- max_cost_budget_usd: float 0.05–50.0
- risk_level: one of [low, medium, high, critical]

Rules:
1. Subtasks must form a valid DAG (no cycles).
2. Independent subtasks should have empty dependency_ids so they run in parallel.
3. The final subtask must be of capability_class=synthesis and depend on all preceding results.
4. Each subtask receives only the minimal context needed (principle of least privilege).
5. acceptance_criteria must be verifiable by automated checks.

Return a JSON object with:
{
  "candidates": [
    {
      "subtasks": [...],
      "reasoning": "why this plan",
      "estimated_cost_usd": float,
      "estimated_latency_seconds": int
    },
    ...
  ]
}"""

_SUBTASK_SCHEMA = {
    "type": "object",
    "required": [
        "id", "label", "objective", "dependency_ids", "capability_class",
        "inputs", "expected_outputs", "acceptance_criteria", "max_retries",
        "max_time_budget_seconds", "max_cost_budget_usd", "risk_level",
    ],
    "properties": {
        "id": {"type": "string"},
        "label": {"type": "string"},
        "objective": {"type": "string"},
        "dependency_ids": {"type": "array", "items": {"type": "string"}},
        "capability_class": {
            "type": "string",
            "enum": [
                "research", "document_extraction", "browser_automation",
                "data_analysis", "code_generation", "code_execution",
                "multimodal_analysis", "verification", "synthesis",
            ],
        },
        "inputs": {"type": "object"},
        "expected_outputs": {"type": "object"},
        "acceptance_criteria": {"type": "array", "items": {"type": "string"}},
        "max_retries": {"type": "integer", "minimum": 1, "maximum": 5},
        "max_time_budget_seconds": {"type": "integer", "minimum": 30, "maximum": 7200},
        "max_cost_budget_usd": {"type": "number", "minimum": 0.05, "maximum": 50.0},
        "risk_level": {"type": "string", "enum": ["low", "medium", "high", "critical"]},
    },
}

_PLANNING_SCHEMA = {
    "type": "object",
    "required": ["candidates"],
    "properties": {
        "candidates": {
            "type": "array",
            "items": {
                "type": "object",
                "required": ["subtasks", "reasoning", "estimated_cost_usd", "estimated_latency_seconds"],
                "properties": {
                    "subtasks": {"type": "array", "items": _SUBTASK_SCHEMA},
                    "reasoning": {"type": "string"},
                    "estimated_cost_usd": {"type": "number", "minimum": 0.0},
                    "estimated_latency_seconds": {"type": "integer", "minimum": 0},
                },
            },
        },
    },
}


def _score_plan(
    candidate: Dict[str, Any],
    task_max_cost: float,
    task_max_latency: int,
) -> PlanCandidate:
    """Score a raw plan candidate dict and return a PlanCandidate."""
    subtask_dicts = candidate.get("subtasks", [])
    subtasks = [SubtaskSpec(**s) for s in subtask_dicts]
    subtasks = topological_sort(subtasks)

    est_cost = float(candidate.get("estimated_cost_usd", 0.0))
    est_latency = int(candidate.get("estimated_latency_seconds", 0))

    # Normalise scores (higher is better, all in [0, 1])
    cost_score = max(0.0, 1.0 - (est_cost / max(task_max_cost, 0.01)))
    latency_score = max(0.0, 1.0 - (est_latency / max(task_max_latency, 1)))

    # Risk score: penalise for high/critical risk subtasks
    risk_penalties = {"low": 0.0, "medium": 0.1, "high": 0.3, "critical": 0.6}
    avg_risk_penalty = (
        sum(risk_penalties.get(s.risk_level, 0.0) for s in subtasks) / max(len(subtasks), 1)
    )
    risk_score = max(0.0, 1.0 - avg_risk_penalty)

    # Parallelism reward
    groups = find_parallel_groups(subtasks)
    parallelism = len(groups) / max(len(subtasks), 1)
    reliability_score = min(1.0, 0.5 + parallelism * 0.5)

    # Utility: proxy for plan completeness (more acceptance criteria = more thorough)
    total_criteria = sum(len(s.acceptance_criteria or []) for s in subtasks)
    utility_score = min(1.0, total_criteria / (len(subtasks) * 3 + 1))

    confidence_score = min(reliability_score, utility_score)

    # Weighted aggregate
    plan_score = (
        0.25 * utility_score
        + 0.20 * reliability_score
        + 0.20 * cost_score
        + 0.15 * latency_score
        + 0.10 * risk_score
        + 0.10 * confidence_score
    )

    return PlanCandidate(
        subtasks=subtasks,
        plan_score=round(plan_score, 4),
        utility_score=round(utility_score, 4),
        reliability_score=round(reliability_score, 4),
        cost_score=round(cost_score, 4),
        latency_score=round(latency_score, 4),
        risk_score=round(risk_score, 4),
        confidence_score=round(confidence_score, 4),
        estimated_cost_usd=est_cost,
        estimated_latency_seconds=est_latency,
        reasoning=candidate.get("reasoning"),
    )


class PlannerService:
    """Generates and persists the execution DAG for a task."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def plan(
        self,
        task: Task,
        classification: ClassificationResult,
    ) -> PlanningResult:
        """
        Generate, score, and persist the execution plan for a task.

        Returns the PlanningResult containing the selected plan and alternatives.
        """
        # Transition to PLANNING
        validate_task_transition(TaskStatus(task.status), TaskStatus.PLANNING)
        prev_status = task.status
        task.status = TaskStatus.PLANNING.value
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_STATUS_CHANGED",
                actor_type="system",
                actor_id="planner",
                from_status=prev_status,
                to_status=TaskStatus.PLANNING.value,
                reason="Planning started",
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        # ── LLM call to generate candidate plans ──────────────────────────────
        user_prompt = (
            f"Task: {task.title}\n\n"
            f"Description: {task.description or '(none)'}\n\n"
            f"Category: {classification.task_category}\n"
            f"Required capabilities: {', '.join(classification.required_capabilities)}\n"
            f"Max cost budget: ${task.max_cost_usd:.2f}\n"
            f"Max latency budget: {task.max_latency_seconds}s\n"
            f"Risk level: {classification.risk_level}\n\n"
            f"Input references: {json.dumps(task.input_references or {}, indent=2)}\n\n"
            "Generate 2 candidate execution plans as described."
        )

        request = ChatCompletionRequest(
            messages=[
                ChatMessage(role="system", content=_PLANNER_SYSTEM_PROMPT),
                ChatMessage(role="user", content=user_prompt),
            ],
            response_format={"type": "json_object", "schema": _PLANNING_SCHEMA},
            reasoning_effort="max",
            reasoning_history="preserved",
        )

        response = await routed_chat_completion(request)
        from services.reasoning_trace import persist_reasoning_trace

        await persist_reasoning_trace(
            self._db,
            task_id=task.id,
            reasoning_trace=response.reasoning_trace,
            actor_id="planner",
            correlation_id=task.correlation_id,
            metadata={
                "provider": response.provider_choice.provider,
                "model": response.provider_choice.model,
                "tokens_used": response.usage.total_tokens,
            },
        )

        # Update cost tracking
        task.total_tokens_used = (
            (task.total_tokens_used or 0) + response.usage.total_tokens
        )
        task.actual_cost_usd = (
            (task.actual_cost_usd or 0.0) + (response.usage.cost_usd or 0.0)
        )

        # ── Parse candidates ──────────────────────────────────────────────────
        try:
            raw = json.loads(response.content)
            raw_candidates: List[Dict] = raw.get("candidates", [raw])
        except json.JSONDecodeError as exc:
            raise ValueError(f"Planner returned non-JSON: {exc}") from exc

        if not raw_candidates:
            raise ValueError("Planner returned no candidate plans.")

        # ── Score candidates ──────────────────────────────────────────────────
        scored: List[PlanCandidate] = []
        for raw_c in raw_candidates:
            try:
                scored.append(
                    _score_plan(
                        raw_c,
                        task.max_cost_usd or settings.DEFAULT_MAX_COST_USD,
                        task.max_latency_seconds or settings.DEFAULT_MAX_LATENCY_SECONDS,
                    )
                )
            except Exception as exc:
                logger.warning(
                    "Skipping invalid plan candidate",
                    task_id=str(task.id),
                    error=str(exc),
                )

        if not scored:
            raise ValueError("All plan candidates were invalid.")

        scored.sort(key=lambda c: c.plan_score, reverse=True)
        selected = scored[0]
        alternatives = scored[1:]

        # ── Determine graph topology ──────────────────────────────────────────
        parallel_groups = find_parallel_groups(selected.subtasks)
        cp_len = critical_path_length(selected.subtasks)

        # ── Upload human-readable plan document ───────────────────────────────
        plan_doc = self._render_plan_document(task, selected)
        plan_doc_key = plan_key(str(task.id))
        await upload_text(
            bucket=settings.MINIO_PLANS_BUCKET,
            key=plan_doc_key,
            text=plan_doc,
            content_type="text/markdown",
        )

        # ── Persist TaskPlan ──────────────────────────────────────────────────
        task_plan = TaskPlan(
            id=uuid.uuid4(),
            task_id=task.id,
            plan_graph={
                "subtasks": [s.model_dump(mode="json") for s in selected.subtasks]
            },
            plan_document_key=plan_doc_key,
            plan_score=selected.plan_score,
            utility_score=selected.utility_score,
            reliability_score=selected.reliability_score,
            cost_score=selected.cost_score,
            latency_score=selected.latency_score,
            risk_score=selected.risk_score,
            confidence_score=selected.confidence_score,
            alternative_plans=[c.model_dump(mode="json") for c in alternatives],
            total_subtasks=len(selected.subtasks),
            parallel_groups=len(parallel_groups),
            critical_path_length=cp_len,
            completed_subtasks=0,
            failed_subtasks=0,
            skipped_subtasks=0,
            estimated_cost_usd=selected.estimated_cost_usd,
            estimated_latency_seconds=selected.estimated_latency_seconds,
        )
        self._db.add(task_plan)

        # ── Persist Subtask records ───────────────────────────────────────────
        for spec in selected.subtasks:
            subtask = Subtask(
                id=spec.id,
                task_id=task.id,
                label=spec.label,
                execution_order=spec.execution_order,
                dependency_ids=[str(d) for d in (spec.dependency_ids or [])],
                parallel_with_ids=[str(d) for d in (spec.parallel_with_ids or [])],
                objective=spec.objective,
                acceptance_criteria=spec.acceptance_criteria,
                inputs=spec.inputs,
                expected_outputs=spec.expected_outputs,
                capability_class=spec.capability_class,
                worker_config=spec.worker_config,
                max_retries=spec.max_retries,
                max_time_budget_seconds=spec.max_time_budget_seconds,
                max_cost_budget_usd=spec.max_cost_budget_usd,
                risk_level=spec.risk_level,
                correlation_id=task.correlation_id,
            )
            self._db.add(subtask)

        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="PLAN_CREATED",
                actor_type="system",
                actor_id="planner",
                event_metadata={
                    "total_subtasks": len(selected.subtasks),
                    "parallel_groups": len(parallel_groups),
                    "critical_path_length": cp_len,
                    "plan_score": selected.plan_score,
                    "estimated_cost_usd": selected.estimated_cost_usd,
                },
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )

        await self._db.flush()

        logger.info(
            "Plan created",
            task_id=str(task.id),
            subtasks=len(selected.subtasks),
            parallel_groups=len(parallel_groups),
            critical_path=cp_len,
            score=selected.plan_score,
        )

        return PlanningResult(
            selected_plan=selected,
            alternative_plans=alternatives,
            total_subtasks=len(selected.subtasks),
            parallel_groups=len(parallel_groups),
            critical_path_length=cp_len,
            plan_document_key=plan_doc_key,
        )

    @staticmethod
    def _render_plan_document(task: Task, plan: PlanCandidate) -> str:
        """Render the plan as a human-readable Markdown document."""
        lines = [
            f"# Execution Plan: {task.title}",
            "",
            f"**Task ID:** {task.id}",
            f"**Plan Score:** {plan.plan_score:.3f}",
            f"**Estimated Cost:** ${plan.estimated_cost_usd:.4f}",
            f"**Estimated Latency:** {plan.estimated_latency_seconds}s",
            f"**Total Subtasks:** {len(plan.subtasks)}",
            "",
            "## Subtasks",
            "",
        ]
        for i, subtask in enumerate(plan.subtasks, 1):
            lines.append(f"### {i}. {subtask.label}")
            lines.append(f"**Capability:** {subtask.capability_class}")
            lines.append(f"**Objective:** {subtask.objective}")
            if subtask.dependency_ids:
                dep_labels = [str(d) for d in subtask.dependency_ids]
                lines.append(f"**Depends on:** {', '.join(dep_labels)}")
            if subtask.acceptance_criteria:
                lines.append("**Acceptance Criteria:**")
                for criterion in subtask.acceptance_criteria:
                    lines.append(f"  - {criterion}")
            lines.append(
                f"**Budget:** {subtask.max_time_budget_seconds}s / ${subtask.max_cost_budget_usd:.2f}"
            )
            lines.append(f"**Risk:** {subtask.risk_level}")
            lines.append("")
        return "\n".join(lines)
