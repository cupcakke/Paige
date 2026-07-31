"""
Tests for the validation engine.
"""

from __future__ import annotations

import uuid
from datetime import datetime, timezone
from unittest.mock import AsyncMock, MagicMock

import pytest

from schemas.worker import EvidenceReference, ResourceUsage, WorkerResult
from services.validation.engine import (
    ValidationEngine,
    _CONFIDENCE_THRESHOLDS,
    _DEFAULT_CONFIDENCE_THRESHOLD,
)


def make_worker_result(
    status: str = "completed",
    confidence: float = 0.9,
    output_data: dict = None,
    error_message: str = None,
    summary: str = "Test output",
    output_keys: list = None,
    evidence: list = None,
    validation_notes: list = None,
) -> WorkerResult:
    return WorkerResult(
        subtask_id=uuid.uuid4(),
        status=status,
        summary=summary,
        confidence_estimate=confidence,
        output_data=output_data or {"summary": summary},
        output_keys=output_keys or [],
        error_message=error_message,
        evidence_references=[
            EvidenceReference(source_url=e, excerpt="sample", confidence=0.8)
            for e in (evidence or [])
        ],
        validation_notes=validation_notes or [],
    )


class TestValidationEngine:
    @pytest.mark.asyncio
    async def test_passes_for_high_confidence_completed_result(self):
        mock_db = AsyncMock()
        mock_db.flush = AsyncMock()
        mock_db.add = MagicMock()

        mock_subtask = MagicMock()
        mock_subtask.id = uuid.uuid4()
        mock_subtask.task_id = uuid.uuid4()
        mock_subtask.status = "RUNNING"
        mock_subtask.capability_class = "research"
        mock_subtask.acceptance_criteria = ["The summary must contain relevant findings"]
        mock_subtask.expected_outputs = {"summary": "expected"}
        mock_subtask.retry_count = 0
        mock_subtask.max_retries = 3
        mock_subtask.correlation_id = "test-corr"
        mock_subtask.label = "Test subtask"
        mock_subtask.objective = "Research something"

        engine = ValidationEngine(mock_db)
        result = make_worker_result(
            status="completed",
            confidence=0.95,
            output_data={"summary": "The research findings show relevant data."},
            output_keys=["tasks/test/artifacts/output.json"],
            evidence=["https://example.com/source1", "https://example.com/source2"],
        )

        report = await engine.validate_subtask_result(
            subtask=mock_subtask,
            result=result,
            task_category="information_retrieval",
        )

        assert report.schema_valid is True
        assert report.confidence_threshold_met is True
        assert report.requires_user_escalation is False

    @pytest.mark.asyncio
    async def test_fails_for_low_confidence_result(self):
        mock_db = AsyncMock()
        mock_db.flush = AsyncMock()
        mock_db.add = MagicMock()

        mock_subtask = MagicMock()
        mock_subtask.id = uuid.uuid4()
        mock_subtask.task_id = uuid.uuid4()
        mock_subtask.status = "RUNNING"
        mock_subtask.capability_class = "code_execution"
        mock_subtask.acceptance_criteria = []
        mock_subtask.expected_outputs = {}
        mock_subtask.retry_count = 0
        mock_subtask.max_retries = 3
        mock_subtask.correlation_id = "test-corr"
        mock_subtask.label = "Execute code"
        mock_subtask.objective = "Run a computation"

        engine = ValidationEngine(mock_db)
        result = make_worker_result(
            status="completed",
            confidence=0.2,  # Below code_execution threshold of 0.90
            output_data={"exit_code": 0, "stdout": ""},
        )

        report = await engine.validate_subtask_result(
            subtask=mock_subtask,
            result=result,
            task_category="code_execution",
        )

        assert report.confidence_threshold_met is False
        assert "confidence_threshold" in report.failing_checks

    @pytest.mark.asyncio
    async def test_fails_for_failed_worker_status(self):
        mock_db = AsyncMock()
        mock_db.flush = AsyncMock()
        mock_db.add = MagicMock()

        mock_subtask = MagicMock()
        mock_subtask.id = uuid.uuid4()
        mock_subtask.task_id = uuid.uuid4()
        mock_subtask.status = "RUNNING"
        mock_subtask.capability_class = "research"
        mock_subtask.acceptance_criteria = []
        mock_subtask.expected_outputs = {}
        mock_subtask.retry_count = 0
        mock_subtask.max_retries = 3
        mock_subtask.correlation_id = "test-corr"
        mock_subtask.label = "Research"
        mock_subtask.objective = "Research something"

        engine = ValidationEngine(mock_db)
        result = make_worker_result(
            status="failed",
            confidence=0.0,
            error_message="HTTP connection timeout.",
        )

        report = await engine.validate_subtask_result(
            subtask=mock_subtask,
            result=result,
            task_category="information_retrieval",
        )

        assert report.overall_passed is False
        assert "worker_status" in report.failing_checks

    @pytest.mark.asyncio
    async def test_escalates_when_retry_budget_exhausted(self):
        mock_db = AsyncMock()
        mock_db.flush = AsyncMock()
        mock_db.add = MagicMock()

        mock_subtask = MagicMock()
        mock_subtask.id = uuid.uuid4()
        mock_subtask.task_id = uuid.uuid4()
        mock_subtask.status = "RUNNING"
        mock_subtask.capability_class = "research"
        mock_subtask.acceptance_criteria = []
        mock_subtask.expected_outputs = {}
        mock_subtask.retry_count = 3
        mock_subtask.max_retries = 3  # Budget exhausted
        mock_subtask.correlation_id = "test-corr"
        mock_subtask.label = "Research"
        mock_subtask.objective = "Research something"

        engine = ValidationEngine(mock_db)
        result = make_worker_result(status="failed", confidence=0.0)

        report = await engine.validate_subtask_result(
            subtask=mock_subtask,
            result=result,
            task_category="information_retrieval",
        )

        assert report.requires_user_escalation is True
        assert report.escalation_reason is not None


class TestConfidenceThresholds:
    def test_all_categories_have_thresholds(self):
        categories = [
            "direct_response",
            "information_retrieval",
            "document_analysis",
            "structured_data_processing",
            "software_generation",
            "web_interaction",
            "code_execution",
            "multimodal_analysis",
            "composite_workflow",
        ]
        for cat in categories:
            assert cat in _CONFIDENCE_THRESHOLDS, f"Missing threshold for {cat!r}"

    def test_code_execution_has_highest_threshold(self):
        assert _CONFIDENCE_THRESHOLDS["code_execution"] >= max(
            v for k, v in _CONFIDENCE_THRESHOLDS.items() if k != "code_execution"
        )

    def test_thresholds_in_valid_range(self):
        for cat, threshold in _CONFIDENCE_THRESHOLDS.items():
            assert 0.0 <= threshold <= 1.0, f"Threshold for {cat!r} out of range: {threshold}"
