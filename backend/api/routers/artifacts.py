"""
AgentOS – Artifact download router.
"""

from __future__ import annotations

import uuid
from typing import List

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from api.dependencies import get_session
from core.config import settings
from core.storage import generate_presigned_download_url
from models.artifact import Artifact
from schemas.artifact import ArtifactResponse

router = APIRouter(prefix="/artifacts", tags=["artifacts"])


@router.get("/{artifact_id}", response_model=ArtifactResponse)
async def get_artifact(
    artifact_id: uuid.UUID,
    db: AsyncSession = Depends(get_session),
) -> ArtifactResponse:
    """Get artifact metadata and a presigned download URL."""
    result = await db.execute(
        select(Artifact).where(Artifact.id == artifact_id)
    )
    artifact: Artifact | None = result.scalar_one_or_none()
    if artifact is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Artifact not found.")

    # Generate fresh presigned URL
    try:
        download_url = await generate_presigned_download_url(
            bucket=artifact.bucket,
            key=artifact.storage_key,
            expiry_seconds=settings.ARTIFACT_URL_EXPIRY_SECONDS,
        )
    except Exception:
        download_url = None

    return ArtifactResponse(
        id=artifact.id,
        task_id=artifact.task_id,
        subtask_id=artifact.subtask_id,
        filename=artifact.filename,
        display_name=artifact.display_name,
        content_type=artifact.content_type,
        size_bytes=artifact.size_bytes,
        sha256_hex=artifact.sha256_hex,
        artifact_type=artifact.artifact_type,
        producer=artifact.producer,
        source_url=artifact.source_url,
        confidence=artifact.confidence,
        is_safe=artifact.is_safe,
        download_url=download_url,
        created_at=artifact.created_at,
    )


@router.get("/task/{task_id}", response_model=List[ArtifactResponse])
async def list_task_artifacts(
    task_id: uuid.UUID,
    db: AsyncSession = Depends(get_session),
) -> List[ArtifactResponse]:
    """List all artifacts for a task."""
    artifacts_result = await db.execute(
        select(Artifact)
        .where(Artifact.task_id == task_id, Artifact.is_safe.isnot(False))
        .order_by(Artifact.created_at)
    )
    artifacts = list(artifacts_result.scalars().all())

    responses = []
    for artifact in artifacts:
        try:
            url = await generate_presigned_download_url(
                bucket=artifact.bucket,
                key=artifact.storage_key,
                expiry_seconds=settings.ARTIFACT_URL_EXPIRY_SECONDS,
            )
        except Exception:
            url = None
        responses.append(
            ArtifactResponse(
                id=artifact.id,
                task_id=artifact.task_id,
                subtask_id=artifact.subtask_id,
                filename=artifact.filename,
                display_name=artifact.display_name,
                content_type=artifact.content_type,
                size_bytes=artifact.size_bytes,
                sha256_hex=artifact.sha256_hex,
                artifact_type=artifact.artifact_type,
                producer=artifact.producer,
                source_url=artifact.source_url,
                confidence=artifact.confidence,
                is_safe=artifact.is_safe,
                download_url=url,
                created_at=artifact.created_at,
            )
        )
    return responses
