"""
AgentOS – Central configuration via pydantic-settings.

Every setting is read from environment variables (or a .env file during
development).  No default value contains a secret; secrets MUST be supplied
through the environment.
"""

from __future__ import annotations

import os
from functools import lru_cache
from typing import List, Optional

from pydantic import AnyHttpUrl, Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class AppSettings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )

    # ── Application ──────────────────────────────────────────────────────────
    APP_NAME: str = "AgentOS"
    APP_ENV: str = "development"
    APP_DEBUG: bool = False
    APP_SECRET_KEY: str = Field(..., min_length=32)
    APP_HOST: str = "0.0.0.0"
    APP_PORT: int = 8000
    APP_WORKERS: int = 4
    APP_LOG_LEVEL: str = "info"
    APP_CORS_ORIGINS: str = "http://localhost:3000"

    @property
    def cors_origins_list(self) -> List[str]:
        return [o.strip() for o in self.APP_CORS_ORIGINS.split(",") if o.strip()]

    # ── Authentication ────────────────────────────────────────────────────────
    JWT_SECRET_KEY: str = Field(..., min_length=32)
    JWT_ALGORITHM: str = "HS256"
    JWT_ACCESS_TOKEN_EXPIRE_MINUTES: int = 60
    JWT_REFRESH_TOKEN_EXPIRE_DAYS: int = 30

    # ── PostgreSQL ────────────────────────────────────────────────────────────
    DATABASE_URL: str = Field(...)
    DATABASE_URL_SYNC: str = Field(...)
    DATABASE_POOL_SIZE: int = 20
    DATABASE_MAX_OVERFLOW: int = 40
    DATABASE_POOL_TIMEOUT: int = 30
    DATABASE_POOL_RECYCLE: int = 1800

    # ── Redis ─────────────────────────────────────────────────────────────────
    REDIS_URL: str = Field(...)
    REDIS_MAX_CONNECTIONS: int = 50

    # ── Celery ────────────────────────────────────────────────────────────────
    CELERY_BROKER_URL: str = Field(...)
    CELERY_RESULT_BACKEND: str = Field(...)
    CELERY_TASK_SOFT_TIME_LIMIT: int = 3600
    CELERY_TASK_TIME_LIMIT: int = 7200
    CELERY_WORKER_MAX_TASKS_PER_CHILD: int = 100
    CELERY_WORKER_PREFETCH_MULTIPLIER: int = 1

    # ── S3 / MinIO ────────────────────────────────────────────────────────────
    S3_ENDPOINT_URL: str = Field(...)
    S3_ACCESS_KEY_ID: str = Field(...)
    S3_SECRET_ACCESS_KEY: str = Field(...)
    S3_REGION: str = "us-east-1"
    S3_USE_SSL: bool = False
    MINIO_ARTIFACTS_BUCKET: str = "agentos-artifacts"
    MINIO_PLANS_BUCKET: str = "agentos-plans"
    MINIO_INPUTS_BUCKET: str = "agentos-inputs"
    ARTIFACT_URL_EXPIRY_SECONDS: int = 3600
    MAX_UPLOAD_SIZE_BYTES: int = 100 * 1024 * 1024  # 100 MB

    # ── Fireworks AI ──────────────────────────────────────────────────────────
    FIREWORKS_API_KEY: str = Field(...)
    FIREWORKS_API_BASE_URL: str = "https://api.fireworks.ai/inference/v1"
    FIREWORKS_DEFAULT_MODEL: str = "accounts/fireworks/models/glm-5p2"
    FIREWORKS_MAX_TOKENS: int = 16384
    FIREWORKS_TOP_K: int = 40
    FIREWORKS_TEMPERATURE: float = 0.7
    FIREWORKS_PRESENCE_PENALTY: float = 0.0
    FIREWORKS_FREQUENCY_PENALTY: float = 0.0
    FIREWORKS_REASONING_EFFORT: str = "max"
    FIREWORKS_REASONING_HISTORY: str = "preserved"
    FIREWORKS_REQUEST_TIMEOUT: int = 120
    FIREWORKS_MAX_RETRIES: int = 3
    FIREWORKS_RETRY_MIN_WAIT: int = 1
    FIREWORKS_RETRY_MAX_WAIT: int = 30

    # ── Rate Limits ───────────────────────────────────────────────────────────
    RATE_LIMIT_REQUESTS_PER_MINUTE: int = 60
    RATE_LIMIT_UPLOADS_PER_HOUR: int = 20
    RATE_LIMIT_TASKS_PER_HOUR: int = 30

    # ── Sandbox ───────────────────────────────────────────────────────────────
    SANDBOX_CPU_LIMIT: float = 2.0
    SANDBOX_MEMORY_LIMIT_MB: int = 512
    SANDBOX_DISK_QUOTA_MB: int = 256
    SANDBOX_WALL_CLOCK_TIMEOUT_SECONDS: int = 120
    SANDBOX_PROCESS_LIMIT: int = 32
    SANDBOX_NETWORK_POLICY: str = "none"
    SANDBOX_BASE_IMAGE: str = "python:3.11-slim"
    SANDBOX_WORKDIR: str = "/tmp/agentos_sandbox"

    # ── Budget defaults ───────────────────────────────────────────────────────
    DEFAULT_MAX_COST_USD: float = 5.00
    DEFAULT_MAX_LATENCY_SECONDS: int = 300
    DEFAULT_MAX_RETRIES: int = 3
    DEFAULT_MAX_REPAIR_ATTEMPTS: int = 2

    # ── Orchestrator ──────────────────────────────────────────────────────────
    ORCHESTRATOR_GLOBAL_CONCURRENCY: int = 32
    ORCHESTRATOR_TENANT_CONCURRENCY: int = 8
    ORCHESTRATOR_TASK_CONCURRENCY: int = 4
    ORCHESTRATOR_CODE_EXEC_CONCURRENCY: int = 4
    ORCHESTRATOR_BROWSER_CONCURRENCY: int = 2

    # ── Telemetry ─────────────────────────────────────────────────────────────
    OTEL_ENABLED: bool = False
    OTEL_EXPORTER_OTLP_ENDPOINT: str = "http://localhost:4317"
    OTEL_SERVICE_NAME: str = "agentos-backend"

    # ── Playwright / Browser ──────────────────────────────────────────────────
    PLAYWRIGHT_BROWSERS_PATH: str = "/ms-playwright"
    BROWSER_MAX_NAVIGATION_TIMEOUT_MS: int = 30000
    BROWSER_MAX_PAGES_PER_SESSION: int = 5

    @field_validator("APP_ENV")
    @classmethod
    def validate_env(cls, v: str) -> str:
        if v not in ("development", "staging", "production", "test"):
            raise ValueError(f"APP_ENV must be one of development/staging/production/test, got: {v}")
        return v

    @field_validator("APP_LOG_LEVEL")
    @classmethod
    def validate_log_level(cls, v: str) -> str:
        allowed = {"debug", "info", "warning", "error", "critical"}
        if v.lower() not in allowed:
            raise ValueError(f"APP_LOG_LEVEL must be one of {allowed}, got: {v}")
        return v.lower()

    @property
    def is_production(self) -> bool:
        return self.APP_ENV == "production"

    @property
    def is_development(self) -> bool:
        return self.APP_ENV == "development"

    @property
    def is_test(self) -> bool:
        return self.APP_ENV == "test"


@lru_cache(maxsize=1)
def get_settings() -> AppSettings:
    """Return the singleton settings instance."""
    return AppSettings()


settings: AppSettings = get_settings()
