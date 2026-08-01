"""
AgentOS – WebSocket router for real-time task progress events.

Clients connect to /ws/tasks/{task_id} and receive JSON progress events
as subtasks complete and task status changes.
"""

from __future__ import annotations

import asyncio
import json
import uuid
from typing import Optional

from fastapi import APIRouter, Query, WebSocket, WebSocketDisconnect, status
from jose import JWTError, jwt
from sqlalchemy import select

from core.config import settings
from core.database import AsyncSessionLocal
from core.logging_config import get_logger
from core.redis_client import subscribe_messages
from models.task import Task
from models.user import User

logger = get_logger(__name__)
router = APIRouter(prefix="/ws", tags=["websocket"])


async def _authenticate_ws(token: str) -> Optional[uuid.UUID]:
    """Validate a JWT token from the WebSocket query parameter."""
    try:
        payload = jwt.decode(
            token,
            settings.JWT_SECRET_KEY,
            algorithms=[settings.JWT_ALGORITHM],
        )
        user_id_str = payload.get("sub")
        if not user_id_str:
            return None
        return uuid.UUID(user_id_str)
    except (JWTError, ValueError):
        return None


@router.websocket("/tasks/{task_id}")
async def task_progress_ws(
    websocket: WebSocket,
    task_id: uuid.UUID,
    token: Optional[str] = Query(None, description="JWT access token"),
) -> None:
    """
    WebSocket endpoint for real-time task progress.

    Authenticate with the token query parameter. After connection, the client receives
    JSON events whenever the task or any of its subtasks transitions state.

    Events contain an event type and the relevant task progress payload.
    """
    user_id = await _authenticate_ws(token) if token else None

    # Verify task ownership
    async with AsyncSessionLocal() as db:
        result = await db.execute(select(Task).where(Task.id == task_id))
        task: Optional[Task] = result.scalar_one_or_none()
        if task is None:
            await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
            return
        if user_id is None and settings.ALLOW_ANONYMOUS_ACCESS:
            from api.dependencies import get_anonymous_user

            anonymous_user = await get_anonymous_user(db)
            user_id = anonymous_user.id
        if task.user_id != user_id:
            # Check superuser
            user_result = await db.execute(
                select(User).where(User.id == user_id, User.is_superuser.is_(True))
            )
            if user_result.scalar_one_or_none() is None:
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return

    await websocket.accept()
    logger.info("WebSocket connected", task_id=str(task_id), user_id=str(user_id))

    channel = f"task:{task_id}:progress"

    try:
        # Send current task status immediately on connect
        async with AsyncSessionLocal() as db:
            result = await db.execute(select(Task).where(Task.id == task_id))
            task = result.scalar_one_or_none()
            if task:
                await websocket.send_json(
                    {
                        "event": "task_status",
                        "task_id": str(task_id),
                        "status": task.status,
                        "message": "Connected to task progress stream.",
                    }
                )

        # Subscribe to Redis pub/sub channel and forward messages
        async def _forward_messages():
            async for message in subscribe_messages(channel):
                try:
                    await websocket.send_json(message)
                except WebSocketDisconnect:
                    break
                except Exception as exc:
                    logger.warning("WS send failed", error=str(exc))
                    break

        # Run forwarding with a timeout; ping client every 30s to keep connection alive
        async def _ping_loop():
            while True:
                await asyncio.sleep(30)
                try:
                    await websocket.send_json({"event": "ping"})
                except Exception:
                    break

        forward_task = asyncio.create_task(_forward_messages())
        ping_task = asyncio.create_task(_ping_loop())

        done, pending = await asyncio.wait(
            {forward_task, ping_task},
            return_when=asyncio.FIRST_COMPLETED,
        )
        for t in pending:
            t.cancel()

    except WebSocketDisconnect:
        logger.info("WebSocket disconnected", task_id=str(task_id))
    except Exception as exc:
        logger.error("WebSocket error", task_id=str(task_id), error=str(exc))
        try:
            await websocket.send_json({"event": "error", "message": str(exc)})
        except Exception:
            pass
    finally:
        try:
            await websocket.close()
        except Exception:
            pass
