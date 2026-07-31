"""
AgentOS – Verification worker.

Validates the output of a predecessor subtask against its acceptance criteria
and produces a structured validation report.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_text, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_VERIFICATION_SYSTEM_PROMPT = """You are a strict quality-assurance verifier.

Given a subtask result and its acceptance criteria, determine whether each criterion is met.
Do not be lenient; require concrete evidence for each claim.

Return JSON:
{
  "passed": bool,
  "criterion_results": [
    {"criterion": str, "passed": bool, "evidence": str, "notes": str}
  ],
  "unsupported_claims": ["..."],
  "confidence": 0.0–1.0,
  "repair_recommendation": str or null
}"""


class VerificationWorker(BaseWorker):
    """Verification capability worker."""

    capability_class = "verification"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        result_key: str = worker_input.inputs.get("result_key", "")
        acceptance_criteria: List[str] = worker_input.inputs.get(
            "acceptance_criteria",
            worker_input.acceptance_criteria or [],
        )
        confidence_threshold: float = float(
            worker_input.inputs.get("confidence_threshold", 0.7)
        )

        if not acceptance_criteria:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="completed",
                summary="No acceptance criteria provided; verification skipped.",
                output_data={"passed": True, "criterion_results": [], "confidence": 1.0},
                confidence_estimate=1.0,
            )

        # ── Load result to verify ─────────────────────────────────────────────
        result_text = "(result not available)"
        if result_key:
            try:
                result_text = await download_text(
                    bucket=settings.MINIO_ARTIFACTS_BUCKET,
                    key=result_key,
                )
                self._record_tool_call(
                    tool_name="download_result",
                    input_summary=f"key={result_key}",
                    output_summary=f"chars={len(result_text)}",
                    success=True,
                )
            except Exception as exc:
                self._record_tool_call(
                    tool_name="download_result",
                    input_summary=f"key={result_key}",
                    success=False,
                    error=str(exc),
                )

        # ── LLM-based criterion evaluation ────────────────────────────────────
        verification_content, tokens = await self._llm_call(
            system_prompt=_VERIFICATION_SYSTEM_PROMPT,
            user_prompt=(
                f"Acceptance criteria:\n{json.dumps(acceptance_criteria, indent=2)}\n\n"
                f"Result to verify (first 6000 chars):\n{result_text[:6000]}\n\n"
                f"Confidence threshold: {confidence_threshold}"
            ),
            response_format={"type": "json_object"},
            temperature=0.1,
        )

        try:
            verification: Dict[str, Any] = json.loads(verification_content)
        except json.JSONDecodeError:
            verification = {
                "passed": False,
                "criterion_results": [],
                "unsupported_claims": [],
                "confidence": 0.3,
                "repair_recommendation": "Verification LLM returned non-JSON.",
            }

        passed: bool = bool(verification.get("passed", False))
        confidence: float = float(verification.get("confidence", 0.5))
        threshold_met = confidence >= confidence_threshold

        if not threshold_met and passed:
            passed = False
            verification["repair_recommendation"] = (
                f"Confidence {confidence:.3f} is below threshold {confidence_threshold:.3f}."
            )

        # Upload verification report
        report_key = artifact_key(
            str(worker_input.task_id),
            f"verification_{worker_input.subtask_id}.json",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=report_key,
            text=json.dumps(verification, default=str, indent=2),
            content_type="application/json",
        )

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed" if passed else "needs_repair",
            summary=(
                f"Verification {'PASSED' if passed else 'FAILED'}. "
                f"Confidence: {confidence:.3f}. "
                f"Criteria checked: {len(acceptance_criteria)}."
            ),
            output_keys=[report_key],
            output_data={
                "passed": passed,
                "confidence_threshold_met": threshold_met,
                "criterion_results": verification.get("criterion_results", []),
                "unsupported_claims": verification.get("unsupported_claims", []),
                "repair_recommendation": verification.get("repair_recommendation"),
            },
            validation_notes=[
                f"Criteria checked: {len(acceptance_criteria)}",
                f"Passed: {passed}",
                f"Confidence: {confidence:.3f} (threshold: {confidence_threshold:.3f})",
            ],
            confidence_estimate=min(1.0, max(0.0, confidence)),
            resource_usage=ResourceUsage(tokens_total=tokens),
        )
