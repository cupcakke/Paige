"""
AgentOS – Synthesis worker.

Aggregates validated outputs from all predecessor subtasks into a final
coherent deliverable with inline citations and provenance tracking.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, upload_text
from schemas.worker import EvidenceReference, ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_SYNTHESIS_SYSTEM_PROMPT = """You are a synthesis engine for an autonomous AI platform.

Your role is to integrate verified research, analysis, and generated artifacts from multiple
specialist workers into a single coherent, high-quality final deliverable.

Requirements:
1. Preserve all inline citations from source materials using [Source: URL or reference] notation.
2. Resolve conflicts using source quality, recency, directness, and confidence scores.
3. Label derived values, assumptions, and confidence levels explicitly.
4. Structure the output clearly according to the requested output format.
5. Include a summary of known limitations.
6. Do NOT invent facts not present in the provided materials.

Return a JSON object:
{
  "final_output": "...",
  "format": "markdown",
  "citations": [{"ref": "...", "url": "...", "excerpt": "..."}],
  "key_findings": ["..."],
  "limitations": ["..."],
  "confidence": 0.0–1.0
}"""


class SynthesisWorker(BaseWorker):
    """Synthesis capability worker – final aggregation step."""

    capability_class = "synthesis"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        subtask_results: List[Dict[str, Any]] = worker_input.inputs.get(
            "subtask_results", []
        )
        output_formats: List[str] = worker_input.inputs.get(
            "output_formats", ["markdown"]
        )
        task_objective: str = worker_input.inputs.get(
            "task_objective", worker_input.objective
        )

        if not subtask_results:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No subtask results provided for synthesis.",
                error_code="NO_INPUTS",
                error_message="subtask_results is empty.",
                confidence_estimate=0.0,
            )

        # ── Prepare synthesis context ──────────────────────────────────────────
        context_parts = []
        for i, sr in enumerate(subtask_results, 1):
            context_parts.append(
                f"--- Source {i}: {sr.get('label', f'Subtask {i}')} ---\n"
                f"Summary: {sr.get('summary', '')}\n"
                f"Output: {json.dumps(sr.get('output_data', {}), default=str)[:2000]}\n"
            )

        context_text = "\n".join(context_parts)

        user_prompt = (
            f"Task objective: {task_objective}\n\n"
            f"Requested output formats: {', '.join(output_formats)}\n\n"
            f"Available verified outputs:\n{context_text}\n\n"
            "Synthesise a final comprehensive deliverable."
        )

        content, tokens_used = await self._llm_call(
            system_prompt=_SYNTHESIS_SYSTEM_PROMPT,
            user_prompt=user_prompt,
            response_format={"type": "json_object"},
            temperature=0.2,
        )

        try:
            synthesis = json.loads(content)
        except json.JSONDecodeError:
            synthesis = {
                "final_output": content,
                "format": "text",
                "citations": [],
                "key_findings": [],
                "limitations": ["JSON parsing failed; raw text synthesis provided."],
                "confidence": 0.5,
            }

        final_output = synthesis.get("final_output", "")
        confidence = float(synthesis.get("confidence", 0.7))

        # ── Upload final report ───────────────────────────────────────────────
        primary_format = output_formats[0] if output_formats else "markdown"
        ext_map = {
            "markdown": "md",
            "json": "json",
            "html": "html",
            "text": "txt",
        }
        ext = ext_map.get(primary_format, "md")
        report_key = artifact_key(
            str(worker_input.task_id),
            f"final_report.{ext}",
        )

        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=report_key,
            text=final_output,
            content_type="text/markdown"
            if primary_format == "markdown"
            else "application/octet-stream",
        )

        # Upload full synthesis manifest
        manifest_key = artifact_key(
            str(worker_input.task_id),
            "synthesis_manifest.json",
        )
        manifest = {
            "task_objective": task_objective,
            "output_formats": output_formats,
            "citations": synthesis.get("citations", []),
            "key_findings": synthesis.get("key_findings", []),
            "limitations": synthesis.get("limitations", []),
            "confidence": confidence,
            "source_count": len(subtask_results),
            "artifacts": [
                {
                    "key": report_key,
                    "format": primary_format,
                    "description": "Primary synthesised report",
                }
            ],
        }
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=manifest_key,
            text=json.dumps(manifest, default=str, indent=2),
            content_type="application/json",
        )

        # ── Build evidence references ──────────────────────────────────────────
        evidence_refs = []
        for cit in synthesis.get("citations", []):
            evidence_refs.append(
                EvidenceReference(
                    source_url=cit.get("url"),
                    excerpt=cit.get("excerpt", ""),
                    confidence=0.8,
                )
            )

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=f"Synthesised {len(subtask_results)} source(s) into final report.",
            output_keys=[report_key, manifest_key],
            output_data={
                "summary": (final_output[:500] + "..." if len(final_output) > 500 else final_output),
                "format": primary_format,
                "key_findings": synthesis.get("key_findings", []),
                "limitations": synthesis.get("limitations", []),
                "artifacts": manifest["artifacts"],
                "manifest": manifest,
            },
            evidence_references=evidence_refs,
            validation_notes=[
                f"Sources integrated: {len(subtask_results)}",
                f"Output format: {primary_format}",
                f"Citations: {len(synthesis.get('citations', []))}",
            ],
            confidence_estimate=min(1.0, max(0.0, confidence)),
            resource_usage=ResourceUsage(tokens_total=tokens_used),
        )
