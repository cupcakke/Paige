"""
Tests for the model provider adapters.

These tests mock the HTTP client to avoid making real API calls.
"""

from __future__ import annotations

import json
import uuid
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
import pytest_asyncio

from schemas.provider import (
    ChatCompletionRequest,
    ChatMessage,
    EmbeddingRequest,
)
from services.providers.fireworks import FireworksProvider


def _mock_chat_response(content: str = "Hello!", tokens: int = 10) -> MagicMock:
    """Build a mock httpx Response for a successful chat completion."""
    body = {
        "id": "cmpl-test-123",
        "choices": [
            {
                "message": {"content": content, "role": "assistant"},
                "finish_reason": "stop",
            }
        ],
        "usage": {
            "prompt_tokens": tokens // 2,
            "completion_tokens": tokens // 2,
        },
    }
    response = MagicMock()
    response.status_code = 200
    response.json.return_value = body
    return response


def _mock_error_response(status_code: int, message: str) -> MagicMock:
    response = MagicMock()
    response.status_code = status_code
    response.text = message
    response.json.return_value = {"error": {"message": message}}
    return response


class TestFireworksProvider:
    @pytest.fixture
    def provider(self):
        return FireworksProvider()

    @pytest.mark.asyncio
    async def test_chat_completion_success(self, provider: FireworksProvider):
        mock_response = _mock_chat_response("Test response", tokens=20)

        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.post = AsyncMock(return_value=mock_response)
            mock_client_factory.return_value = mock_client

            request = ChatCompletionRequest(
                messages=[ChatMessage(role="user", content="Hello")]
            )
            result = await provider.chat_completion(request)

        assert result.content == "Test response"
        assert result.finish_reason == "stop"
        assert result.usage.total_tokens == 20
        assert result.provider_choice.provider == "fireworks"
        assert result.usage.cost_usd is not None
        assert result.usage.cost_usd >= 0

    @pytest.mark.asyncio
    async def test_chat_completion_builds_correct_payload(self, provider: FireworksProvider):
        mock_response = _mock_chat_response()
        captured_payload = {}

        async def capture_post(url, json=None, **kwargs):
            captured_payload.update(json or {})
            return mock_response

        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.post = capture_post
            mock_client_factory.return_value = mock_client

            request = ChatCompletionRequest(
                messages=[ChatMessage(role="user", content="test")],
                temperature=0.5,
                max_tokens=512,
            )
            await provider.chat_completion(request)

        assert "model" in captured_payload
        assert captured_payload["temperature"] == 0.5
        assert captured_payload["max_tokens"] == 512
        assert "messages" in captured_payload
        assert len(captured_payload["messages"]) == 1

    @pytest.mark.asyncio
    async def test_chat_completion_structured_output_parsed(self, provider: FireworksProvider):
        json_content = '{"key": "value", "number": 42}'
        mock_response = _mock_chat_response(content=json_content)

        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.post = AsyncMock(return_value=mock_response)
            mock_client_factory.return_value = mock_client

            request = ChatCompletionRequest(
                messages=[ChatMessage(role="user", content="test")],
                response_format={"type": "json_object"},
            )
            result = await provider.chat_completion(request)

        assert result.structured_output is not None
        assert result.structured_output["key"] == "value"
        assert result.structured_output["number"] == 42

    @pytest.mark.asyncio
    async def test_chat_completion_http_error_raises_provider_error(self, provider: FireworksProvider):
        from services.providers.base import ProviderError

        error_response = _mock_error_response(429, "Rate limit exceeded")

        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.post = AsyncMock(return_value=error_response)
            mock_client_factory.return_value = mock_client

            request = ChatCompletionRequest(
                messages=[ChatMessage(role="user", content="test")]
            )
            with pytest.raises(ProviderError) as exc_info:
                await provider.chat_completion(request)

        assert exc_info.value.status_code == 429
        assert exc_info.value.retryable is True
        assert exc_info.value.provider == "fireworks"

    @pytest.mark.asyncio
    async def test_health_check_success(self, provider: FireworksProvider):
        mock_response = MagicMock()
        mock_response.status_code = 200

        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.get = AsyncMock(return_value=mock_response)
            mock_client_factory.return_value = mock_client

            result = await provider.check_health()

        assert result is True

    @pytest.mark.asyncio
    async def test_health_check_failure(self, provider: FireworksProvider):
        with patch.object(provider, "_get_client") as mock_client_factory:
            mock_client = AsyncMock()
            mock_client.get = AsyncMock(side_effect=Exception("connection refused"))
            mock_client_factory.return_value = mock_client

            result = await provider.check_health()

        assert result is False
