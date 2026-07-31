"""
AgentOS – Document extraction worker.

Extracts text, structure, tables, and metadata from uploaded documents
(PDF, DOCX, XLSX, plain text, CSV, Markdown).
"""

from __future__ import annotations

import hashlib
import io
import json
import os
from typing import Any, Dict, List, Optional, Tuple

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)


class DocumentExtractionWorker(BaseWorker):
    """Document extraction capability worker."""

    capability_class = "document_extraction"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        storage_key: str = worker_input.inputs.get("storage_key", "")
        content_type: str = worker_input.inputs.get(
            "content_type", "application/octet-stream"
        )
        extract_tables: bool = bool(worker_input.inputs.get("extract_tables", True))

        if not storage_key:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No storage_key provided.",
                error_code="MISSING_INPUT",
                error_message="inputs.storage_key is required.",
                confidence_estimate=0.0,
            )

        # ── Download the input file ───────────────────────────────────────────
        self._record_tool_call(
            tool_name="download_artifact",
            input_summary=f"key={storage_key}",
        )
        try:
            raw_bytes = await download_bytes(
                bucket=settings.MINIO_INPUTS_BUCKET,
                key=storage_key,
            )
        except Exception as exc:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Failed to download input file: {exc}",
                error_code="DOWNLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        self._record_tool_call(
            tool_name="download_artifact",
            input_summary=f"key={storage_key}",
            output_summary=f"size={len(raw_bytes)} bytes",
            success=True,
        )

        # ── Extract text based on content type ────────────────────────────────
        try:
            text, tables, metadata, page_count = await self._extract(
                raw_bytes, content_type, extract_tables
            )
        except Exception as exc:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Extraction failed: {exc}",
                error_code="EXTRACTION_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        # ── LLM-assisted structure understanding ──────────────────────────────
        summary_content, tokens = await self._llm_call(
            system_prompt=(
                "You are a document analysis assistant. "
                "Given extracted document text, produce a concise structured summary. "
                "Return JSON: {\"summary\": str, \"key_sections\": [str], "
                "\"document_type\": str, \"confidence\": float}"
            ),
            user_prompt=(
                f"Document text (first 4000 chars):\n{text[:4000]}\n\n"
                f"Objective: {worker_input.objective}"
            ),
            response_format={"type": "json_object"},
        )

        try:
            summary_data = json.loads(summary_content)
        except json.JSONDecodeError:
            summary_data = {
                "summary": summary_content[:500],
                "key_sections": [],
                "document_type": "unknown",
                "confidence": 0.5,
            }

        # ── Store extracted text as artifact ──────────────────────────────────
        out_key = artifact_key(
            str(worker_input.task_id),
            f"extracted_{worker_input.subtask_id}.json",
        )
        payload = {
            "text": text,
            "tables": tables,
            "metadata": metadata,
            "page_count": page_count,
            "summary": summary_data,
            "source_key": storage_key,
            "char_count": len(text),
        }
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=out_key,
            text=json.dumps(payload, default=str, indent=2),
            content_type="application/json",
        )

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=summary_data.get("summary", "")[:500],
            output_keys=[out_key],
            output_data={
                "text": text[:2000],
                "page_count": page_count,
                "tables": tables[:5] if tables else [],
                "metadata": metadata,
                "document_type": summary_data.get("document_type", "unknown"),
                "key_sections": summary_data.get("key_sections", []),
            },
            validation_notes=[
                f"Extracted {len(text)} characters",
                f"Pages: {page_count}",
                f"Tables found: {len(tables)}",
            ],
            confidence_estimate=float(summary_data.get("confidence", 0.7)),
            resource_usage=ResourceUsage(tokens_total=tokens),
        )

    async def _extract(
        self,
        raw_bytes: bytes,
        content_type: str,
        extract_tables: bool,
    ) -> Tuple[str, List[Any], Dict[str, Any], int]:
        """Extract text, tables, metadata, and page count based on MIME type."""
        base_type = content_type.split(";")[0].strip().lower()
        text = ""
        tables: List[Any] = []
        metadata: Dict[str, Any] = {}
        page_count = 1

        if base_type == "application/pdf":
            text, tables, metadata, page_count = self._extract_pdf(
                raw_bytes, extract_tables
            )
        elif base_type in (
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "application/msword",
        ):
            text, metadata = self._extract_docx(raw_bytes)
        elif base_type in (
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.ms-excel",
        ):
            text, tables, metadata = self._extract_excel(raw_bytes)
        elif base_type in ("text/csv",):
            text, tables = self._extract_csv(raw_bytes)
        elif base_type in ("text/plain", "text/markdown"):
            text = raw_bytes.decode("utf-8", errors="replace")
        else:
            # Try UTF-8 decode for unknown text types
            text = raw_bytes.decode("utf-8", errors="replace")

        return text, tables, metadata, page_count

    @staticmethod
    def _extract_pdf(
        raw_bytes: bytes, extract_tables: bool
    ) -> Tuple[str, List[Any], Dict[str, Any], int]:
        import PyPDF2

        reader = PyPDF2.PdfReader(io.BytesIO(raw_bytes))
        page_count = len(reader.pages)
        text_parts = []
        for page in reader.pages:
            page_text = page.extract_text() or ""
            text_parts.append(page_text)
        text = "\n".join(text_parts)
        metadata: Dict[str, Any] = {}
        if reader.metadata:
            metadata = {k: str(v) for k, v in reader.metadata.items()}
        return text, [], metadata, page_count

    @staticmethod
    def _extract_docx(raw_bytes: bytes) -> Tuple[str, Dict[str, Any]]:
        import docx

        doc = docx.Document(io.BytesIO(raw_bytes))
        paragraphs = [p.text for p in doc.paragraphs if p.text.strip()]
        text = "\n".join(paragraphs)
        metadata = {
            "paragraph_count": len(paragraphs),
            "core_properties": {
                "title": doc.core_properties.title or "",
                "author": doc.core_properties.author or "",
            },
        }
        return text, metadata

    @staticmethod
    def _extract_excel(raw_bytes: bytes) -> Tuple[str, List[Any], Dict[str, Any]]:
        import pandas as pd

        xls = pd.read_excel(io.BytesIO(raw_bytes), sheet_name=None)
        text_parts = []
        tables = []
        for sheet_name, df in xls.items():
            text_parts.append(f"Sheet: {sheet_name}\n{df.to_string(index=False)}")
            tables.append(
                {
                    "sheet_name": sheet_name,
                    "rows": len(df),
                    "cols": len(df.columns),
                    "columns": list(df.columns),
                    "preview": df.head(5).to_dict(orient="records"),
                }
            )
        metadata = {"sheet_count": len(xls), "sheet_names": list(xls.keys())}
        return "\n\n".join(text_parts), tables, metadata

    @staticmethod
    def _extract_csv(raw_bytes: bytes) -> Tuple[str, List[Any]]:
        import pandas as pd

        df = pd.read_csv(io.BytesIO(raw_bytes))
        text = df.to_string(index=False)
        tables = [
            {
                "rows": len(df),
                "cols": len(df.columns),
                "columns": list(df.columns),
                "preview": df.head(10).to_dict(orient="records"),
            }
        ]
        return text, tables
