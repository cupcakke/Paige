"""
AgentOS – FastAPI dependency providers.

Provides reusable Depends() factories for database sessions, rate-limit
enforcement, and settings access. The API is fully anonymous: there is no
user or workspace concept, and no authentication is required to use it.
"""

from __future__ import annotations

from fastapi import Depends, HTTPException, Request, status
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.database import get_db
from core.logging_config import get_logger, set_correlation_id
from core.redis_client import increment_rate_counter

logger = get_logger(__name__)


# ── Database session ──────────────────────────────────────────────────────────

async def get_session(session: AsyncSession = Depends(get_db)) -> AsyncSession:
    """Yield the current async database session."""
    return session


# ── Correlation id propagation ────────────────────────────────────────────────

async def propagate_correlation_id(request: Request) -> None:
    """Propagate correlation id from request headers if present."""
    cid = request.headers.get("X-Correlation-ID")
    if cid:
        set_correlation_id(cid)


# ── Rate limiting ─────────────────────────────────────────────────────────────

def _client_ip(request: Request) -> str:
    forwarded = request.headers.get("X-Forwarded-For")
    if forwarded:
        return forwarded.split(",")[0].strip()
    if request.client:
        return request.client.host
    return "unknown"


async def require_rate_limit(request: Request) -> None:
    """Apply a per-client-IP per-minute request rate limit."""
    if not settings.redis_enabled:
        return
    count = await increment_rate_counter(
        key=f"ip:{_client_ip(request)}:api_rpm",
        window_seconds=60,
    )
    if count > settings.RATE_LIMIT_REQUESTS_PER_MINUTE:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=(
                f"Rate limit exceeded: {settings.RATE_LIMIT_REQUESTS_PER_MINUTE} "
                "requests per minute."
            ),
        )
