"""
AgentOS – WebSocket router for real-time task progress events.

Clients connect to /ws/tasks/{task_id} and receive JSON progress events
as subtasks complete and task status changes. There is no authentication:
anyone who knows a task_id can observe its progress.
"""

from __future__ import annotations

import asyncio
import uuid
from typing import Optional

from fastapi import APIRouter, WebSocket, WebSocketDisconnect, status
from sqlalchemy import select

from core.database import AsyncSessionLocal
from core.logging_config import get_logger
from core.redis_client import subscribe_messages
from models.task import Task

logger = get_logger(__name__)
router = APIRouter(prefix="/ws", tags=["websocket"])


@router.websocket("/tasks/{task_id}")
async def task_progress_ws(
    websocket: WebSocket,
    task_id: uuid.UUID,
) -> None:
    """
    WebSocket endpoint for real-time task progress.

    After connection, the client receives JSON events whenever the task or
    any of its subtasks transitions state.
    """
    async with AsyncSessionLocal() as db:
        result = await db.execute(select(Task).where(Task.id == task_id))
        task: Optional[Task] = result.scalar_one_or_none()
        if task is None:
            await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
            return

    await websocket.accept()
    logger.info("WebSocket connected", task_id=str(task_id))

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
