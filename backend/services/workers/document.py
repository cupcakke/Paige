from __future__ import annotations

import hashlib
import io
import json
import math
import os
from typing import Any, Dict, List, Optional, Tuple

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)


class DocumentExtractionWorker(BaseWorker):
    capability_class = "document_extraction"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        storage_key_value = worker_input.inputs.get("storage_key", "")
        content_type_value = worker_input.inputs.get(
            "content_type", "application/octet-stream"
        )
        extract_tables_value = worker_input.inputs.get("extract_tables", True)

        storage_key = str(storage_key_value).strip() if storage_key_value else ""
        content_type = (
            str(content_type_value).strip()
            if content_type_value
            else "application/octet-stream"
        )
        extract_tables = self._coerce_bool(extract_tables_value, default=True)

        if not storage_key:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No storage_key provided.",
                error_code="MISSING_INPUT",
                error_message="inputs.storage_key is required.",
                confidence_estimate=0.0,
            )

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
            logger.exception("Failed to download input document")
            self._record_tool_call(
                tool_name="download_artifact",
                input_summary=f"key={storage_key}",
                output_summary=f"error={exc}",
                success=False,
            )
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="Failed to download the input file.",
                error_code="DOWNLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        if not isinstance(raw_bytes, bytes):
            try:
                raw_bytes = bytes(raw_bytes)
            except Exception as exc:
                logger.exception("Downloaded document content is not binary")
                return WorkerResult(
                    subtask_id=worker_input.subtask_id,
                    status="failed",
                    summary="Downloaded input file contained invalid binary data.",
                    error_code="INVALID_DOWNLOAD",
                    error_message=str(exc),
                    confidence_estimate=0.0,
                )

        self._record_tool_call(
            tool_name="download_artifact",
            input_summary=f"key={storage_key}",
            output_summary=f"size={len(raw_bytes)} bytes",
            success=True,
        )

        if not raw_bytes:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="The downloaded input file is empty.",
                error_code="EMPTY_INPUT",
                error_message="The downloaded file contains zero bytes.",
                confidence_estimate=0.0,
            )

        try:
            text, tables, metadata, page_count = await self._extract(
                raw_bytes,
                content_type,
                extract_tables,
            )
        except Exception as exc:
            logger.exception("Document extraction failed")
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="Document extraction failed.",
                error_code="EXTRACTION_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
            )

        metadata = dict(metadata)
        metadata["source_filename"] = os.path.basename(storage_key)
        metadata["source_size_bytes"] = len(raw_bytes)
        metadata["source_sha256"] = hashlib.sha256(raw_bytes).hexdigest()
        metadata["content_type"] = content_type

        tokens = 0
        summary_data: Dict[str, Any]

        try:
            summary_content, token_count = await self._llm_call(
                system_prompt=(
                    "You are a document analysis assistant. "
                    "Given extracted document text, produce a concise structured "
                    "summary. Return a JSON object with the exact fields "
                    "\"summary\", \"key_sections\", \"document_type\", and "
                    "\"confidence\". The summary and document_type fields must be "
                    "strings, key_sections must be an array of strings, and "
                    "confidence must be a number between 0 and 1."
                ),
                user_prompt=(
                    f"Document text (first 4000 characters):\n{text[:4000]}\n\n"
                    f"Objective: {worker_input.objective}"
                ),
                response_format={"type": "json_object"},
            )
            tokens = self._coerce_nonnegative_int(token_count)
            summary_data = self._parse_summary(summary_content)
        except Exception:
            logger.exception("LLM-assisted document analysis failed")
            summary_data = self._fallback_summary(text)

        payload = {
            "text": text,
            "tables": tables,
            "metadata": metadata,
            "page_count": page_count,
            "summary": summary_data,
            "source_key": storage_key,
            "char_count": len(text),
        }
        safe_payload = self._make_json_safe(payload)

        out_key = artifact_key(
            str(worker_input.task_id),
            f"extracted_{worker_input.subtask_id}.json",
        )

        try:
            serialized_payload = json.dumps(
                safe_payload,
                ensure_ascii=False,
                indent=2,
                allow_nan=False,
            )
            await upload_text(
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                key=out_key,
                text=serialized_payload,
                content_type="application/json",
            )
        except Exception as exc:
            logger.exception("Failed to upload extracted document artifact")
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="Extraction completed, but the output artifact could not be stored.",
                error_code="UPLOAD_FAILED",
                error_message=str(exc),
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(tokens_total=tokens),
            )

        safe_tables = safe_payload.get("tables", [])
        safe_metadata = safe_payload.get("metadata", {})
        key_sections = summary_data.get("key_sections", [])

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=str(summary_data.get("summary", ""))[:500],
            output_keys=[out_key],
            output_data={
                "text": text[:2000],
                "page_count": page_count,
                "tables": safe_tables[:5] if isinstance(safe_tables, list) else [],
                "metadata": safe_metadata if isinstance(safe_metadata, dict) else {},
                "document_type": str(
                    summary_data.get("document_type", "unknown")
                ),
                "key_sections": key_sections
                if isinstance(key_sections, list)
                else [],
            },
            validation_notes=[
                f"Extracted {len(text)} characters",
                f"Pages: {page_count}",
                f"Tables found: {len(tables)}",
            ],
            confidence_estimate=self._coerce_confidence(
                summary_data.get("confidence"),
                default=0.7,
            ),
            resource_usage=ResourceUsage(tokens_total=tokens),
        )

    async def _extract(
        self,
        raw_bytes: bytes,
        content_type: str,
        extract_tables: bool,
    ) -> Tuple[str, List[Any], Dict[str, Any], int]:
        base_type = content_type.split(";", 1)[0].strip().lower()
        detected_type = self._detect_content_type(raw_bytes, base_type)

        if detected_type == "application/pdf":
            return self._extract_pdf(raw_bytes, extract_tables)

        if detected_type == (
            "application/vnd.openxmlformats-officedocument."
            "wordprocessingml.document"
        ):
            text, tables, metadata = self._extract_docx(
                raw_bytes,
                extract_tables,
            )
            return text, tables, metadata, 1

        if detected_type in (
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "application/vnd.ms-excel",
        ):
            text, tables, metadata = self._extract_excel(
                raw_bytes,
                extract_tables,
            )
            return text, tables, metadata, 1

        if detected_type == "application/msword":
            raise ValueError(
                "Legacy Microsoft Word .doc files are not supported by the "
                "DOCX extraction backend."
            )

        if detected_type == "text/csv":
            text, tables = self._extract_csv(raw_bytes, extract_tables)
            return text, tables, {}, 1

        if detected_type in ("text/plain", "text/markdown"):
            text = self._decode_text(raw_bytes)
            return text, [], {}, 1

        if detected_type in (
            "application/octet-stream",
            "",
        ):
            if b"\x00" in raw_bytes:
                raise ValueError(
                    "Unsupported binary document format with no recognized MIME type."
                )
            text = self._decode_text(raw_bytes)
            return text, [], {}, 1

        if detected_type.startswith("text/"):
            text = self._decode_text(raw_bytes)
            return text, [], {}, 1

        raise ValueError(f"Unsupported document content type: {detected_type}")

    @staticmethod
    def _extract_pdf(
        raw_bytes: bytes,
        extract_tables: bool,
    ) -> Tuple[str, List[Any], Dict[str, Any], int]:
        import PyPDF2

        reader = PyPDF2.PdfReader(io.BytesIO(raw_bytes))

        if reader.is_encrypted:
            decryption_result = reader.decrypt("")
            if not decryption_result:
                raise ValueError("The PDF is encrypted and cannot be opened.")

        page_count = len(reader.pages)
        text_parts: List[str] = []

        for page_number, page in enumerate(reader.pages, start=1):
            try:
                page_text = page.extract_text() or ""
            except Exception as exc:
                raise ValueError(
                    f"Failed to extract text from PDF page {page_number}: {exc}"
                ) from exc
            text_parts.append(page_text)

        metadata: Dict[str, Any] = {}
        if reader.metadata:
            metadata = {
                str(key): str(value)
                for key, value in reader.metadata.items()
                if value is not None
            }

        tables: List[Any] = []
        if extract_tables:
            try:
                import pdfplumber
            except ImportError:
                logger.warning(
                    "PDF table extraction was requested, but pdfplumber is unavailable"
                )
            else:
                with pdfplumber.open(io.BytesIO(raw_bytes)) as pdf:
                    for page_number, page in enumerate(pdf.pages, start=1):
                        page_tables = page.extract_tables() or []
                        for table_number, table in enumerate(
                            page_tables,
                            start=1,
                        ):
                            normalized_rows = [
                                [
                                    "" if cell is None else str(cell)
                                    for cell in row
                                ]
                                for row in table
                                if row is not None
                            ]
                            tables.append(
                                {
                                    "page": page_number,
                                    "table_number": table_number,
                                    "rows": normalized_rows,
                                }
                            )

        return "\n".join(text_parts), tables, metadata, page_count

    @staticmethod
    def _extract_docx(
        raw_bytes: bytes,
        extract_tables: bool,
    ) -> Tuple[str, List[Any], Dict[str, Any]]:
        import docx

        try:
            document = docx.Document(io.BytesIO(raw_bytes))
        except Exception as exc:
            raise ValueError(f"Invalid or unreadable DOCX document: {exc}") from exc

        paragraphs = [
            paragraph.text
            for paragraph in document.paragraphs
            if paragraph.text.strip()
        ]
        text_parts = list(paragraphs)
        tables: List[Any] = []

        if extract_tables:
            for table_number, table in enumerate(document.tables, start=1):
                rows = [
                    [cell.text for cell in row.cells]
                    for row in table.rows
                ]
                tables.append(
                    {
                        "table_number": table_number,
                        "rows": rows,
                        "row_count": len(rows),
                        "column_count": max(
                            (len(row) for row in rows),
                            default=0,
                        ),
                    }
                )
                if rows:
                    table_text = "\n".join(
                        "\t".join(cell for cell in row)
                        for row in rows
                    )
                    text_parts.append(
                        f"Table {table_number}\n{table_text}"
                    )

        core_properties = document.core_properties
        metadata = {
            "paragraph_count": len(paragraphs),
            "table_count": len(document.tables),
            "core_properties": {
                "title": core_properties.title or "",
                "author": core_properties.author or "",
                "subject": core_properties.subject or "",
                "keywords": core_properties.keywords or "",
                "category": core_properties.category or "",
                "comments": core_properties.comments or "",
                "created": core_properties.created,
                "modified": core_properties.modified,
                "last_modified_by": core_properties.last_modified_by or "",
                "revision": core_properties.revision,
            },
        }

        return "\n\n".join(text_parts), tables, metadata

    @staticmethod
    def _extract_excel(
        raw_bytes: bytes,
        extract_tables: bool,
    ) -> Tuple[str, List[Any], Dict[str, Any]]:
        import pandas as pd

        try:
            workbook = pd.read_excel(
                io.BytesIO(raw_bytes),
                sheet_name=None,
            )
        except Exception as exc:
            raise ValueError(
                f"Invalid, unsupported, or unreadable spreadsheet: {exc}"
            ) from exc

        text_parts: List[str] = []
        tables: List[Any] = []

        for sheet_name, dataframe in workbook.items():
            sheet_label = str(sheet_name)
            text_parts.append(
                f"Sheet: {sheet_label}\n"
                f"{dataframe.to_string(index=False)}"
            )

            if extract_tables:
                columns = [str(column) for column in dataframe.columns]
                preview_frame = dataframe.head(5).copy()
                preview_frame.columns = columns
                preview = preview_frame.to_dict(orient="records")
                tables.append(
                    {
                        "sheet_name": sheet_label,
                        "rows": int(len(dataframe)),
                        "cols": int(len(dataframe.columns)),
                        "columns": columns,
                        "preview": preview,
                    }
                )

        metadata = {
            "sheet_count": len(workbook),
            "sheet_names": [str(name) for name in workbook.keys()],
        }

        return "\n\n".join(text_parts), tables, metadata

    @staticmethod
    def _extract_csv(
        raw_bytes: bytes,
        extract_tables: bool,
    ) -> Tuple[str, List[Any]]:
        import pandas as pd

        try:
            dataframe = pd.read_csv(
                io.BytesIO(raw_bytes),
                encoding="utf-8-sig",
            )
        except UnicodeDecodeError:
            try:
                dataframe = pd.read_csv(
                    io.BytesIO(raw_bytes),
                    encoding="latin-1",
                )
            except Exception as exc:
                raise ValueError(f"Invalid or unreadable CSV document: {exc}") from exc
        except Exception as exc:
            raise ValueError(f"Invalid or unreadable CSV document: {exc}") from exc

        text = dataframe.to_string(index=False)
        tables: List[Any] = []

        if extract_tables:
            columns = [str(column) for column in dataframe.columns]
            preview_frame = dataframe.head(10).copy()
            preview_frame.columns = columns
            tables.append(
                {
                    "rows": int(len(dataframe)),
                    "cols": int(len(dataframe.columns)),
                    "columns": columns,
                    "preview": preview_frame.to_dict(orient="records"),
                }
            )

        return text, tables

    @staticmethod
    def _decode_text(raw_bytes: bytes) -> str:
        for encoding in ("utf-8-sig", "utf-16", "utf-32"):
            try:
                return raw_bytes.decode(encoding)
            except UnicodeDecodeError:
                continue
        return raw_bytes.decode("utf-8", errors="replace")

    @staticmethod
    def _detect_content_type(raw_bytes: bytes, supplied_type: str) -> str:
        if supplied_type not in ("", "application/octet-stream"):
            return supplied_type

        if raw_bytes.startswith(b"%PDF-"):
            return "application/pdf"

        if raw_bytes.startswith(b"PK\x03\x04"):
            import zipfile

            try:
                with zipfile.ZipFile(io.BytesIO(raw_bytes)) as archive:
                    names = set(archive.namelist())
                    if "word/document.xml" in names:
                        return (
                            "application/vnd.openxmlformats-officedocument."
                            "wordprocessingml.document"
                        )
                    if "xl/workbook.xml" in names:
                        return (
                            "application/vnd.openxmlformats-officedocument."
                            "spreadsheetml.sheet"
                        )
            except zipfile.BadZipFile:
                pass

        sample = raw_bytes[:8192]
        if b"\x00" not in sample:
            decoded_sample = sample.decode("utf-8", errors="ignore")
            first_line = decoded_sample.splitlines()[0] if decoded_sample else ""
            if "," in first_line:
                return "text/csv"
            return "text/plain"

        return supplied_type or "application/octet-stream"

    @staticmethod
    def _parse_summary(summary_content: Any) -> Dict[str, Any]:
        if isinstance(summary_content, bytes):
            content = summary_content.decode("utf-8", errors="replace")
        else:
            content = str(summary_content or "")

        try:
            parsed = json.loads(content)
        except (json.JSONDecodeError, TypeError, ValueError):
            return {
                "summary": content[:500],
                "key_sections": [],
                "document_type": "unknown",
                "confidence": 0.5,
            }

        if not isinstance(parsed, dict):
            return {
                "summary": content[:500],
                "key_sections": [],
                "document_type": "unknown",
                "confidence": 0.5,
            }

        summary = parsed.get("summary", "")
        document_type = parsed.get("document_type", "unknown")
        key_sections_value = parsed.get("key_sections", [])

        if isinstance(key_sections_value, list):
            key_sections = [
                str(section)
                for section in key_sections_value
                if section is not None and str(section).strip()
            ]
        elif key_sections_value:
            key_sections = [str(key_sections_value)]
        else:
            key_sections = []

        return {
            "summary": str(summary or "")[:5000],
            "key_sections": key_sections,
            "document_type": str(document_type or "unknown"),
            "confidence": DocumentExtractionWorker._coerce_confidence(
                parsed.get("confidence"),
                default=0.5,
            ),
        }

    @staticmethod
    def _fallback_summary(text: str) -> Dict[str, Any]:
        normalized_text = " ".join(text.split())
        if normalized_text:
            summary = normalized_text[:500]
        else:
            summary = "The document contained no extractable text."

        return {
            "summary": summary,
            "key_sections": [],
            "document_type": "unknown",
            "confidence": 0.3,
        }

    @staticmethod
    def _coerce_confidence(value: Any, default: float) -> float:
        try:
            confidence = float(value)
        except (TypeError, ValueError, OverflowError):
            confidence = default

        if not math.isfinite(confidence):
            confidence = default

        return max(0.0, min(1.0, confidence))

    @staticmethod
    def _coerce_nonnegative_int(value: Any) -> int:
        try:
            result = int(value)
        except (TypeError, ValueError, OverflowError):
            return 0
        return max(0, result)

    @staticmethod
    def _coerce_bool(value: Any, default: bool) -> bool:
        if isinstance(value, bool):
            return value

        if isinstance(value, str):
            normalized = value.strip().lower()
            if normalized in {"true", "1", "yes", "on"}:
                return True
            if normalized in {"false", "0", "no", "off", ""}:
                return False
            return default

        if value is None:
            return default

        return bool(value)

    @staticmethod
    def _make_json_safe(value: Any) -> Any:
        if value is None or isinstance(value, (str, bool, int)):
            return value

        if isinstance(value, float):
            return value if math.isfinite(value) else None

        if isinstance(value, dict):
            return {
                str(key): DocumentExtractionWorker._make_json_safe(item)
                for key, item in value.items()
            }

        if isinstance(value, (list, tuple, set)):
            return [
                DocumentExtractionWorker._make_json_safe(item)
                for item in value
            ]

        item_method: Optional[Any] = getattr(value, "item", None)
        if callable(item_method):
            try:
                return DocumentExtractionWorker._make_json_safe(item_method())
            except (TypeError, ValueError, OverflowError):
                pass

        isoformat_method: Optional[Any] = getattr(value, "isoformat", None)
        if callable(isoformat_method):
            try:
                return isoformat_method()
            except (TypeError, ValueError, OverflowError):
                pass

        try:
            if value != value:
                return None
        except Exception:
            pass

        return str(value)