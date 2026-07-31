"""
AgentOS – Intake service.

Receives user input, validates payload sizes/MIME types/auth/rate-limits,
normalises everything into a durable Task record, and returns immediately with
the task identifier so the caller can subscribe to progress events.
"""

from __future__ import annotations

import hashlib
import mimetypes
import os
import time
import uuid
from datetime import datetime, timezone
from typing import Optional

import ulid
from fastapi import HTTPException, UploadFile, status
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.logging_config import get_logger, set_correlation_id
from core.redis_client import increment_rate_counter, get_rate_count
from core.state_machine import TaskStatus, now_utc
from core.storage import input_key, upload_bytes, upload_file_object
from models.event import TaskEvent
from models.task import Task
from models.user import Workspace
from schemas.intake import IntakeInputReference, IntakeRequest, IntakeResponse

logger = get_logger(__name__)

# ── Allowed MIME types for uploaded files ─────────────────────────────────────
_ALLOWED_MIME_TYPES: frozenset[str] = frozenset(
    {
        "text/plain",
        "text/markdown",
        "text/csv",
        "application/pdf",
        "application/json",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.ms-excel",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/msword",
        "image/png",
        "image/jpeg",
        "image/gif",
        "image/webp",
        "video/mp4",
        "video/webm",
        "video/mpeg",
    }
)

_MAX_FILE_SIZE = settings.MAX_UPLOAD_SIZE_BYTES


