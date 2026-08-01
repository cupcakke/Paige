"""
AgentOS – FastAPI dependency providers.

Provides reusable Depends() factories for database sessions, current user
extraction from JWT, rate-limit enforcement, and settings access.
"""

from __future__ import annotations

import uuid
from datetime import datetime, timezone
from typing import Optional

from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from jose import JWTError, jwt
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from core.config import settings
from core.database import get_db
from core.logging_config import get_logger, set_correlation_id
from core.redis_client import increment_rate_counter
from models.user import User, Workspace, WorkspaceMember

logger = get_logger(__name__)

_bearer = HTTPBearer(auto_error=False)


async def get_anonymous_user(db: AsyncSession) -> User:
    """Return the persistent local user used by the unauthenticated web client."""
    anonymous_email = "anonymous@agentos.local"
    result = await db.execute(select(User).where(User.email == anonymous_email))
    user = result.scalar_one_or_none()
    if user is not None:
        return user

    user = User(
        id=uuid.uuid4(),
        email=anonymous_email,
        hashed_password="unusable-anonymous-login",
        display_name="Anonymous Agent User",
        is_active=True,
        is_superuser=False,
    )
    db.add(user)
    workspace = Workspace(
        id=uuid.uuid4(),
        name="Anonymous Agent Workspace",
        slug="anonymous-agent-workspace",
        owner_id=user.id,
        is_active=True,
    )
    db.add(workspace)
    db.add(WorkspaceMember(workspace_id=workspace.id, user_id=user.id, role="owner"))
    await db.flush()
    return user


# ── Database session ──────────────────────────────────────────────────────────

async def get_session(session: AsyncSession = Depends(get_db)) -> AsyncSession:
    """Yield the current async database session."""
    return session


# ── Authentication ────────────────────────────────────────────────────────────

async def get_current_user(
    request: Request,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(_bearer),
    db: AsyncSession = Depends(get_db),
) -> User:
    """
    Extract and validate the JWT Bearer token from the Authorization header.

    Raises HTTP 401 when the token is absent, malformed, or expired.
    """
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials.",
        headers={"WWW-Authenticate": "Bearer"},
    )

    if credentials is None:
        if settings.ALLOW_ANONYMOUS_ACCESS:
            return await get_anonymous_user(db)
        raise credentials_exception

    token = credentials.credentials
    try:
        payload = jwt.decode(
            token,
            settings.JWT_SECRET_KEY,
            algorithms=[settings.JWT_ALGORITHM],
        )
        user_id_str: Optional[str] = payload.get("sub")
        if user_id_str is None:
            raise credentials_exception
    except JWTError:
        raise credentials_exception

    try:
        user_id = uuid.UUID(user_id_str)
    except ValueError:
        raise credentials_exception

    result = await db.execute(
        select(User).where(User.id == user_id, User.is_active.is_(True))
    )
    user: Optional[User] = result.scalar_one_or_none()
    if user is None:
        raise credentials_exception

    # Propagate correlation id from request headers if present
    cid = request.headers.get("X-Correlation-ID")
    if cid:
        set_correlation_id(cid)

    return user


async def get_current_superuser(
    current_user: User = Depends(get_current_user),
) -> User:
    """Raise HTTP 403 if the authenticated user is not a superuser."""
    if not current_user.is_superuser:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Superuser access required.",
        )
    return current_user


# ── Rate limiting ─────────────────────────────────────────────────────────────

async def require_rate_limit(
    request: Request,
    current_user: User = Depends(get_current_user),
) -> None:
    """Apply per-user per-minute request rate limit."""
    if not settings.redis_enabled:
        return
    count = await increment_rate_counter(
        key=f"user:{current_user.id}:api_rpm",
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


# ── JWT token creation helper ─────────────────────────────────────────────────

def create_access_token(user_id: uuid.UUID) -> str:
    """Create a signed JWT access token for the given user."""
    expire = datetime.now(tz=timezone.utc).timestamp() + (
        settings.JWT_ACCESS_TOKEN_EXPIRE_MINUTES * 60
    )
    payload = {"sub": str(user_id), "exp": expire, "type": "access"}
    return jwt.encode(payload, settings.JWT_SECRET_KEY, algorithm=settings.JWT_ALGORITHM)


def create_refresh_token(user_id: uuid.UUID) -> str:
    """Create a signed JWT refresh token for the given user."""
    expire = datetime.now(tz=timezone.utc).timestamp() + (
        settings.JWT_REFRESH_TOKEN_EXPIRE_DAYS * 86400
    )
    payload = {"sub": str(user_id), "exp": expire, "type": "refresh"}
    return jwt.encode(payload, settings.JWT_SECRET_KEY, algorithm=settings.JWT_ALGORITHM)
