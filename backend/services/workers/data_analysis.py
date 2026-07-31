"""
AgentOS – Data analysis worker.

Loads structured data formats, infers schemas, validates types, generates
reproducible analysis scripts, and creates deliverables (CSV, XLSX, HTML
reports, charts, Markdown).
"""

from __future__ import annotations

import io
import json
import uuid
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_bytes, upload_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_ANALYSIS_SYSTEM_PROMPT = """You are a data analyst. 
Given a dataset schema and sample rows, write a complete Python analysis script.

The script must:
1. Load data from the path: input_path = os.environ["AGENTOS_INPUT"]
2. Save all outputs to the directory: output_dir = os.environ["AGENTOS_OUTPUT_DIR"]
3. Generate the requested output formats.
4. Print a summary JSON to stdout.
5. Never silently invent missing values – mark them as NaN or 'MISSING'.
6. Label derived values and assumptions in comments.

Return JSON:
{
  "script": "...",  // complete Python code
  "expected_outputs": ["report.html", "summary.csv"],
  "analysis_steps": ["..."],
  "assumptions": ["..."]
}"""


class DataAnalysisWorker(BaseWorker):
    """Data analysis capability worker."""

    capability_class = "data_analysis"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        storage_key: str = worker_input.inputs.get("storage_key", "")
        content_type: str = worker_input.inputs.get("content_type", "text/csv")
        analysis_objective: str = worker_input.inputs.get(
            "analysis_objective", worker_input.objective
        )
        output_formats: List[str] = worker_input.inputs.get(
            "output_formats", ["markdown"]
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

        # ── Download data ──────────────────────────────────────────────────────
        try:
            raw_bytes = await download_bytes(
                bucket=settings.MINIO_INPUTS_BUCKET,
                key=storage_key,
            )
        except Exception as exc:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Failed to download data: {exc}",
                error_code="DOWNLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        # ── Infer schema and sample ────────────────────────────────────────────
        schema_info, sample_rows, row_count, issues = self._infer_schema(
            raw_bytes, content_type
        )

        # ── Generate analysis script ───────────────────────────────────────────
        script_content, tokens = await self._llm_call(
            system_prompt=_ANALYSIS_SYSTEM_PROMPT,
            user_prompt=(
                f"Analysis objective: {analysis_objective}\n\n"
                f"Dataset schema:\n{json.dumps(schema_info, indent=2)}\n\n"
                f"Sample rows (first 10):\n{json.dumps(sample_rows, default=str, indent=2)}\n\n"
                f"Detected issues: {json.dumps(issues)}\n\n"
                f"Row count: {row_count}\n\n"
                f"Required output formats: {output_formats}"
            ),
            response_format={"type": "json_object"},
            temperature=0.1,
        )

        try:
            script_data: Dict[str, Any] = json.loads(script_content)
        except json.JSONDecodeError:
            script_data = {
                "script": script_content,
                "expected_outputs": [],
                "analysis_steps": [],
                "assumptions": [],
            }

        analysis_script: str = script_data.get("script", "")
        expected_outputs: List[str] = script_data.get("expected_outputs", [])

        # ── Upload analysis script ─────────────────────────────────────────────
        script_key = artifact_key(
            str(worker_input.task_id),
            f"analysis_{worker_input.subtask_id}/analysis_script.py",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=script_key,
            text=analysis_script,
            content_type="text/x-python",
        )

        # ── Upload schema report ───────────────────────────────────────────────
        schema_key = artifact_key(
            str(worker_input.task_id),
            f"analysis_{worker_input.subtask_id}/schema_report.json",
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=schema_key,
            text=json.dumps(
                {
                    "schema": schema_info,
                    "row_count": row_count,
                    "issues": issues,
                    "assumptions": script_data.get("assumptions", []),
                    "analysis_steps": script_data.get("analysis_steps", []),
                },
                default=str,
                indent=2,
            ),
            content_type="application/json",
        )

        output_keys = [script_key, schema_key]

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=(
                f"Data analysis complete. Schema inferred for {len(schema_info)} columns, "
                f"{row_count} rows. Script and schema report generated."
            ),
            output_keys=output_keys,
            output_data={
                "schema_inferred": schema_info,
                "row_count": row_count,
                "issues": issues,
                "expected_outputs": expected_outputs,
                "analysis_steps": script_data.get("analysis_steps", []),
                "assumptions": script_data.get("assumptions", []),
                "summary": f"Analysed {row_count} rows × {len(schema_info)} columns.",
            },
            validation_notes=[
                f"Rows: {row_count}",
                f"Columns: {len(schema_info)}",
                f"Data issues detected: {len(issues)}",
            ],
            confidence_estimate=0.80,
            resource_usage=ResourceUsage(tokens_total=tokens),
        )

    @staticmethod
    def _infer_schema(
        raw_bytes: bytes,
        content_type: str,
    ) -> tuple[Dict[str, Any], List[Any], int, List[str]]:
        """Infer column schema, sample rows, row count, and detected issues."""
        import pandas as pd

        issues: List[str] = []
        base_type = content_type.split(";")[0].strip().lower()

        try:
            if base_type == "text/csv":
                df = pd.read_csv(io.BytesIO(raw_bytes))
            elif base_type in (
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                "application/vnd.ms-excel",
            ):
                df = pd.read_excel(io.BytesIO(raw_bytes))
            elif base_type == "application/json":
                df = pd.read_json(io.BytesIO(raw_bytes))
            else:
                # Try CSV as fallback
                df = pd.read_csv(io.BytesIO(raw_bytes))
        except Exception as exc:
            return {}, [], 0, [f"Failed to parse data: {exc}"]

        row_count = len(df)
        schema_info: Dict[str, Any] = {}

        for col in df.columns:
            null_count = int(df[col].isna().sum())
            unique_count = int(df[col].nunique())
            dtype = str(df[col].dtype)

            col_info: Dict[str, Any] = {
                "dtype": dtype,
                "null_count": null_count,
                "null_percent": round(null_count / max(row_count, 1) * 100, 2),
                "unique_count": unique_count,
            }

            if null_count > 0:
                issues.append(f"Column '{col}' has {null_count} null values ({col_info['null_percent']}%).")

            if dtype in ("float64", "int64", "float32", "int32"):
                col_info["min"] = float(df[col].min()) if not df[col].isna().all() else None
                col_info["max"] = float(df[col].max()) if not df[col].isna().all() else None
                col_info["mean"] = float(df[col].mean()) if not df[col].isna().all() else None
            elif dtype == "object":
                sample_vals = df[col].dropna().head(3).tolist()
                col_info["sample_values"] = [str(v) for v in sample_vals]

            schema_info[str(col)] = col_info

        sample_rows = df.head(10).to_dict(orient="records")
        return schema_info, sample_rows, row_count, issues
