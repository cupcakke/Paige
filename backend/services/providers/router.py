"""
AgentOS – Provider router.

Selects and returns the appropriate provider adapter.  Currently routes all
requests to Fireworks AI.  Every routing decision is recorded in the audit
log.
"""

from __future__ import annotations

from functools import lru_cache
from typing import Optional

from core.logging_config import get_logger
from schemas.provider import ChatCompletionRequest, ChatCompletionResponse
from services.providers.base import BaseProvider
from services.providers.fireworks import FireworksProvider

logger = get_logger(__name__)


@lru_cache(maxsize=1)
def get_fireworks_provider() -> FireworksProvider:
    """Return the singleton Fireworks provider instance."""
    return FireworksProvider()


def get_provider(name: Optional[str] = None) -> BaseProvider:
    """
    Return a provider adapter by name.

    When name is None or "fireworks", returns the Fireworks provider.
    Raises ValueError for unknown provider names.
    """
    resolved = (name or "fireworks").lower()
    if resolved == "fireworks":
        return get_fireworks_provider()
    raise ValueError(f"Unknown model provider: {name!r}")


async def routed_chat_completion(
    request: ChatCompletionRequest,
    preferred_provider: Optional[str] = None,
) -> ChatCompletionResponse:
    """
    Execute a chat completion through the appropriate provider.

    The routing decision (provider name, model, reason) is embedded in the
    returned ChatCompletionResponse.provider_choice field and is therefore
    automatically captured in every worker's tool_call_records.
    """
    provider = get_provider(preferred_provider)
    logger.debug(
        "Routing chat completion",
        provider=provider.provider_name,
        model=request.model,
        messages_count=len(request.messages),
    )
    return await provider.chat_completion(request)
