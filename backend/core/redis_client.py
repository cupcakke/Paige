"""
AgentOS – Redis connection pool and utility helpers.

Provides an async Redis client backed by a connection pool, plus helper
wrappers for common patterns (pub/sub, distributed locks, rate-limiting
counters, queue operations).
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import time
from typing import Any, AsyncGenerator, Optional

import redis.asyncio as aioredis
from redis.asyncio import Redis
from redis.asyncio.lock import Lock
from redis.exceptions import LockError, RedisError

from core.config import settings
from core.logging_config import get_logger

logger = get_logger(__name__)

_pool: Optional[aioredis.ConnectionPool] = None
_client: Optional[Redis] = None


def _build_pool() -> aioredis.ConnectionPool:
    if not settings.redis_enabled:
        raise RuntimeError(
            "Redis is not configured. Set REDIS_URL to enable distributed "
            "rate limiting, task queues, and real-time event delivery."
        )
    return aioredis.ConnectionPool.from_url(
        settings.REDIS_URL,
        max_connections=settings.REDIS_MAX_CONNECTIONS,
        decode_responses=True,
        socket_timeout=5.0,
        socket_connect_timeout=5.0,
        retry_on_timeout=True,
    )


def get_redis() -> Redis:
    """Return the module-level Redis client (lazily created, thread-safe)."""
    global _pool, _client
    if _client is None:
        _pool = _build_pool()
        _client = Redis(connection_pool=_pool)
    return _client


async def close_redis() -> None:
    """Close and reset the Redis connection pool."""
    global _pool, _client
    if _pool is not None:
        await _pool.disconnect()
        _pool = None
        _client = None
    logger.info("Redis connection pool closed")


async def check_redis_health() -> bool:
    """Return True if the Redis server is reachable."""
    if not settings.redis_enabled:
        return True
    try:
        client = get_redis()
        await client.ping()
        return True
    except RedisError as exc:
        logger.error("Redis health check failed", error=str(exc))
        return False


# ── Distributed lock ─────────────────────────────────────────────────────────

@contextlib.asynccontextmanager
async def acquire_lock(
    name: str,
    timeout: float = 30.0,
    blocking_timeout: float = 10.0,
) -> AsyncGenerator[Lock, None]:
    """
    Async context manager that acquires a Redis distributed lock.

    Raises RuntimeError if the lock cannot be acquired within
    blocking_timeout seconds.
    """
    client = get_redis()
    lock: Lock = client.lock(
        f"lock:{name}",
        timeout=timeout,
        blocking_timeout=blocking_timeout,
    )
    acquired = await lock.acquire()
    if not acquired:
        raise RuntimeError(f"Could not acquire distributed lock for key: {name}")
    try:
        yield lock
    finally:
        with contextlib.suppress(LockError):
            await lock.release()


# ── Pub/Sub helpers ───────────────────────────────────────────────────────────

async def publish(channel: str, message: Any) -> None:
    """JSON-serialize message and publish it to a Redis channel."""
    payload = json.dumps(message, default=str)
    client = get_redis()
    await client.publish(channel, payload)


async def subscribe_messages(channel: str) -> AsyncGenerator[Any, None]:
    """
    Async generator that yields deserialized messages from a Redis channel.

    The caller is responsible for breaking the loop when done.
    """
    # Use a fresh connection for pub/sub (must not be in the shared pool)
    sub_client: Redis = Redis.from_url(
        settings.REDIS_URL,
        decode_responses=True,
        socket_timeout=None,  # block indefinitely
    )
    pubsub = sub_client.pubsub()
    await pubsub.subscribe(channel)
    try:
        async for raw in pubsub.listen():
            if raw["type"] == "message":
                try:
                    yield json.loads(raw["data"])
                except (json.JSONDecodeError, TypeError) as exc:
                    logger.warning(
                        "Failed to decode pub/sub message",
                        channel=channel,
                        error=str(exc),
                    )
    finally:
        await pubsub.unsubscribe(channel)
        await sub_client.aclose()


# ── Rate-limit counter ────────────────────────────────────────────────────────

async def increment_rate_counter(key: str, window_seconds: int) -> int:
    """
    Atomically increment a sliding-window counter and set its TTL.

    Returns the new count.  Uses a Redis pipeline for atomicity.
    """
    client = get_redis()
    pipe = client.pipeline(transaction=True)
    pipe.incr(f"ratelimit:{key}")
    pipe.expire(f"ratelimit:{key}", window_seconds)
    results = await pipe.execute()
    return int(results[0])


async def get_rate_count(key: str) -> int:
    """Return the current value of a rate-limit counter (0 if absent)."""
    client = get_redis()
    val = await client.get(f"ratelimit:{key}")
    return int(val) if val else 0


# ── Simple key-value helpers ──────────────────────────────────────────────────

async def set_json(key: str, value: Any, ex: Optional[int] = None) -> None:
    """Store a JSON-serializable value under the given key."""
    client = get_redis()
    payload = json.dumps(value, default=str)
    await client.set(key, payload, ex=ex)


async def get_json(key: str) -> Optional[Any]:
    """Retrieve and deserialize a JSON value; returns None if absent."""
    client = get_redis()
    raw = await client.get(key)
    if raw is None:
        return None
    return json.loads(raw)


async def delete_key(key: str) -> None:
    """Delete a key from Redis."""
    client = get_redis()
    await client.delete(key)


# ── Queue helpers (RPUSH / BLPOP) ─────────────────────────────────────────────

async def enqueue(queue_name: str, item: Any) -> None:
    """Push a JSON-serialized item to the right end of a Redis list."""
    client = get_redis()
    await client.rpush(queue_name, json.dumps(item, default=str))


async def dequeue(queue_name: str, timeout: int = 5) -> Optional[Any]:
    """
    Blocking left-pop from a Redis list with a timeout.

    Returns None if no item was available within the timeout.
    """
    client = get_redis()
    result = await client.blpop(queue_name, timeout=timeout)
    if result is None:
        return None
    _, raw = result
    return json.loads(raw)


async def queue_length(queue_name: str) -> int:
    """Return the current length of a Redis list (queue)."""
    client = get_redis()
    return int(await client.llen(queue_name))
