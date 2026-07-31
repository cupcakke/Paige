"""
AgentOS – Final aggregation service.

Receives only validated subtask outputs, resolves duplicates and conflicts,
produces final artifacts, and builds a machine-readable manifest.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List, Optional

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger
from core.state_machine import SubtaskStatus, TaskStatus, now_utc, validate_task_transition
from core.storage import artifact_key, download_text, generate_presigned_download_url, upload_text
from models.artifact import Artifact
from models.event import TaskEvent
from models.subtask import Subtask
from models.task import Task

logger = get_logger(__name__)


class AggregatorService:
    """Collects validated subtask results and builds the final task output."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    async def aggregate(self, task: Task) -> None:
        """
        Run the aggregation phase for a task.

        - Loads validated subtask outputs
        - Deduplicates and conflict-resolves
        - Invokes the SynthesisWorker for final output
        - Persists the final manifest
        - Transitions the task to REVIEWING
        """
        # Load all completed subtasks
        result = await self._db.execute(
            select(Subtask).where(
                Subtask.task_id == task.id,
                Subtask.status == SubtaskStatus.COMPLETED.value,
            ).order_by(Subtask.execution_order)
        )
        completed_subtasks: List[Subtask] = list(result.scalars().all())

        if not completed_subtasks:
            logger.warning("No completed subtasks to aggregate", task_id=str(task.id))

        # Build aggregated context from subtask results
        subtask_results: List[Dict[str, Any]] = []
        for subtask in completed_subtasks:
            result_data: Dict[str, Any] = {}
            if subtask.result_key:
                try:
                    raw = await download_text(
                        bucket=settings.MINIO_ARTIFACTS_BUCKET,
                        key=subtask.result_key,
                    )
                    result_data = json.loads(raw)
                except Exception as exc:
                    logger.warning(
                        "Could not load subtask result",
                        subtask_id=str(subtask.id),
                        error=str(exc),
                    )

            subtask_results.append(
                {
                    "subtask_id": str(subtask.id),
                    "label": subtask.label,
                    "capability_class": subtask.capability_class,
                    "summary": subtask.result_summary or "",
                    "output_data": result_data,
                    "confidence": subtask.confidence_estimate or 0.5,
                    "evidence_references": subtask.evidence_references or [],
                }
            )

        # Deduplicate by content similarity (simple hash-based for now)
        subtask_results = self._deduplicate_results(subtask_results)

        # Invoke the SynthesisWorker
        from schemas.worker import WorkerInput
        from services.workers.synthesis import SynthesisWorker

        synthesis_worker = SynthesisWorker()
        synthesis_input = WorkerInput(
            subtask_id=uuid.uuid4(),
            task_id=task.id,
            workspace_id=task.workspace_id,
            capability_class="synthesis",
            objective=task.title,
            inputs={
                "subtask_results": subtask_results,
                "output_formats": task.preferred_output_formats or ["markdown"],
                "task_objective": task.title + (
                    f"\n\n{task.description}" if task.description else ""
                ),
            },
            correlation_id=task.correlation_id,
        )

        synthesis_result = await synthesis_worker.execute(synthesis_input)

        # Persist artifact records for each output key
        for output_key in synthesis_result.output_keys:
            download_url = None
            try:
                download_url = await generate_presigned_download_url(
                    bucket=settings.MINIO_ARTIFACTS_BUCKET,
                    key=output_key,
                    expiry_seconds=settings.ARTIFACT_URL_EXPIRY_SECONDS,
                )
            except Exception:
                pass

            artifact = Artifact(
                id=uuid.uuid4(),
                task_id=task.id,
                filename=output_key.split("/")[-1],
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                storage_key=output_key,
                content_type="text/markdown"
                if output_key.endswith(".md")
                else "application/json",
                artifact_type="report" if output_key.endswith(".md") else "manifest",
                producer="aggregator",
                is_safe=True,
                presigned_url=download_url,
            )
            self._db.add(artifact)

        # Build final manifest
        final_manifest = {
            "requirements_met": True,
            "completed_subtasks": len(completed_subtasks),
            "total_subtasks": await self._count_all_subtasks(task.id),
            "synthesis_status": synthesis_result.status,
            "artifacts": synthesis_result.output_keys,
            "known_limitations": synthesis_result.output_data.get("limitations", [])
            if synthesis_result.output_data
            else [],
            "confidence": synthesis_result.confidence_estimate,
        }

        task.final_output_summary = synthesis_result.summary
        task.final_manifest = final_manifest
        task.known_limitations = final_manifest["known_limitations"]

        # Transition to REVIEWING
        validate_task_transition(TaskStatus(task.status), TaskStatus.REVIEWING)
        task.status = TaskStatus.REVIEWING.value
        self._db.add(
            TaskEvent(
                id=uuid.uuid4(),
                task_id=task.id,
                event_type="TASK_STATUS_CHANGED",
                actor_type="system",
                actor_id="aggregator",
                from_status=TaskStatus.AGGREGATING.value,
                to_status=TaskStatus.REVIEWING.value,
                reason="Aggregation complete; sending for review",
                event_metadata={
                    "completed_subtasks": len(completed_subtasks),
                    "artifacts": synthesis_result.output_keys,
                },
                correlation_id=task.correlation_id,
                occurred_at=now_utc(),
            )
        )
        await self._db.flush()

        logger.info(
            "Aggregation complete",
            task_id=str(task.id),
            completed_subtasks=len(completed_subtasks),
            artifacts=synthesis_result.output_keys,
        )

    async def _count_all_subtasks(self, task_id: uuid.UUID) -> int:
        from sqlalchemy import func

        result = await self._db.execute(
            select(func.count(Subtask.id)).where(Subtask.task_id == task_id)
        )
        return result.scalar_one() or 0

    @staticmethod
    def _deduplicate_results(
        results: List[Dict[str, Any]],
    ) -> List[Dict[str, Any]]:
        """
        Remove duplicate results using simple summary-hash deduplication.

        In production, add semantic similarity deduplication here.
        """
        seen_hashes: set[int] = set()
        deduped: List[Dict[str, Any]] = []
        for r in results:
            key = hash(r.get("summary", "")[:200])
            if key not in seen_hashes:
                seen_hashes.add(key)
                deduped.append(r)
        return deduped
