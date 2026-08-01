"""
AgentOS – User authentication and profile router.
"""

from __future__ import annotations

import uuid
from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, status
from passlib.context import CryptContext
from pydantic import BaseModel, ConfigDict, EmailStr, Field
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from api.dependencies import (
    create_access_token,
    create_refresh_token,
    get_anonymous_user,
    get_current_user,
    get_session,
)
from core.logging_config import get_logger
from models.user import User, Workspace, WorkspaceMember

logger = get_logger(__name__)
router = APIRouter(prefix="/auth", tags=["authentication"])

_pwd_context = CryptContext(schemes=["bcrypt"], deprecated="auto")


# ── Schemas ───────────────────────────────────────────────────────────────────

class RegisterRequest(BaseModel):
    email: EmailStr
    password: str = Field(..., min_length=8, max_length=128)
    display_name: str = Field(..., min_length=1, max_length=120)


class LoginRequest(BaseModel):
    email: EmailStr
    password: str = Field(..., min_length=1)


class TokenResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    user_id: uuid.UUID
    email: str
    display_name: str


class UserProfile(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: uuid.UUID
    email: str
    display_name: str
    is_active: bool
    is_superuser: bool
    created_at: datetime


class WorkspaceCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=200)
    slug: str = Field(..., min_length=1, max_length=120, pattern=r"^[a-z0-9\-]+$")


class WorkspaceResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: uuid.UUID
    name: str
    slug: str
    owner_id: uuid.UUID
    created_at: datetime


# ── Endpoints ─────────────────────────────────────────────────────────────────

@router.post("/register", response_model=TokenResponse, status_code=status.HTTP_201_CREATED)
async def register(
    request: RegisterRequest,
    db: AsyncSession = Depends(get_session),
) -> TokenResponse:
    """Register a new user and return JWT tokens."""
    existing = await db.execute(
        select(User).where(User.email == request.email.lower())
    )
    if existing.scalar_one_or_none() is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="A user with this email already exists.",
        )

    hashed = _pwd_context.hash(request.password)
    user = User(
        id=uuid.uuid4(),
        email=request.email.lower(),
        hashed_password=hashed,
        display_name=request.display_name,
        is_active=True,
        is_superuser=False,
    )
    db.add(user)

    # Create a default personal workspace
    slug = f"{request.display_name.lower().replace(' ', '-')}-{uuid.uuid4().hex[:6]}"
    workspace = Workspace(
        id=uuid.uuid4(),
        name=f"{request.display_name}'s Workspace",
        slug=slug,
        owner_id=user.id,
        is_active=True,
    )
    db.add(workspace)
    membership = WorkspaceMember(
        workspace_id=workspace.id,
        user_id=user.id,
        role="owner",
    )
    db.add(membership)
    await db.flush()

    access_token = create_access_token(user.id)
    refresh_token = create_refresh_token(user.id)

    logger.info("User registered", user_id=str(user.id), email=user.email)
    return TokenResponse(
        access_token=access_token,
        refresh_token=refresh_token,
        user_id=user.id,
        email=user.email,
        display_name=user.display_name,
    )


@router.post("/login", response_model=TokenResponse)
async def login(
    request: LoginRequest,
    db: AsyncSession = Depends(get_session),
) -> TokenResponse:
    """Authenticate and return JWT tokens."""
    result = await db.execute(
        select(User).where(User.email == request.email.lower(), User.is_active.is_(True))
    )
    user: Optional[User] = result.scalar_one_or_none()

    if user is None or not _pwd_context.verify(request.password, user.hashed_password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password.",
        )

    user.last_login_at = datetime.now(tz=timezone.utc)
    await db.flush()

    access_token = create_access_token(user.id)
    refresh_token = create_refresh_token(user.id)

    return TokenResponse(
        access_token=access_token,
        refresh_token=refresh_token,
        user_id=user.id,
        email=user.email,
        display_name=user.display_name,
    )


@router.get("/me", response_model=UserProfile)
async def get_me(current_user: User = Depends(get_current_user)) -> UserProfile:
    """Return the authenticated user's profile."""
    return UserProfile.model_validate(current_user)


@router.get("/workspaces", response_model=list[WorkspaceResponse])
async def list_workspaces(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_session),
) -> list[WorkspaceResponse]:
    """Return every active workspace to which the current user belongs."""
    result = await db.execute(
        select(Workspace)
        .join(WorkspaceMember, WorkspaceMember.workspace_id == Workspace.id)
        .where(
            WorkspaceMember.user_id == current_user.id,
            Workspace.is_active.is_(True),
        )
        .order_by(Workspace.created_at)
    )
    return [
        WorkspaceResponse.model_validate(workspace)
        for workspace in result.scalars().unique().all()
    ]


@router.get("/anonymous-workspace", response_model=WorkspaceResponse)
async def anonymous_workspace(
    db: AsyncSession = Depends(get_session),
) -> WorkspaceResponse:
    """Return the persistent local workspace used by the anonymous web client."""
    user = await get_anonymous_user(db)
    result = await db.execute(
        select(Workspace).where(
            Workspace.owner_id == user.id,
            Workspace.is_active.is_(True),
        )
    )
    workspace = result.scalar_one()
    return WorkspaceResponse.model_validate(workspace)


@router.post("/workspaces", response_model=WorkspaceResponse, status_code=status.HTTP_201_CREATED)
async def create_workspace(
    request: WorkspaceCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_session),
) -> WorkspaceResponse:
    """Create a new workspace owned by the current user."""
    existing = await db.execute(
        select(Workspace).where(Workspace.slug == request.slug)
    )
    if existing.scalar_one_or_none() is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"Workspace slug {request.slug!r} is already taken.",
        )

    workspace = Workspace(
        id=uuid.uuid4(),
        name=request.name,
        slug=request.slug,
        owner_id=current_user.id,
        is_active=True,
    )
    db.add(workspace)
    db.add(WorkspaceMember(workspace_id=workspace.id, user_id=current_user.id, role="owner"))
    await db.flush()

    return WorkspaceResponse.model_validate(workspace)
