"""
AgentOS – Fireworks AI provider adapter.

Uses the Fireworks chat-completions REST endpoint with the GLM model.
Implements retries with exponential back-off, structured output, streaming,
and normalized error handling.

Credentials are read exclusively from settings; they are NEVER logged.
"""

from __future__ import annotations

import json
import time
from typing import Any, AsyncIterator, Dict, List, Optional

import httpx
from tenacity import (
    retry,
    retry_if_exception,
    stop_after_attempt,
    wait_exponential,
)

from core.config import settings
from core.logging_config import get_logger
from schemas.provider import (
    ChatCompletionRequest,
    ChatCompletionResponse,
    EmbeddingRequest,
    EmbeddingResponse,
    ProviderChoice,
    TokenUsage,
)
from services.providers.base import BaseProvider, ProviderError

logger = get_logger(__name__)

# ── Cost constants (USD per 1 000 tokens) – adjust when Fireworks updates pricing ──
_PROMPT_COST_PER_1K = 0.0009
_COMPLETION_COST_PER_1K = 0.0009


def _compute_cost(prompt_tokens: int, completion_tokens: int) -> float:
    return (
        prompt_tokens * _PROMPT_COST_PER_1K / 1000
        + completion_tokens * _COMPLETION_COST_PER_1K / 1000
    )


def _is_retryable(exc: Exception) -> bool:
    if isinstance(exc, ProviderError):
        return exc.retryable
    if isinstance(exc, httpx.TimeoutException):
        return True
    if isinstance(exc, httpx.NetworkError):
        return True
    return False


def _extract_reasoning_trace(body: Dict[str, Any], choice: Dict[str, Any], message: Dict[str, Any]) -> Optional[str]:
    """Return only reasoning text explicitly supplied by the provider."""
    candidates = (
        message.get("reasoning_content"),
        message.get("reasoning"),
        choice.get("reasoning_content"),
        choice.get("reasoning"),
        body.get("reasoning_content"),
        body.get("reasoning"),
    )
    for value in candidates:
        if value is None:
            continue
        if isinstance(value, str):
            return value
        return json.dumps(value, ensure_ascii=False)
    return None


