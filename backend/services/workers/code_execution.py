"""
AgentOS – Code execution worker.

Executes code in an ephemeral isolated subprocess with resource limits,
captures stdout/stderr/exit code, and produces a validated completion manifest.

NOTE: For full production isolation use microVMs or gVisor; this implementation
uses subprocess with strict resource limits via the resource module, suitable for
controlled environments where Docker or gVisor is not available.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import resource
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

from core.config import settings
from core.logging_config import get_logger
from core.storage import artifact_key, download_bytes, upload_bytes, upload_text
from schemas.worker import ResourceUsage, WorkerInput, WorkerResult
from services.workers.base import BaseWorker

logger = get_logger(__name__)

_SUPPORTED_LANGUAGES = {"python", "javascript", "bash", "r"}

_INTERPRETERS = {
    "python": sys.executable,
    "javascript": "node",
    "bash": "bash",
    "r": "Rscript",
}

_FILE_EXTENSIONS = {
    "python": ".py",
    "javascript": ".js",
    "bash": ".sh",
    "r": ".R",
}

# Secret-like patterns to scan for in generated output
_SECRET_PATTERNS = [
    "password",
    "passwd",
    "secret",
    "api_key",
    "apikey",
    "token",
    "private_key",
    "access_key",
    "aws_secret",
    "authorization: bearer",
    "authorization: basic",
]


class CodeExecutionWorker(BaseWorker):
    """Secure code execution capability worker."""

    capability_class = "code_execution"

    async def _run(self, worker_input: WorkerInput) -> WorkerResult:
        code: str = worker_input.inputs.get("code", "")
        language: str = worker_input.inputs.get("language", "python").lower()
        input_file_keys: List[str] = worker_input.inputs.get("input_files", [])
        timeout_seconds: int = min(
            int(worker_input.inputs.get("timeout_seconds", settings.SANDBOX_WALL_CLOCK_TIMEOUT_SECONDS)),
            settings.SANDBOX_WALL_CLOCK_TIMEOUT_SECONDS,
        )
        memory_limit_mb: int = min(
            int(worker_input.inputs.get("memory_limit_mb", settings.SANDBOX_MEMORY_LIMIT_MB)),
            settings.SANDBOX_MEMORY_LIMIT_MB,
        )

        if not code:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary="No code provided.",
                error_code="MISSING_CODE",
                error_message="inputs.code is required.",
                confidence_estimate=0.0,
            )

        if language not in _SUPPORTED_LANGUAGES:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"Unsupported language: {language!r}",
                error_code="UNSUPPORTED_LANGUAGE",
                error_message=f"Supported: {sorted(_SUPPORTED_LANGUAGES)}",
                confidence_estimate=0.0,
            )

        interpreter = _INTERPRETERS.get(language)
        if not interpreter:
            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="failed",
                summary=f"No interpreter found for {language!r}",
                error_code="NO_INTERPRETER",
                error_message=f"Interpreter not configured for {language}.",
                confidence_estimate=0.0,
            )

        # ── Create ephemeral workspace ────────────────────────────────────────
        workdir = Path(tempfile.mkdtemp(
            prefix=f"agentos_{worker_input.subtask_id}_",
            dir=settings.SANDBOX_WORKDIR,
        ))
        output_dir = workdir / "output"
        output_dir.mkdir(parents=True, exist_ok=True)

        start_time = time.monotonic()
        try:
            # Download input files into workspace
            for key in input_file_keys:
                try:
                    file_data = await download_bytes(
                        bucket=settings.MINIO_INPUTS_BUCKET, key=key
                    )
                    dest_path = workdir / Path(key).name
                    dest_path.write_bytes(file_data)
                    self._record_tool_call(
                        tool_name="download_input",
                        input_summary=f"key={key}",
                        output_summary=f"size={len(file_data)}",
                        success=True,
                    )
                except Exception as exc:
                    self._record_tool_call(
                        tool_name="download_input",
                        input_summary=f"key={key}",
                        success=False,
                        error=str(exc),
                    )

            # Write code to file
            code_file = workdir / f"main{_FILE_EXTENSIONS[language]}"
            code_file.write_text(code, encoding="utf-8")

            # ── Execute with resource limits ──────────────────────────────────
            exit_code, stdout, stderr = await self._execute_sandboxed(
                interpreter=interpreter,
                code_file=str(code_file),
                workdir=str(workdir),
                output_dir=str(output_dir),
                timeout_seconds=timeout_seconds,
                memory_limit_mb=memory_limit_mb,
            )

            elapsed = time.monotonic() - start_time

            self._record_tool_call(
                tool_name="code_execution",
                input_summary=f"lang={language} lines={code.count(chr(10))+1}",
                output_summary=f"exit={exit_code} stdout_len={len(stdout)} stderr_len={len(stderr)}",
                elapsed_ms=int(elapsed * 1000),
                success=exit_code == 0,
            )

            # ── Collect output files ──────────────────────────────────────────
            output_file_keys: List[str] = []
            generated_files = list(output_dir.iterdir()) if output_dir.exists() else []

            for out_file in generated_files:
                if not out_file.is_file():
                    continue
                file_bytes = out_file.read_bytes()

                # Safety scan for secrets in text files
                is_text = out_file.suffix in {".txt", ".py", ".js", ".md", ".json", ".csv", ".html"}
                if is_text:
                    self._scan_for_secrets(file_bytes.decode("utf-8", errors="replace"), out_file.name)

                out_key = artifact_key(
                    str(worker_input.task_id),
                    f"exec_output_{worker_input.subtask_id}/{out_file.name}",
                )
                sha256 = hashlib.sha256(file_bytes).hexdigest()
                await upload_bytes(
                    bucket=settings.MINIO_ARTIFACTS_BUCKET,
                    key=out_key,
                    data=file_bytes,
                    event_metadata={"subtask_id": str(worker_input.subtask_id), "sha256": sha256},
                )
                output_file_keys.append(out_key)

            # ── Build completion manifest ─────────────────────────────────────
            completion_manifest = {
                "status": "success" if exit_code == 0 else "failure",
                "exit_code": exit_code,
                "elapsed_seconds": round(elapsed, 3),
                "generated_files": [f.name for f in generated_files if f.is_file()],
                "output_file_keys": output_file_keys,
                "language": language,
                "code_hash": hashlib.sha256(code.encode()).hexdigest(),
            }

            manifest_key = artifact_key(
                str(worker_input.task_id),
                f"exec_manifest_{worker_input.subtask_id}.json",
            )
            await upload_text(
                bucket=settings.MINIO_ARTIFACTS_BUCKET,
                key=manifest_key,
                text=json.dumps(completion_manifest, default=str, indent=2),
                content_type="application/json",
            )
            output_file_keys.append(manifest_key)

            if exit_code != 0:
                return WorkerResult(
                    subtask_id=worker_input.subtask_id,
                    status="needs_repair",
                    summary=f"Code exited with code {exit_code}.",
                    output_keys=output_file_keys,
                    output_data={
                        "exit_code": exit_code,
                        "stdout": stdout[:4000],
                        "stderr": stderr[:4000],
                        "completion_manifest": completion_manifest,
                    },
                    error_code="NONZERO_EXIT",
                    error_message=f"Process exited {exit_code}: {stderr[:500]}",
                    validation_notes=[
                        f"stderr: {stderr[:200]}",
                    ],
                    confidence_estimate=0.1,
                    resource_usage=ResourceUsage(elapsed_wall_seconds=elapsed),
                )

            return WorkerResult(
                subtask_id=worker_input.subtask_id,
                status="completed",
                summary=f"Code executed successfully in {elapsed:.2f}s. {len(output_file_keys)} artifact(s).",
                output_keys=output_file_keys,
                output_data={
                    "exit_code": exit_code,
                    "stdout": stdout[:4000],
                    "stderr": stderr[:1000] if stderr else "",
                    "output_files": [f.name for f in generated_files if f.is_file()],
                    "completion_manifest": completion_manifest,
                },
                validation_notes=[
                    f"Exit code: {exit_code}",
                    f"Output files: {[f.name for f in generated_files if f.is_file()]}",
                    f"Elapsed: {elapsed:.2f}s",
                ],
                confidence_estimate=0.95,
                resource_usage=ResourceUsage(elapsed_wall_seconds=elapsed),
            )

        finally:
            # Always clean up the ephemeral workspace
            shutil.rmtree(workdir, ignore_errors=True)

    async def _execute_sandboxed(
        self,
        interpreter: str,
        code_file: str,
        workdir: str,
        output_dir: str,
        timeout_seconds: int,
        memory_limit_mb: int,
    ) -> tuple[int, str, str]:
        """
        Run the code file in a subprocess with resource limits.

        Returns (exit_code, stdout_text, stderr_text).
        """
        env = {
            "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "HOME": workdir,
            "TMPDIR": workdir,
            "AGENTOS_OUTPUT_DIR": output_dir,
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONUNBUFFERED": "1",
        }

        def _set_limits():
            # CPU time limit
            resource.setrlimit(resource.RLIMIT_CPU, (timeout_seconds, timeout_seconds + 5))
            # Virtual memory limit
            mem_bytes = memory_limit_mb * 1024 * 1024
            resource.setrlimit(resource.RLIMIT_AS, (mem_bytes, mem_bytes))
            # Process/thread limit
            resource.setrlimit(resource.RLIMIT_NPROC, (settings.SANDBOX_PROCESS_LIMIT, settings.SANDBOX_PROCESS_LIMIT))
            # File size limit (256 MB)
            fsize = settings.SANDBOX_DISK_QUOTA_MB * 1024 * 1024
            resource.setrlimit(resource.RLIMIT_FSIZE, (fsize, fsize))

        try:
            proc = await asyncio.create_subprocess_exec(
                interpreter,
                code_file,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                cwd=workdir,
                env=env,
                preexec_fn=_set_limits,
            )
            try:
                stdout_bytes, stderr_bytes = await asyncio.wait_for(
                    proc.communicate(), timeout=float(timeout_seconds + 5)
                )
                return (
                    proc.returncode or 0,
                    stdout_bytes.decode("utf-8", errors="replace"),
                    stderr_bytes.decode("utf-8", errors="replace"),
                )
            except asyncio.TimeoutError:
                proc.kill()
                await proc.wait()
                return (
                    -1,
                    "",
                    f"Execution timed out after {timeout_seconds}s.",
                )
        except FileNotFoundError:
            return (
                -127,
                "",
                f"Interpreter not found: {interpreter}",
            )

    @staticmethod
    def _scan_for_secrets(text: str, filename: str) -> None:
        """Log a warning if the output file appears to contain secret-like content."""
        lower_text = text.lower()
        for pattern in _SECRET_PATTERNS:
            if pattern in lower_text:
                logger.warning(
                    "Generated artifact may contain secret-like content",
                    filename=filename,
                    pattern=pattern,
                )
