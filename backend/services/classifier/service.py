"""
AgentOS – Task classification service.

Evaluates a task and produces a validated ClassificationResult that determines
routing, risk assessment, required capabilities, and whether user approval is
needed before execution proceeds.
"""

from __future__ import annotations

import json
import uuid
from datetime import datetime, timezone
from typing import Optional

from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.state_machine import TaskStatus, now_utc, validate_task_transition
from models.event import TaskEvent
from models.task import Task
from schemas.classification import ClassificationResult
from schemas.provider import ChatCompletionRequest, ChatMessage
from services.providers.router import routed_chat_completion

logger = get_logger(__name__)

# ── Approval-triggering actions ───────────────────────────────────────────────
_APPROVAL_TRIGGER_KEYWORDS = frozenset(
    {
        "create account",
        "sign up",
        "spend money",
        "purchase",
        "buy",
        "send email",
        "send message",
        "post tweet",
        "post to",
        "delete",
        "destroy",
        "drop database",
        "production",
        "deploy to production",
        "alter production",
        "expose private",
        "share credentials",
        "legal",
        "contract",
        "irreversible",
    }
)

_CLASSIFICATION_SCHEMA = {
    "type": "object",
    "required": [
        "task_category",
        "confidence_score",
        "risk_level",
        "required_capabilities",
        "estimated_cost_usd",
        "estimated_latency_seconds",
        "execution_tier",
        "reasoning",
        "requires_approval",
        "approval_reasons",
    ],
    "properties": {
        "task_category": {
            "type": "string",
            "enum": [
                "direct_response",
                "information_retrieval",
                "document_analysis",
                "structured_data_processing",
                "software_generation",
                "web_interaction",
                "code_execution",
                "multimodal_analysis",
                "composite_workflow",
            ],
        },
        "confidence_score": {"type": "number", "minimum": 0.0, "maximum": 1.0},
        "risk_level": {"type": "string", "enum": ["low", "medium", "high", "critical"]},
        "required_capabilities": {"type": "array", "items": {"type": "string"}},
        "estimated_cost_usd": {"type": "number", "minimum": 0.0},
        "estimated_latency_seconds": {"type": "integer", "minimum": 0},
        "execution_tier": {
            "type": "string",
            "enum": ["instant", "simple", "multi_step", "supervised"],
        },
        "reasoning": {"type": "string"},
        "requires_approval": {"type": "boolean"},
        "approval_reasons": {"type": "array", "items": {"type": "string"}},
    },
    "additionalProperties": False,
}

_SYSTEM_PROMPT = """You are a precise task-classification engine for an autonomous AI platform.

Your role is to analyse the given task and produce a structured classification result.

Task categories:
- direct_response: Simple questions, definitions, quick calculations – can be answered in one LLM call.
- information_retrieval: Requires web search, fact-checking, or knowledge lookup.
- document_analysis: Requires reading, extracting, or summarising uploaded documents.
- structured_data_processing: Requires parsing/transforming/analysing spreadsheets, CSVs, or databases.
- software_generation: Requires writing, testing, or debugging a software application.
- web_interaction: Requires navigating websites, form submission, or scraping.
- code_execution: Requires running code in a sandbox to compute a result.
- multimodal_analysis: Requires interpreting images or videos.
- composite_workflow: Requires multiple of the above in a coordinated pipeline.

Execution tiers:
- instant: Single LLM call, no tools needed.
- simple: One-step tool use (single capability invocation).
- multi_step: A DAG of multiple subtasks with dependencies.
- supervised: Multi-step but requires explicit user approval before starting.

Risk levels:
- low: Read-only, no external side-effects, easily reversible.
- medium: Reads external data, may have minor side-effects.
- high: Creates or modifies external data, has real-world consequences.
- critical: Irreversible actions, financial transactions, identity, legal, or infrastructure changes.

Use conservative routing: when in doubt, route to a higher-tier or flag for approval.
Mark requires_approval=true when the task would: create accounts, spend money, send external messages, alter production infrastructure, expose private data, or perform any irreversible action.

Return a JSON object matching the provided schema exactly."""


