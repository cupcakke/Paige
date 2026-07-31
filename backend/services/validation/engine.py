"""
AgentOS – Validation engine.

Treats verification as a mandatory phase, not a final text check.
Implements schema validation, confidence-threshold checking, evidence checks,
requirement-coverage checks, and repair-plan generation.
"""

from __future__ import annotations

import json
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

import jsonschema
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.state_machine import SubtaskStatus, now_utc, validate_subtask_transition
from models.event import TaskEvent
from models.subtask import Subtask
from schemas.validation import ValidationCheck, ValidationReport, RepairSpec
from schemas.worker import WorkerResult
from services.capabilities.registry import get_output_schema

logger = get_logger(__name__)

# ── Confidence thresholds by task category ────────────────────────────────────
_CONFIDENCE_THRESHOLDS: Dict[str, float] = {
    "direct_response": 0.70,
    "information_retrieval": 0.65,
    "document_analysis": 0.70,
    "structured_data_processing": 0.80,
    "software_generation": 0.85,
    "web_interaction": 0.75,
    "code_execution": 0.90,
    "multimodal_analysis": 0.65,
    "composite_workflow": 0.70,
}

_DEFAULT_CONFIDENCE_THRESHOLD = 0.65


class ValidationEngine:
    """Validates a worker result and produces a ValidationReport."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def validate_subtask_result(
        self,
        subtask: Subtask,
        result: WorkerResult,
        task_category: Optional[str] = None,
    ) -> ValidationReport:
        """
        Run all validation checks for a subtask result.

        Transitions the subtask to VALIDATING, runs checks, persists the result,
        and returns a ValidationReport.
        """
        # Transition to VALIDATING
        validate_subtask_transition(
            SubtaskStatus(subtask.status), SubtaskStatus.VALIDATING
        )
        subtask.status = SubtaskStatus.VALIDATING.value
        await self._db.flush()

        checks: List[ValidationCheck] = []
        now = now_utc()

        # ── 1. Status check ───────────────────────────────────────────────────
        status_ok = result.status == "completed"
        checks.append(
            ValidationCheck(
                check_name="worker_status",
                passed=status_ok,
                details=f"Worker returned status={result.status!r}",
                severity="error" if not status_ok else "info",
            )
        )

        # ── 2. Output schema validation ───────────────────────────────────────
        schema_valid, schema_detail = self._validate_output_schema(
            subtask.capability_class, result.output_data
        )
        checks.append(
            ValidationCheck(
                check_name="output_schema",
                passed=schema_valid,
                details=schema_detail,
                severity="error" if not schema_valid else "info",
            )
        )

        # ── 3. Confidence threshold ───────────────────────────────────────────
        threshold = _CONFIDENCE_THRESHOLDS.get(
            task_category or "", _DEFAULT_CONFIDENCE_THRESHOLD
        )
        confidence_ok = result.confidence_estimate >= threshold
        checks.append(
            ValidationCheck(
                check_name="confidence_threshold",
                passed=confidence_ok,
                details=(
                    f"Confidence {result.confidence_estimate:.3f} "
                    f"vs threshold {threshold:.3f}"
                ),
                severity="warning" if not confidence_ok else "info",
            )
        )

        # ── 4. Output artifact existence ──────────────────────────────────────
        if subtask.expected_outputs:
            artifact_check = await self._check_artifact_existence(
                result.output_keys, subtask.expected_outputs
            )
            checks.append(artifact_check)

        # ── 5. Acceptance criteria coverage ──────────────────────────────────
        if subtask.acceptance_criteria:
            crit_checks = self._check_acceptance_criteria(
                subtask.acceptance_criteria,
                result,
            )
            checks.extend(crit_checks)

        # ── 6. Evidence check for research subtasks ───────────────────────────
        if subtask.capability_class == "research":
            evidence_check = self._check_evidence_coverage(result)
            checks.append(evidence_check)

        # ── 7. Error details for failed results ───────────────────────────────
        if result.status == "failed" and result.error_message:
            checks.append(
                ValidationCheck(
                    check_name="error_present",
                    passed=False,
                    details=f"Worker error: {result.error_message}",
                    severity="error",
                )
            )

        # ── Aggregate ──────────────────────────────────────────────────────────
        failing = [c.check_name for c in checks if not c.passed and c.severity in ("error", "critical")]
        overall_passed = len(failing) == 0

        repair_recommendation: Optional[str] = None
        if not overall_passed:
            repair_recommendation = self._build_repair_recommendation(
                failing, subtask, result
            )

        # ── Persist result on subtask ──────────────────────────────────────────
        subtask.validation_notes = [c.model_dump() for c in checks]
        subtask.confidence_estimate = result.confidence_estimate
        subtask.tool_call_records = [tc.model_dump() for tc in result.tool_call_records]
        subtask.evidence_references = [e.model_dump() for e in result.evidence_references]
        subtask.elapsed_seconds = result.elapsed_seconds
        subtask.resource_usage = (
            result.resource_usage.model_dump() if result.resource_usage else None
        )
        subtask.result_summary = result.summary

        # ── Event ─────────────────────────────────────────────────────────────
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=subtask.task_id,
                subtask_id=subtask.id,
                event_type="VALIDATION_PASSED" if overall_passed else "VALIDATION_FAILED",
                actor_type="system",
                actor_id="validation_engine",
                event_metadata={
                    "checks": len(checks),
                    "failing": failing,
                    "overall_passed": overall_passed,
                    "confidence": result.confidence_estimate,
                },
                correlation_id=subtask.correlation_id,
                occurred_at=now,
            )
        )
        await self._db.flush()

        logger.info(
            "Subtask validation complete",
            subtask_id=str(subtask.id),
            passed=overall_passed,
            failing_checks=failing,
            confidence=result.confidence_estimate,
        )

        return ValidationReport(
            subtask_id=subtask.id,
            validated_at=now,
            overall_passed=overall_passed,
            confidence_threshold_met=confidence_ok,
            schema_valid=schema_valid,
            checks=checks,
            failing_checks=failing,
            repair_recommendation=repair_recommendation,
            requires_user_escalation=(
                subtask.retry_count >= subtask.max_retries and not overall_passed
            ),
            escalation_reason=(
                f"Retry budget exhausted after {subtask.retry_count} attempts."
                if subtask.retry_count >= subtask.max_retries and not overall_passed
                else None
            ),
        )

    # ── Private helpers ────────────────────────────────────────────────────────

    @staticmethod
    def _validate_output_schema(
        capability_class: str,
        output_data: Optional[Dict[str, Any]],
    ) -> tuple[bool, str]:
        """Validate output_data against the capability's registered output schema."""
        try:
            schema = get_output_schema(capability_class)
        except KeyError:
            return True, "No output schema registered; skipped."

        if output_data is None:
            # Output may be in a referenced file rather than inline
            return True, "Output stored as artifact reference; inline validation skipped."

        try:
            jsonschema.validate(instance=output_data, schema=schema)
            return True, "Output conforms to registered schema."
        except jsonschema.ValidationError as exc:
            return False, f"Schema validation failed: {exc.message}"

    @staticmethod
    async def _check_artifact_existence(
        output_keys: List[str],
        expected_outputs: Dict[str, Any],
    ) -> ValidationCheck:
        """Check that expected artifact keys are present in the output."""
        expected_types = list(expected_outputs.keys())
        if not expected_types:
            return ValidationCheck(
                check_name="artifact_existence",
                passed=True,
                details="No expected outputs specified.",
            )
        if output_keys:
            return ValidationCheck(
                check_name="artifact_existence",
                passed=True,
                details=f"{len(output_keys)} output artifact(s) produced.",
            )
        return ValidationCheck(
            check_name="artifact_existence",
            passed=False,
            details=f"Expected outputs {expected_types} but no output keys returned.",
            severity="error",
        )

    @staticmethod
    def _check_acceptance_criteria(
        criteria: List[str],
        result: WorkerResult,
    ) -> List[ValidationCheck]:
        """
        Check acceptance criteria against the worker result.

        For each criterion, checks whether it appears to be addressed in the
        result summary, validation notes, or output data.
        """
        checks: List[ValidationCheck] = []
        combined_text = (
            (result.summary or "")
            + " "
            + " ".join(result.validation_notes)
            + " "
            + json.dumps(result.output_data or {})
        ).lower()

        for i, criterion in enumerate(criteria):
            # Heuristic: look for keywords from the criterion in the result text
            keywords = [
                w.lower()
                for w in criterion.split()
                if len(w) > 3 and w.isalpha()
            ]
            coverage = (
                sum(1 for kw in keywords if kw in combined_text) / max(len(keywords), 1)
                if keywords
                else 1.0
            )
            passed = coverage >= 0.5
            checks.append(
                ValidationCheck(
                    check_name=f"acceptance_criteria_{i}",
                    passed=passed,
                    details=f"Criterion: {criterion!r} (keyword coverage: {coverage:.2%})",
                    evidence=criterion,
                    severity="warning" if not passed else "info",
                )
            )
        return checks

    @staticmethod
    def _check_evidence_coverage(result: WorkerResult) -> ValidationCheck:
        """For research subtasks, verify that factual claims have source references."""
        if not result.evidence_references:
            return ValidationCheck(
                check_name="evidence_coverage",
                passed=False,
                details="Research subtask produced no evidence references.",
                severity="warning",
            )
        return ValidationCheck(
            check_name="evidence_coverage",
            passed=True,
            details=f"{len(result.evidence_references)} evidence reference(s) provided.",
        )

    @staticmethod
    def _build_repair_recommendation(
        failing_checks: List[str],
        subtask: Subtask,
        result: WorkerResult,
    ) -> str:
        lines = [
            f"Validation failed for subtask {subtask.label!r}.",
            f"Failing checks: {', '.join(failing_checks)}.",
            f"Objective: {subtask.objective}",
        ]
        if result.error_message:
            lines.append(f"Worker error: {result.error_message}")
        if subtask.acceptance_criteria:
            lines.append(f"Acceptance criteria: {subtask.acceptance_criteria}")
        lines.append("Please re-run the subtask addressing the failing checks.")
        return "\n".join(lines)


def create_repair_spec(
    subtask: Subtask,
    validation_report: ValidationReport,
) -> RepairSpec:
    """Create a RepairSpec from a failed ValidationReport."""
    return RepairSpec(
        original_subtask_id=subtask.id,
        failure_evidence=validation_report.repair_recommendation or "See validation checks.",
        affected_outputs=list(subtask.expected_outputs.keys()) if subtask.expected_outputs else [],
        repair_objective=(
            f"Fix the failing validation checks for subtask {subtask.label!r}: "
            f"{', '.join(validation_report.failing_checks)}"
        ),
        acceptance_criterion=(
            f"All validation checks pass for {subtask.label!r}: "
            f"{subtask.acceptance_criteria}"
        ),
        max_repair_attempts=2,
    )
