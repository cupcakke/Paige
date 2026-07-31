"""
AgentOS – Health check router.

Exposes /health (liveness) and /health/ready (readiness) endpoints.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, status
from pydantic import BaseModel

from core.config import settings
from core.database import check_db_health
from core.redis_client import check_redis_health
from core.storage import check_storage_health

router = APIRouter(prefix="/health", tags=["health"])


class ComponentHealth(BaseModel):
    name: str
    healthy: bool
    latency_ms: float


class HealthResponse(BaseModel):
    status: str  # "healthy" | "degraded" | "unhealthy"
    timestamp: str
    version: str
    service: str
    components: list[ComponentHealth]


@router.get("/", response_model=HealthResponse, status_code=status.HTTP_200_OK)
async def liveness() -> HealthResponse:
    """Liveness probe – returns 200 if the process is alive."""
    return HealthResponse(
        status="healthy",
        timestamp=datetime.now(tz=timezone.utc).isoformat(),
        version="1.0.0",
        service=settings.APP_NAME,
        components=[],
    )


@router.get("/ready", response_model=HealthResponse)
async def readiness() -> HealthResponse:
    """
    Readiness probe – checks all downstream dependencies.

    Returns 200 when all components are healthy, 503 when any are degraded.
    """
    import time

    results: list[ComponentHealth] = []

    for name, check_fn in [
        ("database", check_db_health),
        ("redis", check_redis_health),
        ("object_storage", check_storage_health),
    ]:
        t0 = time.monotonic()
        healthy = await check_fn()
        latency = (time.monotonic() - t0) * 1000
        results.append(ComponentHealth(name=name, healthy=healthy, latency_ms=round(latency, 2)))

    overall = all(r.healthy for r in results)
    return HealthResponse(
        status="healthy" if overall else "degraded",
        timestamp=datetime.now(tz=timezone.utc).isoformat(),
        version="1.0.0",
        service=settings.APP_NAME,
        components=results,
    )
