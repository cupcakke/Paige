"""
AgentOS – Budget tracking and enforcement for task execution.

Tracks real-time cost and token consumption against task budget limits.
Provides atomic increment operations backed by Redis.
"""

from __future__ import annotations

import uuid
from typing import Tuple

from core.config import settings
from core.logging_config import get_logger
from core.redis_client import get_redis

logger = get_logger(__name__)

_KEY_PREFIX = "budget"
_COST_SUFFIX = "cost_usd"
_TOKENS_SUFFIX = "tokens"


def _cost_key(task_id: str) -> str:
    return f"{_KEY_PREFIX}:{task_id}:{_COST_SUFFIX}"


def _tokens_key(task_id: str) -> str:
    return f"{_KEY_PREFIX}:{task_id}:{_TOKENS_SUFFIX}"


async def record_usage(
    task_id: str,
    cost_usd: float,
    tokens: int,
    ttl_seconds: int = 86400,
) -> Tuple[float, int]:
    """
    Atomically add cost and tokens to the task's running totals in Redis.

    Returns the new cumulative (total_cost_usd, total_tokens).
    """
    client = get_redis()
    pipe = client.pipeline(transaction=True)

    cost_key = _cost_key(task_id)
    tokens_key = _tokens_key(task_id)

    # Increment cost (stored as integer microdollars to avoid float issues)
    micro_dollars = int(round(cost_usd * 1_000_000))
    pipe.incrby(cost_key, micro_dollars)
    pipe.expire(cost_key, ttl_seconds)
    pipe.incrby(tokens_key, tokens)
    pipe.expire(tokens_key, ttl_seconds)

    results = await pipe.execute()
    total_micro = int(results[0])
    total_tokens = int(results[2])
    total_cost = total_micro / 1_000_000

    return total_cost, total_tokens


async def get_usage(task_id: str) -> Tuple[float, int]:
    """Return the current (total_cost_usd, total_tokens) for a task."""
    client = get_redis()
    pipe = client.pipeline()
    pipe.get(_cost_key(task_id))
    pipe.get(_tokens_key(task_id))
    results = await pipe.execute()

    raw_cost, raw_tokens = results
    total_cost = int(raw_cost or 0) / 1_000_000
    total_tokens = int(raw_tokens or 0)
    return total_cost, total_tokens


async def check_budget(
    task_id: str,
    max_cost_usd: float,
    max_tokens: int = 10_000_000,
) -> None:
    """
    Raise BudgetExceededError if the task has exceeded its cost or token budget.
    """
    total_cost, total_tokens = await get_usage(task_id)
    if total_cost > max_cost_usd:
        raise BudgetExceededError(
            f"Task {task_id} exceeded cost budget: "
            f"${total_cost:.4f} > ${max_cost_usd:.4f}"
        )
    if total_tokens > max_tokens:
        raise BudgetExceededError(
            f"Task {task_id} exceeded token budget: "
            f"{total_tokens} > {max_tokens}"
        )


async def clear_budget(task_id: str) -> None:
    """Delete budget tracking keys for a completed or cancelled task."""
    client = get_redis()
    await client.delete(_cost_key(task_id), _tokens_key(task_id))


class BudgetExceededError(Exception):
    """Raised when a task exceeds its configured cost or token budget."""
