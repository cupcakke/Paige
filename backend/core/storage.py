"""
AgentOS – Async S3-compatible object storage client (MinIO / AWS S3).

Provides upload, download, presigned-URL generation, existence checks, and
deletion.  All bucket names are read from configuration; no bucket name is
hard-coded in callers.
"""

from __future__ import annotations

import hashlib
import io
import os
import uuid
from contextlib import asynccontextmanager
from typing import AsyncGenerator, BinaryIO, Optional, Tuple

import aioboto3
from botocore.config import Config
from botocore.exceptions import ClientError

from core.config import settings
from core.logging_config import get_logger

logger = get_logger(__name__)

# ── aioboto3 session (one per process) ───────────────────────────────────────
_session = aioboto3.Session()

_s3_config = Config(
    region_name=settings.S3_REGION,
    signature_version="s3v4",
    retries={"max_attempts": 3, "mode": "adaptive"},
    connect_timeout=10,
    read_timeout=60,
)


@asynccontextmanager
async def _s3_client() -> AsyncGenerator:
    """Yield a short-lived S3 async client."""
    if not settings.object_storage_enabled:
        raise RuntimeError(
            "Object storage is not configured. Set S3_ENDPOINT_URL, "
            "S3_ACCESS_KEY_ID, and S3_SECRET_ACCESS_KEY before using file storage."
        )
    async with _session.client(
        "s3",
        endpoint_url=settings.S3_ENDPOINT_URL,
        aws_access_key_id=settings.S3_ACCESS_KEY_ID,
        aws_secret_access_key=settings.S3_SECRET_ACCESS_KEY,
        use_ssl=settings.S3_USE_SSL,
        config=_s3_config,
    ) as client:
        yield client


# ── Bucket helpers ────────────────────────────────────────────────────────────

async def ensure_bucket(bucket: str) -> None:
    """Create the bucket if it does not already exist."""
    async with _s3_client() as s3:
        try:
            await s3.head_bucket(Bucket=bucket)
        except ClientError as exc:
            code = exc.response["Error"]["Code"]
            if code in ("404", "NoSuchBucket"):
                await s3.create_bucket(Bucket=bucket)
                logger.info("Created S3 bucket", bucket=bucket)
            else:
                raise


async def check_storage_health() -> bool:
    """Return True if the object store is reachable."""
    if not settings.object_storage_enabled:
        return True
    try:
        async with _s3_client() as s3:
            await s3.list_buckets()
        return True
    except Exception as exc:
        logger.error("Object storage health check failed", error=str(exc))
        return False


# ── Upload ────────────────────────────────────────────────────────────────────

async def upload_bytes(
    bucket: str,
    key: str,
    data: bytes,
    content_type: str = "application/octet-stream",
    metadata: Optional[dict] = None,
) -> Tuple[str, str]:
    """
    Upload raw bytes to object storage.

    Returns:
        (object_key, sha256_hex) — the stored key and the content hash.
    """
    sha256 = hashlib.sha256(data).hexdigest()
    extra: dict = {"ContentType": content_type}
    if metadata:
        extra["Metadata"] = {str(k): str(v) for k, v in metadata.items()}

    async with _s3_client() as s3:
        await s3.put_object(
            Bucket=bucket,
            Key=key,
            Body=data,
            **extra,
        )
    logger.debug("Uploaded bytes to storage", bucket=bucket, key=key, size=len(data))
    return key, sha256


async def upload_file_object(
    bucket: str,
    key: str,
    file_obj: BinaryIO,
    content_type: str = "application/octet-stream",
    metadata: Optional[dict] = None,
) -> Tuple[str, str]:
    """
    Stream-upload a file-like object to object storage.

    Returns:
        (object_key, sha256_hex)
    """
    data = file_obj.read()
    return await upload_bytes(bucket, key, data, content_type, metadata)


async def upload_text(
    bucket: str,
    key: str,
    text: str,
    content_type: str = "text/plain; charset=utf-8",
    metadata: Optional[dict] = None,
) -> Tuple[str, str]:
    """Upload UTF-8 text content to object storage."""
    return await upload_bytes(
        bucket, key, text.encode("utf-8"), content_type, metadata
    )


# ── Download ──────────────────────────────────────────────────────────────────

async def download_bytes(bucket: str, key: str) -> bytes:
    """Download an object and return its raw bytes."""
    async with _s3_client() as s3:
        response = await s3.get_object(Bucket=bucket, Key=key)
        return await response["Body"].read()


async def download_text(bucket: str, key: str) -> str:
    """Download an object and return it as a UTF-8 string."""
    raw = await download_bytes(bucket, key)
    return raw.decode("utf-8")


# ── Existence check ───────────────────────────────────────────────────────────

async def object_exists(bucket: str, key: str) -> bool:
    """Return True if the object exists in the given bucket."""
    async with _s3_client() as s3:
        try:
            await s3.head_object(Bucket=bucket, Key=key)
            return True
        except ClientError as exc:
            if exc.response["Error"]["Code"] in ("404", "NoSuchKey"):
                return False
            raise


# ── Deletion ──────────────────────────────────────────────────────────────────

async def delete_object(bucket: str, key: str) -> None:
    """Delete an object from object storage."""
    async with _s3_client() as s3:
        await s3.delete_object(Bucket=bucket, Key=key)
    logger.debug("Deleted object from storage", bucket=bucket, key=key)


# ── Presigned URLs ────────────────────────────────────────────────────────────

async def generate_presigned_download_url(
    bucket: str,
    key: str,
    expiry_seconds: int = 3600,
) -> str:
    """Generate a presigned GET URL for downloading an object."""
    async with _s3_client() as s3:
        url: str = await s3.generate_presigned_url(
            "get_object",
            Params={"Bucket": bucket, "Key": key},
            ExpiresIn=expiry_seconds,
        )
    return url


async def generate_presigned_upload_url(
    bucket: str,
    key: str,
    content_type: str,
    expiry_seconds: int = 3600,
    max_size_bytes: int = 100 * 1024 * 1024,
) -> dict:
    """
    Generate a presigned POST form for direct browser upload.

    Returns the URL and the form fields dict.
    """
    async with _s3_client() as s3:
        response: dict = await s3.generate_presigned_post(
            Bucket=bucket,
            Key=key,
            Fields={"Content-Type": content_type},
            Conditions=[
                {"Content-Type": content_type},
                ["content-length-range", 1, max_size_bytes],
            ],
            ExpiresIn=expiry_seconds,
        )
    return response


# ── Key generators ────────────────────────────────────────────────────────────

def artifact_key(task_id: str, filename: str) -> str:
    """Construct a deterministic object key for a task artifact."""
    return f"tasks/{task_id}/artifacts/{filename}"


def plan_key(task_id: str) -> str:
    """Construct the object key for a task plan document."""
    return f"tasks/{task_id}/plan.json"


def input_key(task_id: str, original_filename: str) -> str:
    """Construct the object key for an uploaded input file."""
    ext = os.path.splitext(original_filename)[1] or ""
    uid = uuid.uuid4().hex[:8]
    return f"tasks/{task_id}/inputs/{uid}{ext}"


def subtask_output_key(task_id: str, subtask_id: str, filename: str) -> str:
    """Construct the object key for a subtask output artifact."""
    return f"tasks/{task_id}/subtasks/{subtask_id}/outputs/{filename}"


def memory_key(workspace_id: str, entry_id: str) -> str:
    """Construct the object key for a workspace memory document."""
    return f"workspaces/{workspace_id}/memory/{entry_id}.json"
