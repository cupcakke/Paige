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
5. Never silently invent missing values; mark them as NaN or 'MISSING'.
6. Clearly label derived values and assumptions.

Return valid JSON with this structure:
{
  "script": "...",
  "expected_outputs": ["report.html", "summary.csv"],
  "analysis_steps": ["..."],
  "assumptions": ["..."]
}"""


class DataAnalysisWorker(BaseWorker):
    capability_class = "data_analysis"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        storage_key_value = worker_input.inputs.get("storage_key")
        storage_key = (
            storage_key_value.strip()
            if isinstance(storage_key_value, str)
            else ""
        )
        content_type_value = worker_input.inputs.get(
            "content_type",
            "text/csv",
        )
        content_type = (
            content_type_value
            if isinstance(content_type_value, str) and content_type_value.strip()
            else "text/csv"
        )
        objective_value = worker_input.inputs.get(
            "analysis_objective",
            worker_input.objective,
        )
        analysis_objective = (
            objective_value
            if isinstance(objective_value, str)
            else str(objective_value)
        )
        output_formats = self._normalise_string_list(
            worker_input.inputs.get("output_formats"),
            ["markdown"],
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

        try:
            raw_bytes = await download_bytes(
                bucket=settings.MINIO_INPUTS_BUCKET,
                key=storage_key,
            )
        except Exception as exc:
            logger.exception(
                "Failed to download data for subtask %s",
                worker_input.subtask_id,
            )
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Failed to download data: {exc}",
                error_code="DOWNLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        if not raw_bytes:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="The downloaded data file is empty.",
                error_code="EMPTY_INPUT",
                error_message="The object identified by storage_key contains no data.",
                confidence_estimate=0.0,
            )

        schema_info, sample_rows, row_count, issues = self._infer_schema(
            raw_bytes,
            content_type,
        )

        parse_errors = [
            issue
            for issue in issues
            if issue.startswith("Failed to parse data:")
        ]
        if parse_errors:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="Failed to parse the downloaded data.",
                error_code="PARSE_FAILED",
                error_message="; ".join(parse_errors),
                output_data={
                    "schema_inferred": schema_info,
                    "row_count": row_count,
                    "issues": issues,
                },
                validation_notes=issues,
                confidence_estimate=0.0,
            )

        script_content, tokens = await self._llm_call(
            system_prompt=_ANALYSIS_SYSTEM_PROMPT,
            user_prompt=(
                f"Analysis objective: {analysis_objective}\n\n"
                f"Dataset schema:\n"
                f"{json.dumps(schema_info, default=str, indent=2)}\n\n"
                f"Sample rows (first 10):\n"
                f"{json.dumps(sample_rows, default=str, indent=2)}\n\n"
                f"Detected issues: {json.dumps(issues, default=str)}\n\n"
                f"Row count: {row_count}\n\n"
                f"Required output formats: "
                f"{json.dumps(output_formats, default=str)}"
            ),
            response_format={"type": "json_object"},
            temperature=0.1,
        )

        script_data = self._parse_script_response(script_content)
        analysis_script = self._optional_text(script_data.get("script"))

        if not analysis_script:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="The analysis model did not return a valid script.",
                error_code="INVALID_MODEL_RESPONSE",
                error_message=(
                    "The model response did not contain a non-empty script field."
                ),
                output_data={
                    "schema_inferred": schema_info,
                    "row_count": row_count,
                    "issues": issues,
                },
                validation_notes=[
                    "The model response was missing a valid analysis script."
                ],
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(tokens_total=tokens),
            )

        expected_outputs = self._normalise_string_list(
            script_data.get("expected_outputs"),
            [],
        )
        analysis_steps = self._normalise_string_list(
            script_data.get("analysis_steps"),
            [],
        )
        assumptions = self._normalise_string_list(
            script_data.get("assumptions"),
            [],
        )
        analysis_id = str(
            uuid.uuid5(
                uuid.NAMESPACE_URL,
                (
                    f"{worker_input.task_id}:"
                    f"{worker_input.subtask_id}:"
                    f"{storage_key}"
                ),
            )
        )

        script_key = artifact_key(
            str(worker_input.task_id),
            f"analysis_{worker_input.subtask_id}/analysis_script.py",
        )
        schema_key = artifact_key(
            str(worker_input.task_id),
            f"analysis_{worker_input.subtask_id}/schema_report.json",
        )

        schema_report = {
            "analysis_id": analysis_id,
            "schema": schema_info,
            "row_count": row_count,
            "issues": issues,
            "assumptions": assumptions,
            "analysis_steps": analysis_steps,
            "expected_outputs": expected_outputs,
        }
        schema_report_bytes = json.dumps(
            schema_report,
            default=str,
            indent=2,
            ensure_ascii=False,
        ).encode("utf-8")

        try:
            await upload_text(
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                key=script_key,
                text=analysis_script,
                content_type="text/x-python",
            )
            await upload_bytes(
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                key=schema_key,
                data=schema_report_bytes,
                content_type="application/json",
            )
        except Exception as exc:
            logger.exception(
                "Failed to upload analysis artifacts for subtask %s",
                worker_input.subtask_id,
            )
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Failed to upload analysis artifacts: {exc}",
                error_code="UPLOAD_FAILED",
                error_message=str(exc),
                output_data={
                    "analysis_id": analysis_id,
                    "schema_inferred": schema_info,
                    "row_count": row_count,
                    "issues": issues,
                    "expected_outputs": expected_outputs,
                    "analysis_steps": analysis_steps,
                    "assumptions": assumptions,
                },
                validation_notes=[
                    f"Rows: {row_count}",
                    f"Columns: {len(schema_info)}",
                    f"Data issues detected: {len(issues)}",
                ],
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(tokens_total=tokens),
            )

        output_keys = [script_key, schema_key]

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=(
                f"Data analysis complete. Schema inferred for "
                f"{len(schema_info)} columns, {row_count} rows. "
                f"Script and schema report generated."
            ),
            output_keys=output_keys,
            output_data={
                "analysis_id": analysis_id,
                "schema_inferred": schema_info,
                "row_count": row_count,
                "issues": issues,
                "expected_outputs": expected_outputs,
                "analysis_steps": analysis_steps,
                "assumptions": assumptions,
                "summary": (
                    f"Analysed {row_count} rows × "
                    f"{len(schema_info)} columns."
                ),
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
    def _optional_text(value: Any) -> Optional[str]:
        if not isinstance(value, str):
            return None
        stripped_value = value.strip()
        return stripped_value if stripped_value else None

    @staticmethod
    def _normalise_string_list(
        value: Any,
        default: List[str],
    ) -> List[str]:
        if value is None:
            return list(default)
        if isinstance(value, str):
            stripped_value = value.strip()
            return [stripped_value] if stripped_value else list(default)
        if not isinstance(value, (list, tuple, set)):
            return list(default)

        normalised_values: List[str] = []
        for item in value:
            if isinstance(item, str):
                stripped_item = item.strip()
                if stripped_item:
                    normalised_values.append(stripped_item)

        return normalised_values if normalised_values else list(default)

    @staticmethod
    def _parse_script_response(script_content: Any) -> Dict[str, Any]:
        if not isinstance(script_content, str):
            return {}

        stripped_content = script_content.strip()
        if not stripped_content:
            return {}

        try:
            parsed_content = json.loads(stripped_content)
        except json.JSONDecodeError:
            return {
                "script": stripped_content,
                "expected_outputs": [],
                "analysis_steps": [],
                "assumptions": [],
            }

        if not isinstance(parsed_content, dict):
            return {}

        return parsed_content

    @staticmethod
    def _safe_numeric_value(value: Any) -> Optional[float]:
        try:
            numeric_value = float(value)
        except (TypeError, ValueError, OverflowError):
            return None

        if numeric_value != numeric_value:
            return None
        if numeric_value in (float("inf"), float("-inf")):
            return None

        return numeric_value

    @staticmethod
    def _infer_schema(
        raw_bytes: bytes,
        content_type: str,
    ) -> tuple[Dict[str, Any], List[Any], int, List[str]]:
        import pandas as pd

        issues: List[str] = []
        base_type = content_type.split(";", 1)[0].strip().lower()

        try:
            if base_type in (
                "text/csv",
                "application/csv",
                "text/plain",
            ):
                df = pd.read_csv(io.BytesIO(raw_bytes))
            elif base_type in (
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                "application/vnd.ms-excel",
            ):
                df = pd.read_excel(io.BytesIO(raw_bytes))
            elif base_type in (
                "application/json",
                "text/json",
            ):
                df = pd.read_json(io.BytesIO(raw_bytes))
            elif base_type in (
                "application/x-ndjson",
                "application/jsonlines",
                "application/jsonl",
            ):
                df = pd.read_json(io.BytesIO(raw_bytes), lines=True)
            else:
                df = pd.read_csv(io.BytesIO(raw_bytes))
        except Exception as exc:
            return {}, [], 0, [f"Failed to parse data: {exc}"]

        if not isinstance(df, pd.DataFrame):
            return {}, [], 0, [
                "Failed to parse data: Parsed content is not tabular."
            ]

        row_count = int(len(df))
        schema_info: Dict[str, Any] = {}

        if row_count == 0:
            issues.append("The dataset contains no rows.")

        if len(df.columns) == 0:
            issues.append("The dataset contains no columns.")

        for column in df.columns:
            series = df[column]
            column_name = str(column)
            null_count = int(series.isna().sum())
            unique_count = int(series.nunique(dropna=True))
            dtype = str(series.dtype)
            null_percent = round(
                null_count / max(row_count, 1) * 100,
                2,
            )

            column_info: Dict[str, Any] = {
                "dtype": dtype,
                "null_count": null_count,
                "null_percent": null_percent,
                "unique_count": unique_count,
            }

            if null_count > 0:
                issues.append(
                    f"Column '{column_name}' has {null_count} null values "
                    f"({null_percent}%)."
                )

            if row_count > 0 and unique_count == 1:
                issues.append(
                    f"Column '{column_name}' contains only one unique "
                    f"non-null value."
                )

            if row_count > 0 and unique_count == row_count:
                column_info["is_unique"] = True

            if pd.api.types.is_numeric_dtype(series.dtype):
                non_null_series = series.dropna()
                if not non_null_series.empty:
                    minimum = DataAnalysisWorker._safe_numeric_value(
                        non_null_series.min()
                    )
                    maximum = DataAnalysisWorker._safe_numeric_value(
                        non_null_series.max()
                    )
                    mean = DataAnalysisWorker._safe_numeric_value(
                        non_null_series.mean()
                    )
                    column_info["min"] = minimum
                    column_info["max"] = maximum
                    column_info["mean"] = mean
                    if minimum is None or maximum is None or mean is None:
                        issues.append(
                            f"Column '{column_name}' contains non-finite "
                            f"or unsupported numeric values."
                        )
                else:
                    column_info["min"] = None
                    column_info["max"] = None
                    column_info["mean"] = None
            elif pd.api.types.is_datetime64_any_dtype(series.dtype):
                non_null_series = series.dropna()
                column_info["min"] = (
                    str(non_null_series.min())
                    if not non_null_series.empty
                    else None
                )
                column_info["max"] = (
                    str(non_null_series.max())
                    if not non_null_series.empty
                    else None
                )
            else:
                sample_values = series.dropna().head(3).tolist()
                column_info["sample_values"] = [
                    str(value) for value in sample_values
                ]

            schema_info[column_name] = column_info

        sample_rows = df.head(10).to_dict(orient="records")
        return schema_info, sample_rows, row_count, issues