class ClassifierService:
    """Classifies a task by calling the LLM and parsing a structured result."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def classify(
        self,
        task: Task,
        actor_id: Optional[str] = None,
    ) -> ClassificationResult:
        """
        Run classification for the given task.

        Updates the task record in-place and persists transition events.
        """
        # Record transition to CLASSIFYING
        validate_task_transition(
            TaskStatus(task.status), TaskStatus.CLASSIFYING
        )
        task.status = TaskStatus.CLASSIFYING.value
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_STATUS_CHANGED",
                actor_type="system",
                actor_id="classifier",
                from_status=TaskStatus.CREATED.value,
                to_status=TaskStatus.CLASSIFYING.value,
                reason="Classification started",
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        # ── Build classification prompt ────────────────────────────────────────
        input_summary = self._build_input_summary(task)
        user_content = (
            f"Task title: {task.title}\n\n"
            f"Task description: {task.description or '(none)'}\n\n"
            f"Input summary: {input_summary}\n\n"
            f"Workspace policy: requires_approval={task.requires_approval}"
        )

        # Quick heuristic: scan title/description for approval triggers
        combined_text = (
            (task.title + " " + (task.description or "")).lower()
        )
        preemptive_approval = any(
            kw in combined_text for kw in _APPROVAL_TRIGGER_KEYWORDS
        )

        request = ChatCompletionRequest(
            messages=[
                ChatMessage(role="system", content=_SYSTEM_PROMPT),
                ChatMessage(role="user", content=user_content),
            ],
            response_format={"type": "json_object", "schema": _CLASSIFICATION_SCHEMA},
            reasoning_effort="max",
            reasoning_history="preserved",
        )

        response = await routed_chat_completion(request)
        from services.reasoning_trace import persist_reasoning_trace

        await persist_reasoning_trace(
            self._db,
            task_id=task.id,
            reasoning_trace=response.reasoning_trace,
            actor_id="classifier",
            correlation_id=task.correlation_id,
            metadata={
                "provider": response.provider_choice.provider,
                "model": response.provider_choice.model,
                "tokens_used": response.usage.total_tokens,
            },
        )

        # ── Parse and validate result ─────────────────────────────────────────
        try:
            raw: dict = json.loads(response.content)
        except json.JSONDecodeError as exc:
            logger.error(
                "Classifier returned non-JSON",
                task_id=str(task.id),
                content=response.content[:500],
            )
            raise ValueError(f"Classifier returned non-JSON: {exc}") from exc

        # Force approval when the heuristic fired
        if preemptive_approval and not raw.get("requires_approval", False):
            raw["requires_approval"] = True
            raw.setdefault("approval_reasons", []).append(
                "Heuristic: task text contains potentially irreversible or externally visible action keywords."
            )

        result = ClassificationResult(**raw)

        # ── Persist classification on the task ────────────────────────────────
        task.task_category = result.task_category
        task.confidence_score = result.confidence_score
        task.risk_level = result.risk_level
        task.required_capabilities = result.required_capabilities
        task.estimated_cost_usd = result.estimated_cost_usd
        task.estimated_latency_seconds = result.estimated_latency_seconds
        task.execution_tier = result.execution_tier
        if result.requires_approval:
            task.requires_approval = True
            task.approval_reason = "; ".join(result.approval_reasons)

        # Update token usage
        task.total_tokens_used = (
            (task.total_tokens_used or 0) + response.usage.total_tokens
        )
        task.actual_cost_usd = (
            (task.actual_cost_usd or 0.0) + (response.usage.cost_usd or 0.0)
        )

        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_CLASSIFIED",
                actor_type="system",
                actor_id="classifier",
                reason=f"Category={result.task_category}, tier={result.execution_tier}, risk={result.risk_level}",
                event_metadata={
                    "task_category": result.task_category,
                    "confidence_score": result.confidence_score,
                    "risk_level": result.risk_level,
                    "execution_tier": result.execution_tier,
                    "requires_approval": result.requires_approval,
                    "tokens_used": response.usage.total_tokens,
                },
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        logger.info(
            "Task classified",
            task_id=str(task.id),
            category=result.task_category,
            tier=result.execution_tier,
            risk=result.risk_level,
            requires_approval=result.requires_approval,
        )

        return result

    @staticmethod
    def _build_input_summary(task: Task) -> str:
        """Build a text summary of the task's inputs for the classifier."""
        refs = task.input_references or {}
        parts = []
        files = refs.get("files", [])
        if files:
            file_list = ", ".join(
                f"{f.get('original_filename','?')} ({f.get('content_type','?')})"
                for f in files
            )
            parts.append(f"Uploaded files: {file_list}")
        urls = refs.get("urls", [])
        if urls:
            parts.append(f"URLs: {', '.join(str(u) for u in urls)}")
        texts = refs.get("texts", [])
        if texts:
            snippet = " | ".join(str(t)[:100] for t in texts)
            parts.append(f"Inline text snippets: {snippet}")
        return " | ".join(parts) if parts else "No additional inputs."
