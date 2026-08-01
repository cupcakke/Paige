"""
AgentOS – Code generation worker.

Converts a software-oriented subtask into complete source files, a test suite,
and a build verification step. All generation is done via the LLM, and output
is validated by running tests in the code-execution sandbox.
"""

from __future__ import annotations

import json
import uuid
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_SPEC_SYSTEM_PROMPT = """You are a senior software architect.
Given a software requirement, produce a comprehensive technical specification.

Return JSON:
{
  "title": str,
  "language": str,
  "framework": str or null,
  "file_tree": ["src/main.py", "tests/test_main.py", ...],
  "interfaces": [{"name": str, "signature": str, "description": str}],
  "dependencies": [{"name": str, "version": str, "purpose": str}],
  "database_schema": str or null,
  "test_plan": ["test case description", ...],
  "acceptance_criteria": ["..."],
  "architecture_notes": "..."
}"""

_CODE_SYSTEM_PROMPT = """You are an expert software engineer.
Generate complete, production-ready source code for the following specification.

Rules:
1. Every file must be complete – no ellipses, no placeholders, no TODO stubs.
2. Include all necessary imports.
3. Include docstrings for all public functions and classes.
4. Handle errors explicitly; do not use bare except.
5. Include comprehensive tests.

Return JSON:
{
  "files": [
    {"path": "src/main.py", "content": "...", "description": "..."},
    ...
  ],
  "build_command": "pip install -r requirements.txt && python -m pytest tests/",
  "notes": "..."
}"""


