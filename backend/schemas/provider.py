"""
AgentOS – Model provider interface schemas.
"""

from __future__ import annotations

from typing import Any, Dict, List, Optional, Union

from pydantic import BaseModel, ConfigDict, Field


class ChatMessage(BaseModel):
    role: str = Field(..., pattern="^(system|user|assistant|tool)$")
    content: Union[str, List[Dict[str, Any]]]
    name: Optional[str] = None
    tool_call_id: Optional[str] = None


class TokenUsage(BaseModel):
    prompt_tokens: int = 0
    completion_tokens: int = 0
    total_tokens: int = 0
    cost_usd: Optional[float] = None


class ProviderChoice(BaseModel):
    """Records which model/provider was used and why."""

    provider: str
    model: str
    routing_reason: str
    fallback: bool = False


class ChatCompletionRequest(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)

    messages: List[ChatMessage]
    model: Optional[str] = None
    max_tokens: Optional[int] = None
    temperature: Optional[float] = Field(None, ge=0.0, le=2.0)
    top_k: Optional[int] = Field(None, ge=1, le=100)
    top_p: Optional[float] = Field(None, ge=0.0, le=1.0)
    presence_penalty: Optional[float] = Field(None, ge=-2.0, le=2.0)
    frequency_penalty: Optional[float] = Field(None, ge=-2.0, le=2.0)
    stop: Optional[List[str]] = None
    stream: bool = False
    # Fireworks-specific reasoning parameters
    reasoning_effort: Optional[str] = Field(
        None, pattern="^(none|low|medium|high|max)$"
    )
    reasoning_history: Optional[str] = Field(
        None, pattern="^(none|last|preserved)$"
    )
    # JSON Schema for structured output
    response_format: Optional[Dict[str, Any]] = None
    # Tool / function definitions
    tools: Optional[List[Dict[str, Any]]] = None
    tool_choice: Optional[Union[str, Dict[str, Any]]] = None


class ChatCompletionResponse(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)

    content: str
    reasoning_trace: Optional[str] = None
    finish_reason: str
    usage: TokenUsage
    provider_choice: ProviderChoice
    model_response_id: Optional[str] = None
    # Parsed structured output (when response_format was requested)
    structured_output: Optional[Dict[str, Any]] = None
    # Tool calls requested by the model
    tool_calls: Optional[List[Dict[str, Any]]] = None


class EmbeddingRequest(BaseModel):
    input: Union[str, List[str]]
    model: Optional[str] = None


class EmbeddingResponse(BaseModel):
    embeddings: List[List[float]]
    usage: TokenUsage
    provider_choice: ProviderChoice
