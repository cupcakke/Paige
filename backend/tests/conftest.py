"""
AgentOS – pytest configuration and shared fixtures.
"""

from __future__ import annotations

import asyncio
import os
import uuid
from typing import AsyncGenerator

import pytest
import pytest_asyncio
from fastapi.testclient import TestClient
from httpx import AsyncClient
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine
from sqlalchemy.pool import NullPool

os.environ.setdefault("APP_ENV", "test")
os.environ.setdefault("APP_SECRET_KEY", "test_secret_key_at_least_32_characters_long_for_tests")
os.environ.setdefault("JWT_SECRET_KEY", "test_jwt_secret_key_at_least_32_characters_long_for_tests")
os.environ.setdefault("DATABASE_URL", "postgresql+asyncpg://agentos:agentos_secret@localhost:5432/agentos_test")
os.environ.setdefault("DATABASE_URL_SYNC", "postgresql://agentos:agentos_secret@localhost:5432/agentos_test")
os.environ.setdefault("REDIS_URL", "redis://localhost:6379/15")
os.environ.setdefault("CELERY_BROKER_URL", "redis://localhost:6379/14")
os.environ.setdefault("CELERY_RESULT_BACKEND", "redis://localhost:6379/13")
os.environ.setdefault("S3_ENDPOINT_URL", "http://localhost:9000")
os.environ.setdefault("S3_ACCESS_KEY_ID", "minioadmin")
os.environ.setdefault("S3_SECRET_ACCESS_KEY", "minioadmin_secret")
os.environ.setdefault("FIREWORKS_API_KEY", "fw_test_key_placeholder")
os.environ.setdefault("MINIO_ARTIFACTS_BUCKET", "agentos-test-artifacts")
os.environ.setdefault("MINIO_PLANS_BUCKET", "agentos-test-plans")
os.environ.setdefault("MINIO_INPUTS_BUCKET", "agentos-test-inputs")
os.environ.setdefault("SANDBOX_WORKDIR", "/tmp/agentos_test_sandbox")


@pytest.fixture(scope="session")
def event_loop():
    """Create a session-scoped event loop."""
    loop = asyncio.new_event_loop()
    yield loop
    loop.close()


@pytest.fixture
def sample_task_id() -> uuid.UUID:
    return uuid.uuid4()


@pytest.fixture
def sample_user_id() -> uuid.UUID:
    return uuid.uuid4()


@pytest.fixture
def sample_workspace_id() -> uuid.UUID:
    return uuid.uuid4()