class IntakeService:
    """Handles task intake, validation, and initial persistence."""

    def __init__(self, db: AsyncSession) -> None:
        self._db = db

    # ── Rate limiting ─────────────────────────────────────────────────────────

    async def _check_rate_limits(self, user_id: str) -> None:
        """Raise HTTPException if the user exceeds any rate limit."""
        rpm_count = await increment_rate_counter(
            f"user:{user_id}:tasks_rpm", window_seconds=60
        )
        if rpm_count > settings.RATE_LIMIT_REQUESTS_PER_MINUTE:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Rate limit exceeded: too many requests per minute.",
            )

        hourly_count = await increment_rate_counter(
            f"user:{user_id}:tasks_hourly", window_seconds=3600
        )
        if hourly_count > settings.RATE_LIMIT_TASKS_PER_HOUR:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="Rate limit exceeded: too many tasks per hour.",
            )

    # ── Workspace validation ──────────────────────────────────────────────────

    async def _validate_workspace(
        self, workspace_id: uuid.UUID, user_id: uuid.UUID
    ) -> Workspace:
        """Ensure the workspace exists, is active, and the user has access."""
        from sqlalchemy import select

        from models.user import WorkspaceMember

        result = await self._db.execute(
            select(Workspace)
            .join(WorkspaceMember, WorkspaceMember.workspace_id == Workspace.id)
            .where(
                Workspace.id == workspace_id,
                Workspace.is_active.is_(True),
                WorkspaceMember.user_id == user_id,
            )
        )
        workspace: Optional[Workspace] = result.scalar_one_or_none()
        if workspace is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail=f"Workspace {workspace_id} not found or inactive.",
            )
        return workspace

    # ── File upload handling ──────────────────────────────────────────────────

    async def _process_upload(
        self,
        task_id: str,
        file: UploadFile,
    ) -> IntakeInputReference:
        """
        Validate and store one uploaded file.

        Returns an IntakeInputReference with the S3 key and content hash.
        """
        # Content-type detection
        detected_type: str = (
            file.content_type
            or mimetypes.guess_type(file.filename or "")[0]
            or "application/octet-stream"
        )

        # Strip parameters (e.g. "text/plain; charset=utf-8" → "text/plain")
        base_mime = detected_type.split(";")[0].strip().lower()
        if base_mime not in _ALLOWED_MIME_TYPES:
            raise HTTPException(
                status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
                detail=(
                    f"Unsupported file type: {base_mime!r}. "
                    f"Allowed types: {sorted(_ALLOWED_MIME_TYPES)}"
                ),
            )

        data = await file.read()
        size = len(data)

        if size == 0:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Uploaded file {file.filename!r} is empty.",
            )
        if size > _MAX_FILE_SIZE:
            raise HTTPException(
                status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
                detail=(
                    f"File {file.filename!r} exceeds maximum size "
                    f"({_MAX_FILE_SIZE // 1_048_576} MB)."
                ),
            )

        sha256 = hashlib.sha256(data).hexdigest()
        key = input_key(task_id, file.filename or f"upload_{sha256[:8]}")

        await upload_bytes(
            bucket=settings.MINIO_INPUTS_BUCKET,
            key=key,
            data=data,
            content_type=detected_type,
            event_metadata={
                "task_id": task_id,
                "original_filename": file.filename or "",
                "sha256": sha256,
            },
        )

        logger.info(
            "Uploaded input file",
            task_id=task_id,
            filename=file.filename,
            size_bytes=size,
            sha256=sha256,
        )

        return IntakeInputReference(
            input_type="file",
            storage_key=key,
            original_filename=file.filename,
            content_type=detected_type,
            size_bytes=size,
            sha256_hex=sha256,
        )

    # ── Main intake method ────────────────────────────────────────────────────

    async def create_task(
        self,
        request: IntakeRequest,
        user_id: uuid.UUID,
        uploaded_files: Optional[list[UploadFile]] = None,
    ) -> IntakeResponse:
        """
        Validate, normalise, and persist a new task.

        Steps:
          1. Rate-limit check
          2. Workspace ownership check
          3. File upload and storage
          4. Task record creation
          5. Initial audit event
          6. Return intake response
        """
        await self._check_rate_limits(str(user_id))
        await self._validate_workspace(request.workspace_id, user_id)

        # Generate identifiers
        task_id = uuid.uuid4()
        short_id = ulid.new().str
        correlation_id = request.correlation_id or uuid.uuid4().hex

        set_correlation_id(correlation_id)

        logger.info(
            "Accepting new task",
            task_id=str(task_id),
            short_id=short_id,
            user_id=str(user_id),
            workspace_id=str(request.workspace_id),
            title=request.title,
        )

        # ── Process uploaded files ────────────────────────────────────────────
        input_references: dict = {
            "files": [],
            "urls": [],
            "texts": [],
        }

        if uploaded_files:
            for file in uploaded_files:
                if file.filename:
                    ref = await self._process_upload(str(task_id), file)
                    input_references["files"].append(ref.model_dump())

        # ── Build Task record ─────────────────────────────────────────────────
        task = Task(
            id=task_id,
            short_id=short_id,
            user_id=user_id,
            workspace_id=request.workspace_id,
            title=request.title,
            description=request.description,
            status=TaskStatus.CREATED.value,
            input_references=input_references,
            preferred_output_formats=request.preferred_output_formats,
            max_cost_usd=request.max_cost_usd or settings.DEFAULT_MAX_COST_USD,
            max_latency_seconds=(
                request.max_latency_seconds or settings.DEFAULT_MAX_LATENCY_SECONDS
            ),
            max_retries=request.max_retries or settings.DEFAULT_MAX_RETRIES,
            max_repair_attempts=settings.DEFAULT_MAX_REPAIR_ATTEMPTS,
            requires_approval=request.require_plan_approval,
            execution_context={
                "request_context": request.context or {},
                "checkpoint": None,
                "last_completed_stage": None,
            },
            actual_cost_usd=0.0,
            total_tokens_used=0,
            retry_count=0,
            repair_count=0,
            correlation_id=correlation_id,
        )

        self._db.add(task)

        # Initial audit event
        event = TaskEvent(
            id=uuid.uuid4(),
            task_id=task_id,
            event_type="TASK_CREATED",
            actor_type="user",
            actor_id=str(user_id),
            from_status=None,
            to_status=TaskStatus.CREATED.value,
            reason="Task accepted by intake service",
            event_metadata={
                "title": request.title,
                "workspace_id": str(request.workspace_id),
                "file_count": len(uploaded_files) if uploaded_files else 0,
            },
            correlation_id=correlation_id,
            occurred_at=now_utc(),
        )
        self._db.add(event)

        await self._db.flush()  # get DB-generated values without committing

        logger.info(
            "Task created",
            task_id=str(task_id),
            short_id=short_id,
            status=TaskStatus.CREATED.value,
        )

        return IntakeResponse(
            task_id=task_id,
            short_id=short_id,
            status=TaskStatus.CREATED.value,
            workspace_id=request.workspace_id,
            correlation_id=correlation_id,
        )
