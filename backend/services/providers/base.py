"""
AgentOS – Provider-neutral abstract base class for model provider adapters.

Every concrete provider must implement this interface so that the rest of the
platform can call any provider without knowing its implementation details.
"""

from __future__ import annotations

import abc
from typing import AsyncIterator, List, Optional

from schemas.provider import (
    ChatCompletionRequest,
    ChatCompletionResponse,
    EmbeddingRequest,
    EmbeddingResponse,
)


class BaseProvider(abc.ABC):
    """Abstract base for all model provider adapters."""

    #: Short machine-readable name for this provider (e.g. "fireworks", "openai")
    provider_name: str = "base"

    # ── Chat completion ───────────────────────────────────────────────────────

    @abc.abstractmethod
    async def chat_completion(
        self, request: ChatCompletionRequest
    ) -> ChatCompletionResponse:
        """
        Run a chat completion and return the full response.

        The provider MUST:
        - Populate TokenUsage (including cost when computable)
        - Normalize provider-specific errors into ProviderError
        - Never expose credentials in any returned field
        """

    @abc.abstractmethod
    async def chat_completion_stream(
        self, request: ChatCompletionRequest
    ) -> AsyncIterator[str]:
        """
        Stream a chat completion, yielding text chunks as they arrive.

        Yields partial content strings. The caller is responsible for
        concatenating chunks and handling stream termination.
        """

    # ── Structured output ─────────────────────────────────────────────────────

    async def structured_output(
        self,
        request: ChatCompletionRequest,
        schema: dict,
    ) -> ChatCompletionResponse:
        """
        Request a structured JSON response conforming to the given JSON Schema.

        Default implementation adds the schema to response_format and delegates
        to chat_completion.  Providers with native structured-output support can
        override this.
        """
        request = request.model_copy(
            update={"response_format": {"type": "json_object", "schema": schema}}
        )
        return await self.chat_completion(request)

    # ── Embeddings ────────────────────────────────────────────────────────────

    @abc.abstractmethod
    async def embeddings(self, request: EmbeddingRequest) -> EmbeddingResponse:
        """Generate embedding vectors for the given input text(s)."""

    # ── Health ────────────────────────────────────────────────────────────────

    @abc.abstractmethod
    async def check_health(self) -> bool:
        """Return True if the provider API is reachable and responding."""


class ProviderError(Exception):
    """Normalized error raised by any provider adapter."""

    def __init__(
        self,
        message: str,
        provider: str,
        status_code: Optional[int] = None,
        retryable: bool = False,
        original: Optional[Exception] = None,
    ) -> None:
        super().__init__(message)
        self.provider = provider
        self.status_code = status_code
        self.retryable = retryable
        self.original = original

    def __repr__(self) -> str:
        return (
            f"ProviderError(provider={self.provider!r}, "
            f"status_code={self.status_code}, retryable={self.retryable}, "
            f"message={str(self)!r})"
        )