class FireworksProvider(BaseProvider):
    """Adapter for the Fireworks AI inference API."""

    provider_name: str = "fireworks"

    def __init__(self) -> None:
        self._base_url = settings.FIREWORKS_API_BASE_URL.rstrip("/")
        self._default_model = settings.FIREWORKS_DEFAULT_MODEL
        self._timeout = httpx.Timeout(
            connect=10.0,
            read=float(settings.FIREWORKS_REQUEST_TIMEOUT),
            write=30.0,
            pool=5.0,
        )
        # HTTP client is created lazily so it can be shared across requests
        self._client: Optional[httpx.AsyncClient] = None

    def _get_client(self) -> httpx.AsyncClient:
        if not settings.FIREWORKS_API_KEY:
            raise ProviderError(
                message=(
                    "AI inference is not configured. Add FIREWORKS_API_KEY "
                    "before submitting tasks that require model execution."
                ),
                provider=self.provider_name,
                retryable=False,
            )
        if self._client is None or self._client.is_closed:
            self._client = httpx.AsyncClient(
                base_url=self._base_url,
                timeout=self._timeout,
                http2=True,
                headers={
                    "Authorization": f"Bearer {settings.FIREWORKS_API_KEY}",
                    "Accept": "application/json",
                    "Content-Type": "application/json",
                },
                limits=httpx.Limits(
                    max_keepalive_connections=20,
                    max_connections=40,
                    keepalive_expiry=30,
                ),
            )
        return self._client

    async def close(self) -> None:
        """Release the underlying HTTP connection pool."""
        if self._client and not self._client.is_closed:
            await self._client.aclose()

    def _build_payload(self, request: ChatCompletionRequest) -> Dict[str, Any]:
        payload: Dict[str, Any] = {
            "model": request.model or self._default_model,
            "max_tokens": request.max_tokens or settings.FIREWORKS_MAX_TOKENS,
            "messages": [m.model_dump(exclude_none=True) for m in request.messages],
            "top_k": request.top_k if request.top_k is not None else settings.FIREWORKS_TOP_K,
            "presence_penalty": (
                request.presence_penalty
                if request.presence_penalty is not None
                else settings.FIREWORKS_PRESENCE_PENALTY
            ),
            "frequency_penalty": (
                request.frequency_penalty
                if request.frequency_penalty is not None
                else settings.FIREWORKS_FREQUENCY_PENALTY
            ),
            "reasoning_effort": (
                request.reasoning_effort or settings.FIREWORKS_REASONING_EFFORT
            ),
            "reasoning_history": (
                request.reasoning_history or settings.FIREWORKS_REASONING_HISTORY
            ),
        }
        if request.temperature is not None:
            payload["temperature"] = request.temperature
        if request.top_p is not None:
            payload["top_p"] = request.top_p
        if request.stop:
            payload["stop"] = request.stop
        if request.stream:
            payload["stream"] = True
        if request.response_format:
            payload["response_format"] = request.response_format
        if request.tools:
            payload["tools"] = request.tools
        if request.tool_choice is not None:
            payload["tool_choice"] = request.tool_choice
        return payload

    def _parse_error(self, response: httpx.Response) -> ProviderError:
        retryable = response.status_code in (429, 500, 502, 503, 504)
        try:
            body = response.json()
            message = body.get("error", {}).get("message", response.text)
        except Exception:
            message = response.text or f"HTTP {response.status_code}"
        return ProviderError(
            message=message,
            provider=self.provider_name,
            status_code=response.status_code,
            retryable=retryable,
        )

    @retry(
        retry=retry_if_exception(_is_retryable),
        stop=stop_after_attempt(settings.FIREWORKS_MAX_RETRIES),
        wait=wait_exponential(
            min=settings.FIREWORKS_RETRY_MIN_WAIT,
            max=settings.FIREWORKS_RETRY_MAX_WAIT,
        ),
        reraise=True,
    )
    async def chat_completion(
        self, request: ChatCompletionRequest
    ) -> ChatCompletionResponse:
        payload = self._build_payload(request)
        client = self._get_client()

        start = time.monotonic()
        try:
            response = await client.post("/chat/completions", json=payload)
        except httpx.TimeoutException as exc:
            raise ProviderError(
                message="Request timed out",
                provider=self.provider_name,
                retryable=True,
                original=exc,
            ) from exc
        except httpx.NetworkError as exc:
            raise ProviderError(
                message=f"Network error: {exc}",
                provider=self.provider_name,
                retryable=True,
                original=exc,
            ) from exc

        elapsed = time.monotonic() - start

        if response.status_code != 200:
            raise self._parse_error(response)

        body = response.json()
        choice = body["choices"][0]
        message = choice["message"]
        content: str = message.get("content") or ""
        reasoning_trace = _extract_reasoning_trace(body, choice, message)
        finish_reason: str = choice.get("finish_reason", "stop")

        raw_usage = body.get("usage", {})
        prompt_tokens = int(raw_usage.get("prompt_tokens", 0))
        completion_tokens = int(raw_usage.get("completion_tokens", 0))
        usage = TokenUsage(
            prompt_tokens=prompt_tokens,
            completion_tokens=completion_tokens,
            total_tokens=prompt_tokens + completion_tokens,
            cost_usd=_compute_cost(prompt_tokens, completion_tokens),
        )

        # Parse structured output if response_format was requested
        structured: Optional[Dict[str, Any]] = None
        if request.response_format and content:
            try:
                structured = json.loads(content)
            except json.JSONDecodeError:
                logger.warning(
                    "Model returned non-JSON content despite response_format",
                    model=payload["model"],
                )

        # Tool calls
        tool_calls = message.get("tool_calls")

        logger.debug(
            "Fireworks chat completion",
            model=payload["model"],
            prompt_tokens=prompt_tokens,
            completion_tokens=completion_tokens,
            elapsed_ms=int(elapsed * 1000),
            finish_reason=finish_reason,
        )

        return ChatCompletionResponse(
            content=content,
            reasoning_trace=reasoning_trace,
            finish_reason=finish_reason,
            usage=usage,
            provider_choice=ProviderChoice(
                provider=self.provider_name,
                model=payload["model"],
                routing_reason="default_provider",
                fallback=False,
            ),
            model_response_id=body.get("id"),
            structured_output=structured,
            tool_calls=tool_calls,
        )

    async def chat_completion_stream(
        self, request: ChatCompletionRequest
    ) -> AsyncIterator[str]:
        """Stream chat completion tokens as they arrive from Fireworks."""
        req = request.model_copy(update={"stream": True})
        payload = self._build_payload(req)
        client = self._get_client()

        async with client.stream("POST", "/chat/completions", json=payload) as response:
            if response.status_code != 200:
                content_bytes = await response.aread()
                retryable = response.status_code in (429, 500, 502, 503, 504)
                raise ProviderError(
                    message=content_bytes.decode("utf-8", errors="replace"),
                    provider=self.provider_name,
                    status_code=response.status_code,
                    retryable=retryable,
                )
            async for line in response.aiter_lines():
                line = line.strip()
                if not line or not line.startswith("data:"):
                    continue
                data_str = line[len("data:"):].strip()
                if data_str == "[DONE]":
                    break
                try:
                    data = json.loads(data_str)
                except json.JSONDecodeError:
                    continue
                delta = data["choices"][0].get("delta", {})
                chunk = delta.get("content", "")
                if chunk:
                    yield chunk

    async def embeddings(self, request: EmbeddingRequest) -> EmbeddingResponse:
        """
        Generate embeddings via Fireworks embeddings endpoint.

        Falls back to the nomic-embed-text model which is available on Fireworks.
        """
        model = request.model or "nomic-ai/nomic-embed-text-v1.5"
        inputs: list[str] = (
            [request.input] if isinstance(request.input, str) else request.input
        )
        client = self._get_client()
        payload = {"model": model, "input": inputs}
        response = await client.post("/embeddings", json=payload)
        if response.status_code != 200:
            raise self._parse_error(response)
        body = response.json()
        embeddings = [item["embedding"] for item in body["data"]]
        raw_usage = body.get("usage", {})
        prompt_tokens = int(raw_usage.get("prompt_tokens", 0))
        usage = TokenUsage(
            prompt_tokens=prompt_tokens,
            completion_tokens=0,
            total_tokens=prompt_tokens,
        )
        return EmbeddingResponse(
            embeddings=embeddings,
            usage=usage,
            provider_choice=ProviderChoice(
                provider=self.provider_name,
                model=model,
                routing_reason="embedding_request",
                fallback=False,
            ),
        )

    async def check_health(self) -> bool:
        try:
            client = self._get_client()
            response = await client.get("/models", timeout=5.0)
            return response.status_code == 200
        except Exception as exc:
            logger.warning("Fireworks health check failed", error=str(exc))
            return False
