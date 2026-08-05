"""
AgentOS – Multimodal analysis worker.

Accepts images and videos, extracts observable attributes only, records
frame/timestamp references, preserves evidence links, and avoids unsupported
claims about identity, intent, personality, health, or other latent traits.
"""

from __future__ import annotations

import base64
import json
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_IMAGE_ANALYSIS_SYSTEM_PROMPT = """You are a precise visual analysis assistant.

Your task is to describe only OBSERVABLE attributes of the provided image.

PROHIBITED claims (never make these):
- Identity of any person
- Intent, emotion, or mental state of any person
- Health, age, race, gender, or other biometric attributes
- Legally sensitive attributes

REQUIRED:
- Describe visible objects, text, colours, shapes, spatial relationships
- Describe any visible text using OCR
- Assign a confidence score to each observation
- Clearly label uncertain observations

Return JSON:
{
  "observations": [{"description": str, "confidence": float, "location": str}],
  "ocr_results": [{"text": str, "location": str, "confidence": float}],
  "object_references": [{"object": str, "count": int, "confidence": float}],
  "overall_description": str,
  "confidence": float,
  "limitations": ["..."]
}"""


class MultimodalAnalysisWorker(BaseWorker):
    """Multimodal analysis capability worker."""

    capability_class = "multimodal_analysis"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        storage_key: str = worker_input.inputs.get("storage_key", "")
        content_type: str = worker_input.inputs.get("content_type", "image/jpeg")
        analysis_objective: str = worker_input.inputs.get(
            "analysis_objective", worker_input.objective
        )

        if not storage_key:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No storage_key provided.",
                error_code="MISSING_INPUT",
                error_message="inputs.storage_key is required.",
                confidence_estimate=0.0,
            )

        # ── Download media ────────────────────────────────────────────────────
        try:
            media_bytes = await download_bytes(
                bucket=settings.MINIO_INPUTS_BUCKET,
                key=storage_key,
            )
        except Exception as exc:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Failed to download media: {exc}",
                error_code="DOWNLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        base_type = content_type.split(";")[0].strip().lower()
        is_video = base_type.startswith("video/")

        if is_video:
            result_data = await self._analyse_video(
                media_bytes, base_type, analysis_objective, worker_input
            )
        else:
            result_data = await self._analyse_image(
                media_bytes, base_type, analysis_objective, worker_input
            )

        # Upload analysis result
        out_key = artifact_key(
            str(worker_input.task_id),
            f"multimodal_{worker_input.subtask_id}.json",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=out_key,
            text=json.dumps(result_data, default=str, indent=2),
            content_type="application/json",
        )

        confidence = float(result_data.get("confidence", 0.6))

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=result_data.get("overall_description", "")[:400],
            output_keys=[out_key],
            output_data={
                "observations": result_data.get("observations", []),
                "ocr_results": result_data.get("ocr_results", []),
                "object_references": result_data.get("object_references", []),
                "temporal_events": result_data.get("temporal_events", []),
                "overall_description": result_data.get("overall_description", ""),
                "limitations": result_data.get("limitations", []),
                "confidence": confidence,
            },
            validation_notes=[
                f"Media type: {'video' if is_video else 'image'}",
                f"Observations: {len(result_data.get('observations', []))}",
                f"OCR results: {len(result_data.get('ocr_results', []))}",
            ],
            confidence_estimate=min(1.0, max(0.0, confidence)),
        )

    async def _analyse_image(
        self,
        media_bytes: bytes,
        content_type: str,
        objective: str,
        worker_input: WorkerInput,
    ) -> Dict[str, Any]:
        """Analyse a single image via the vision-capable LLM."""
        # Encode image as base64 data URL for the Fireworks vision API
        b64 = base64.b64encode(media_bytes).decode("ascii")
        data_url = f"data:{content_type};base64,{b64}"

        from schemas.provider import ChatCompletionRequest, ChatMessage
        from services.providers.router import routed_chat_completion

        request = ChatCompletionRequest(
            messages=[
                ChatMessage(role="system", content=_IMAGE_ANALYSIS_SYSTEM_PROMPT),
                ChatMessage(
                    role="user",
                    content=[
                        {
                            "type": "text",
                            "text": f"Analysis objective: {objective}\n\nAnalyse this image:",
                        },
                        {
                            "type": "image_url",
                            "image_url": {"url": data_url},
                        },
                    ],
                ),
            ],
            response_format={"type": "json_object"},
            temperature=0.1,
        )

        import time as _time

        start = _time.monotonic()
        response = await routed_chat_completion(request)
        elapsed_ms = int((_time.monotonic() - start) * 1000)

        self._record_tool_call(
            tool_name="vision_analysis",
            input_summary=f"objective={objective[:60]!r}",
            output_summary=f"tokens={response.usage.total_tokens}",
            elapsed_ms=elapsed_ms,
            success=True,
            tokens_used=response.usage.total_tokens,
            reasoning_trace=response.reasoning_trace,
        )

        try:
            return json.loads(response.content)
        except json.JSONDecodeError:
            return {
                "observations": [],
                "ocr_results": [],
                "object_references": [],
                "overall_description": response.content[:500],
                "confidence": 0.4,
                "limitations": ["JSON parse failed; raw text returned."],
            }

    async def _analyse_video(
        self,
        media_bytes: bytes,
        content_type: str,
        objective: str,
        worker_input: WorkerInput,
    ) -> Dict[str, Any]:
        """
        Analyse a video by sampling key frames and analysing each.

        For production use, ffmpeg/decord would be used for frame sampling.
        This implementation uses Pillow + imageio for basic GIF/video support.
        """
        # For now, treat the first frame of video as an image
        # A full implementation would extract frames at configurable intervals
        try:
            from PIL import Image

            img = Image.open(io.BytesIO(media_bytes))
            img_bytes_io = io.BytesIO()
            img.save(img_bytes_io, format="JPEG")
            frame_bytes = img_bytes_io.getvalue()
            frame_result = await self._analyse_image(
                frame_bytes, "image/jpeg", objective, worker_input
            )
            frame_result["temporal_events"] = [
                {"timestamp": "0:00", "description": "First frame analysed"}
            ]
            frame_result["limitations"] = frame_result.get("limitations", []) + [
                "Only first frame analysed; full video processing requires ffmpeg."
            ]
            return frame_result
        except Exception as exc:
            return {
                "observations": [],
                "ocr_results": [],
                "object_references": [],
                "temporal_events": [],
                "overall_description": f"Video analysis failed: {exc}",
                "confidence": 0.0,
                "limitations": [str(exc)],
            }


import io
