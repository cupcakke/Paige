"""
AgentOS – FastAPI application entry point.

Creates and configures the FastAPI app with all routers, middleware,
CORS, OpenAPI metadata, startup/shutdown event handlers, and metrics.
"""

from __future__ import annotations

import time
import uuid
from contextlib import asynccontextmanager
from pathlib import Path
from typing import AsyncGenerator

from fastapi import FastAPI, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response as FastAPIResponse
from fastapi.staticfiles import StaticFiles
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST

from api.routers import artifacts, capabilities, health, tasks, users, websocket
from core.config import settings
from core.database import check_db_health, dispose_engine
from core.logging_config import configure_logging, get_logger, set_correlation_id
from core.redis_client import check_redis_health, close_redis
from core.storage import check_storage_health, ensure_bucket
from services.providers.base import ProviderError

logger = get_logger(__name__)

# ── Prometheus metrics ────────────────────────────────────────────────────────
_request_counter = Counter(
    "agentos_http_requests_total",
    "Total HTTP requests",
    ["method", "path", "status_code"],
)
_request_latency = Histogram(
    "agentos_http_request_duration_seconds",
    "HTTP request latency",
    ["method", "path"],
)


# ── Lifespan ──────────────────────────────────────────────────────────────────

@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncGenerator[None, None]:
    """Manage application startup and shutdown."""
    configure_logging(
        log_level=settings.APP_LOG_LEVEL,
        json_logs=settings.is_production,
    )
    logger.info(
        "AgentOS starting up",
        env=settings.APP_ENV,
        version="1.0.0",
    )

    # ── Startup checks ────────────────────────────────────────────────────────
    if not await check_db_health():
        logger.critical("Database is not reachable; aborting startup.")
        raise RuntimeError("Database health check failed at startup.")

    if settings.redis_enabled and not await check_redis_health():
        logger.critical("Redis is not reachable; aborting startup.")
        raise RuntimeError("Redis health check failed at startup.")

    # Ensure S3 buckets exist
    if settings.object_storage_enabled:
        for bucket in (
            settings.MINIO_ARTIFACTS_BUCKET,
            settings.MINIO_PLANS_BUCKET,
            settings.MINIO_INPUTS_BUCKET,
        ):
            try:
                await ensure_bucket(bucket)
            except Exception as exc:
                logger.warning("Could not ensure S3 bucket", bucket=bucket, error=str(exc))

    # Create sandbox working directory
    import os
    os.makedirs(settings.SANDBOX_WORKDIR, exist_ok=True)

    logger.info("AgentOS startup complete")
    yield

    # ── Shutdown ──────────────────────────────────────────────────────────────
    logger.info("AgentOS shutting down")
    await dispose_engine()
    await close_redis()
    logger.info("AgentOS shutdown complete")


# ── Application factory ────────────────────────────────────────────────────────

def create_app() -> FastAPI:
    app = FastAPI(
        title="AgentOS",
        description=(
            "Autonomous multi-agent orchestration platform. "
            "Accepts natural-language tasks and executes them as durable "
            "multi-step workflows using specialised AI workers."
        ),
        version="1.0.0",
        docs_url="/docs" if not settings.is_production else None,
        redoc_url="/redoc" if not settings.is_production else None,
        openapi_url="/openapi.json" if not settings.is_production else None,
        lifespan=lifespan,
    )

    # ── CORS ──────────────────────────────────────────────────────────────────
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins_list,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
        expose_headers=["X-Request-ID", "X-Correlation-ID"],
    )

    # ── GZip ──────────────────────────────────────────────────────────────────
    app.add_middleware(GZipMiddleware, minimum_size=1024)

    # ── Request ID / correlation middleware ───────────────────────────────────
    @app.middleware("http")
    async def request_id_middleware(request: Request, call_next):
        request_id = request.headers.get("X-Request-ID") or uuid.uuid4().hex
        correlation_id = request.headers.get("X-Correlation-ID") or request_id
        set_correlation_id(correlation_id)

        start = time.monotonic()
        response: Response = await call_next(request)
        elapsed = time.monotonic() - start

        response.headers["X-Request-ID"] = request_id
        response.headers["X-Correlation-ID"] = correlation_id

        path = request.url.path
        _request_counter.labels(
            method=request.method,
            path=path,
            status_code=str(response.status_code),
        ).inc()
        _request_latency.labels(method=request.method, path=path).observe(elapsed)

        logger.info(
            "HTTP request",
            method=request.method,
            path=path,
            status_code=response.status_code,
            elapsed_ms=round(elapsed * 1000, 1),
        )

        return response

    # ── Exception handlers ────────────────────────────────────────────────────

    @app.exception_handler(ProviderError)
    async def provider_error_handler(request: Request, exc: ProviderError):
        status_code = exc.status_code or 502
        return JSONResponse(
            status_code=status_code,
            content={
                "success": False,
                "errors": [
                    {
                        "code": "PROVIDER_ERROR",
                        "message": str(exc),
                        "metadata": {
                            "provider": exc.provider,
                            "retryable": exc.retryable,
                        },
                    }
                ],
            },
        )

    @app.exception_handler(ValueError)
    async def value_error_handler(request: Request, exc: ValueError):
        return JSONResponse(
            status_code=400,
            content={
                "success": False,
                "errors": [{"code": "VALIDATION_ERROR", "message": str(exc)}],
            },
        )

    # ── Metrics endpoint ──────────────────────────────────────────────────────
    @app.get("/metrics", include_in_schema=False)
    async def metrics():
        return Response(
            content=generate_latest(),
            media_type=CONTENT_TYPE_LATEST,
        )

    # ── Routers ───────────────────────────────────────────────────────────────
    app.include_router(health.router)
    app.include_router(users.router)
    app.include_router(tasks.router, prefix="/api/v1")
    app.include_router(artifacts.router, prefix="/api/v1")
    app.include_router(capabilities.router, prefix="/api/v1")
    app.include_router(websocket.router)

    frontend_path = Path(__file__).resolve().parents[2] / "index.html"
    static_path = frontend_path.parent / "static"
    if static_path.is_dir():
        app.mount("/static", StaticFiles(directory=static_path), name="static")

    @app.get("/sw.js", include_in_schema=False)
    async def service_worker() -> FastAPIResponse:
        """Disable stale client-side caches when no service worker is bundled."""
        return FastAPIResponse(
            content="self.addEventListener('install', event => self.skipWaiting());"
            "self.addEventListener('activate', event => self.registration.unregister());",
            media_type="application/javascript",
            headers={"Cache-Control": "no-store"},
        )

    @app.get("/", include_in_schema=False)
    async def frontend() -> FileResponse:
        """Serve the production browser client from the project root."""
        if not frontend_path.is_file():
            raise RuntimeError(f"Frontend client is missing: {frontend_path}")
        return FileResponse(
            frontend_path,
            media_type="text/html",
            headers={"Cache-Control": "no-store"},
        )

    return app


app: FastAPI = create_app()
