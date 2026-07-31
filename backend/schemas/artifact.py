"""
AgentOS – Artifact read schemas.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Optional

from pydantic import BaseModel, ConfigDict


class ArtifactResponse(BaseModel):
    """Public representation of an artifact with a download URL."""

    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    task_id: uuid.UUID
    subtask_id: Optional[uuid.UUID]
    filename: str
    display_name: Optional[str]
    content_type: str
    size_bytes: Optional[int]
    sha256_hex: Optional[str]
    artifact_type: str
    producer: Optional[str]
    source_url: Optional[str]
    confidence: Optional[float]
    is_safe: Optional[bool]
    download_url: Optional[str] = None
    created_at: datetime


class ArtifactManifestEntry(BaseModel):
    """Entry in the final task artifact manifest."""

    artifact_id: uuid.UUID
    filename: str
    artifact_type: str
    content_type: str
    size_bytes: Optional[int]
    sha256_hex: Optional[str]
    download_url: Optional[str]
