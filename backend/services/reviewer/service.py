"""
AgentOS – Independent review service.

Compares the original user requirements with the proposed final output,
identifies gaps and policy violations, and either marks the task COMPLETED
or transitions it back to REPAIRING with corrective subtasks.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List, Optional

from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.state_machine import TaskStatus, now_utc, validate_task_transition
from models.event import TaskEvent
from models.task import Task
from schemas.provider import ChatCompletionRequest, ChatMessage
from schemas.validation import ReviewResult
from services.providers.router import routed_chat_completion

logger = get_logger(__name__)

_REVIEW_SYSTEM_PROMPT = """You are a strict quality-assurance reviewer for an autonomous AI system.

Your task is to compare the original user requirements against the produced final output
and determine whether all requirements have been met.

Be thorough and conservative: any ambiguity in requirement coverage should be flagged.

Return JSON:
{
  "passed": bool,
  "missing_requirements": ["..."],
  "unsupported_claims": ["..."],
  "incomplete_artifacts": ["..."],
  "unmet_acceptance_criteria": ["..."],
  "policy_violations": ["..."],
  "unresolved_validation_failures": ["..."],
  "corrective_subtasks": [
    {
      "label": str,
      "capability_class": str,
      "objective": str,
      "acceptance_criterion": str
    }
  ],
  "review_summary": str,
  "confidence": 0.0–1.0
}"""


class ReviewerService:
    """Independent review of the final task output."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def review(self, task: Task) -> ReviewResult:
        """
        Run the independent review.

        Returns a ReviewResult. If review passes, transitions task to COMPLETED.
        If review fails, transitions task to REPAIRING.
        """
        # Build review prompt
        requirements_text = (
            f"Original title: {task.title}\n"
            f"Description: {task.description or '(none)'}\n"
            f"Preferred output formats: {task.preferred_output_formats or []}\n"
        )

        if task.plan and task.plan.plan_graph:
            acceptance_criteria = []
            for subtask_spec in task.plan.plan_graph.get("subtasks", []):
                criteria = subtask_spec.get("acceptance_criteria") or []
                acceptance_criteria.extend(criteria)
            requirements_text += f"\nAcceptance criteria:\n"
            for i, c in enumerate(acceptance_criteria, 1):
                requirements_text += f"  {i}. {c}\n"

        output_text = json.dumps(task.final_manifest or {}, indent=2, default=str)
        summary_text = task.final_output_summary or "(no summary)"

        request = ChatCompletionRequest(
            messages=[
                ChatMessage(role="system", content=_REVIEW_SYSTEM_PROMPT),
                ChatMessage(
                    role="user",
                    content=(
                        f"USER REQUIREMENTS:\n{requirements_text}\n\n"
                        f"FINAL OUTPUT SUMMARY:\n{summary_text}\n\n"
                        f"FINAL MANIFEST:\n{output_text[:4000]}\n\n"
                        "Perform a thorough review."
                    ),
                ),
            ],
            response_format={"type": "json_object"},
            reasoning_effort="max",
            reasoning_history="preserved",
        )

        response = await routed_chat_completion(request)
        from services.reasoning_trace import persist_reasoning_trace

        await persist_reasoning_trace(
            self._db,
            task_id=task.id,
            reasoning_trace=response.reasoning_trace,
            actor_id="reviewer",
            correlation_id=task.correlation_id,
            metadata={
                "provider": response.provider_choice.provider,
                "model": response.provider_choice.model,
                "tokens_used": response.usage.total_tokens,
            },
        )

        # Update cost
        task.total_tokens_used = (
            (task.total_tokens_used or 0) + response.usage.total_tokens
        )
        task.actual_cost_usd = (
            (task.actual_cost_usd or 0.0) + (response.usage.cost_usd or 0.0)
        )

        try:
            raw: Dict[str, Any] = json.loads(response.content)
        except json.JSONDecodeError:
            raw = {
                "passed": False,
                "review_summary": response.content[:500],
                "confidence": 0.3,
                "missing_requirements": ["Review LLM returned non-JSON."],
                "unsupported_claims": [],
                "incomplete_artifacts": [],
                "unmet_acceptance_criteria": [],
                "policy_violations": [],
                "unresolved_validation_failures": [],
                "corrective_subtasks": [],
            }

        review = ReviewResult(
            task_id=task.id,
            reviewed_at=now_utc(),
            **raw,
        )

        if review.passed:
            # Transition to COMPLETED
            validate_task_transition(TaskStatus(task.status), TaskStatus.COMPLETED)
            task.status = TaskStatus.COMPLETED.value
            task.completed_at = now_utc()
            self._db.add(
                TaskEvent(
                    id=uuid.uuid4(),
                    task_id=task.id,
                    event_type="TASK_STATUS_CHANGED",
                    actor_type="system",
                    actor_id="reviewer",
                    from_status=TaskStatus.REVIEWING.value,
                    to_status=TaskStatus.COMPLETED.value,
                    reason="Independent review passed",
                    event_metadata={
                        "confidence": review.confidence,
                        "review_summary": review.review_summary[:200],
                    },
                    correlation_id=task.correlation_id,
                    occurred_at=now_utc(),
                )
            )
            logger.info(
                "Task review passed – marking COMPLETED",
                task_id=str(task.id),
                confidence=review.confidence,
            )
        else:
            # Transition to REPAIRING
            if task.repair_count >= (task.max_repair_attempts or settings.DEFAULT_MAX_REPAIR_ATTEMPTS):
                # Repair budget exhausted – mark FAILED with unresolved limitations
                task.status = TaskStatus.FAILED.value
                task.failed_at = now_utc()
                task.error_code = "REVIEW_FAILED_REPAIR_BUDGET_EXHAUSTED"
                task.error_message = review.review_summary
                known_limitations = task.known_limitations or []
                known_limitations.extend(review.missing_requirements)
                known_limitations.extend(review.unmet_acceptance_criteria)
                task.known_limitations = known_limitations

                self._db.add(
                    TaskEvent(
                        id=uuid.uuid4(),
                        task_id=task.id,
                        event_type="TASK_STATUS_CHANGED",
                        actor_type="system",
                        actor_id="reviewer",
                        from_status=TaskStatus.REVIEWING.value,
                        to_status=TaskStatus.FAILED.value,
                        reason="Review failed and repair budget exhausted",
                        event_metadata={"review_summary": review.review_summary[:200]},
                        correlation_id=task.correlation_id,
                        occurred_at=now_utc(),
                    )
                )
                logger.warning(
                    "Task review failed – repair budget exhausted, marking FAILED",
                    task_id=str(task.id),
                )
            else:
                validate_task_transition(TaskStatus(task.status), TaskStatus.REPAIRING)
                task.status = TaskStatus.REPAIRING.value
                task.repair_count += 1
                self._db.add(
                    TaskEvent(
                        id=uuid.uuid4(),
                        task_id=task.id,
                        event_type="TASK_STATUS_CHANGED",
                        actor_type="system",
                        actor_id="reviewer",
                        from_status=TaskStatus.REVIEWING.value,
                        to_status=TaskStatus.REPAIRING.value,
                        reason=f"Review failed: {', '.join(review.missing_requirements[:3])}",
                        event_metadata={
                            "corrective_subtasks": len(review.corrective_subtasks),
                            "missing_requirements": review.missing_requirements[:5],
                        },
                        correlation_id=task.correlation_id,
                        occurred_at=now_utc(),
                    )
                )
                logger.warning(
                    "Task review failed – scheduling repair",
                    task_id=str(task.id),
                    missing_requirements=review.missing_requirements[:3],
                    corrective_subtasks=len(review.corrective_subtasks),
                )

        await self._db.flush()

        # Publish completion/failure event via pub/sub
        from core.redis_client import publish
        await publish(
            f"task:{task.id}:progress",
            {
                "event": "review_complete",
                "task_id": str(task.id),
                "status": task.status,
                "review_passed": review.passed,
                "confidence": review.confidence,
                "summary": review.review_summary[:300],
            },
        )

        return review