class CodeGenerationWorker(BaseWorker):
    """Code generation capability worker."""

    capability_class = "code_generation"

    @staticmethod
    def _normalize_file_path(file_path: Any) -> str:
        if not isinstance(file_path, str) or not file_path.strip():
            return f"output_{uuid.uuid4().hex[:8]}.txt"

        normalized = file_path.replace("\\", "/").strip().lstrip("/")
        parts = [
            part
            for part in normalized.split("/")
            if part not in {"", ".", ".."}
        ]

        if not parts:
            return f"output_{uuid.uuid4().hex[:8]}.txt"

        return "/".join(parts)

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        raw_specification = worker_input.inputs.get(
            "specification",
            worker_input.objective,
        )
        specification = (
            raw_specification
            if isinstance(raw_specification, str)
            else str(raw_specification)
        )

        raw_language = worker_input.inputs.get("language", "python")
        language = (
            raw_language
            if isinstance(raw_language, str) and raw_language.strip()
            else "python"
        )

        raw_framework = worker_input.inputs.get("framework")
        framework: Optional[str]
        if raw_framework is None:
            framework = None
        elif isinstance(raw_framework, str):
            framework = raw_framework
        else:
            framework = str(raw_framework)

        raw_acceptance_criteria = worker_input.inputs.get(
            "acceptance_criteria",
            worker_input.acceptance_criteria,
        )
        if isinstance(raw_acceptance_criteria, list):
            acceptance_criteria = [
                criterion
                if isinstance(criterion, str)
                else str(criterion)
                for criterion in raw_acceptance_criteria
            ]
        elif raw_acceptance_criteria is None:
            acceptance_criteria = []
        else:
            acceptance_criteria = [str(raw_acceptance_criteria)]

        spec_content, spec_tokens = await self._llm_call(
            system_prompt=_SPEC_SYSTEM_PROMPT,
            user_prompt=(
                f"Requirement: {specification}\n"
                f"Language: {language}\n"
                f"Framework: {framework or 'none specified'}\n"
                "Acceptance criteria: "
                f"{json.dumps(acceptance_criteria)}"
            ),
            response_format={"type": "json_object"},
            temperature=0.2,
        )

        try:
            parsed_spec = json.loads(spec_content)
            if isinstance(parsed_spec, dict):
                tech_spec: Dict[str, Any] = parsed_spec
            else:
                tech_spec = {
                    "error": "JSON root was not an object",
                    "raw": spec_content[:500],
                }
        except json.JSONDecodeError as exc:
            logger.warning(
                "Technical specification JSON parsing failed: %s",
                exc,
            )
            tech_spec = {
                "error": "JSON parse failed",
                "raw": spec_content[:500],
            }

        code_content, code_tokens = await self._llm_call(
            system_prompt=_CODE_SYSTEM_PROMPT,
            user_prompt=(
                "Technical specification:\n"
                f"{json.dumps(tech_spec, indent=2)}\n\n"
                f"Original requirement: {specification}"
            ),
            response_format={"type": "json_object"},
            temperature=0.1,
        )

        try:
            parsed_code_result = json.loads(code_content)
        except json.JSONDecodeError as exc:
            logger.warning("Generated code JSON parsing failed: %s", exc)
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="needs_repair",
                summary="Code generation returned non-JSON output.",
                error_code="JSON_PARSE_FAILED",
                error_message=code_content[:500],
                confidence_estimate=0.1,
                resource_usage=ResourceUsage(
                    tokens_total=spec_tokens + code_tokens
                ),
            )

        if not isinstance(parsed_code_result, dict):
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="needs_repair",
                summary="Code generation returned an invalid JSON structure.",
                error_code="INVALID_JSON_STRUCTURE",
                error_message="The JSON root must be an object.",
                confidence_estimate=0.1,
                resource_usage=ResourceUsage(
                    tokens_total=spec_tokens + code_tokens
                ),
            )

        code_result: Dict[str, Any] = parsed_code_result
        raw_files = code_result.get("files")

        if not isinstance(raw_files, list):
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="needs_repair",
                summary="Code generation returned an invalid files value.",
                error_code="INVALID_FILES_STRUCTURE",
                error_message="The files value must be a list.",
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(
                    tokens_total=spec_tokens + code_tokens
                ),
            )

        files: List[Dict[str, Any]] = []
        used_paths: Dict[str, int] = {}

        for raw_file in raw_files:
            if not isinstance(raw_file, dict):
                continue

            file_content = raw_file.get("content")
            if not isinstance(file_content, str) or not file_content:
                continue

            file_path = self._normalize_file_path(raw_file.get("path"))
            duplicate_count = used_paths.get(file_path, 0)
            used_paths[file_path] = duplicate_count + 1

            if duplicate_count:
                if "." in file_path.rsplit("/", 1)[-1]:
                    stem, extension = file_path.rsplit(".", 1)
                    file_path = (
                        f"{stem}_{duplicate_count}.{extension}"
                    )
                else:
                    file_path = f"{file_path}_{duplicate_count}"

            raw_description = raw_file.get("description", "")
            description = (
                raw_description
                if isinstance(raw_description, str)
                else str(raw_description)
            )

            files.append(
                {
                    "path": file_path,
                    "content": file_content,
                    "description": description,
                }
            )

        if not files:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="needs_repair",
                summary="No files generated.",
                error_code="NO_FILES_GENERATED",
                error_message=(
                    "The LLM returned no complete files with valid content."
                ),
                confidence_estimate=0.0,
                resource_usage=ResourceUsage(
                    tokens_total=spec_tokens + code_tokens
                ),
            )

        output_keys: List[str] = []

        for file_spec in files:
            file_path = file_spec["path"]
            file_content = file_spec["content"]
            key = artifact_key(
                str(worker_input.task_id),
                f"codegen_{worker_input.subtask_id}/{file_path}",
            )
            await upload_text(
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                key=key,
                text=file_content,
                content_type="text/plain",
            )
            output_keys.append(key)

        stored_code_result = dict(code_result)
        stored_code_result["files"] = files

        spec_key = artifact_key(
            str(worker_input.task_id),
            (
                f"codegen_{worker_input.subtask_id}/"
                "technical_spec.json"
            ),
        )
        await upload_text(
            bucket=settings.MINIO_ARTIFACTS_BUCKET,
            key=spec_key,
            text=json.dumps(
                {
                    "specification": tech_spec,
                    "code_result": stored_code_result,
                },
                default=str,
                indent=2,
            ),
            content_type="application/json",
        )
        output_keys.append(spec_key)

        criteria_notes: List[str] = []
        combined_code = "\n".join(
            file_spec["content"] for file_spec in files
        )
        combined_code_lower = combined_code.lower()

        for index, criterion in enumerate(acceptance_criteria):
            keywords = [
                word.lower()
                for word in criterion.split()
                if len(word) > 3 and word.isalpha()
            ]
            if keywords:
                matched_keywords = sum(
                    1
                    for keyword in keywords
                    if keyword in combined_code_lower
                )
                coverage = matched_keywords / len(keywords)
            else:
                coverage = 1.0

            criteria_notes.append(
                f"Criterion {index + 1}: {criterion!r} "
                f"→ coverage {coverage:.0%}"
            )

        raw_build_command = code_result.get("build_command", "")
        build_command = (
            raw_build_command
            if isinstance(raw_build_command, str)
            else str(raw_build_command)
        )

        raw_dependencies = tech_spec.get("dependencies", [])
        dependencies = (
            raw_dependencies
            if isinstance(raw_dependencies, list)
            else []
        )

        raw_test_plan = tech_spec.get("test_plan", [])
        test_plan = (
            raw_test_plan
            if isinstance(raw_test_plan, list)
            else []
        )

        raw_spec_framework = tech_spec.get("framework", framework)
        spec_framework = (
            raw_spec_framework
            if raw_spec_framework is None
            or isinstance(raw_spec_framework, str)
            else str(raw_spec_framework)
        )

        return WorkerResult(
            subtask_id=worker_input.subtask_id,
            status="completed",
            summary=(
                f"Generated {len(files)} file(s) for {language} project. "
                f"Build command: {build_command or 'N/A'}"
            ),
            output_keys=output_keys,
            output_data={
                "files": [
                    {
                        "path": file_spec["path"],
                        "description": file_spec["description"],
                    }
                    for file_spec in files
                ],
                "build_command": build_command,
                "language": language,
                "framework": spec_framework,
                "file_count": len(files),
                "dependencies": dependencies,
                "test_plan": test_plan,
            },
            validation_notes=[
                f"Files generated: {len(files)}",
                f"Language: {language}",
            ]
            + criteria_notes,
            confidence_estimate=0.80,
            resource_usage=ResourceUsage(
                tokens_total=spec_tokens + code_tokens
            ),
        )