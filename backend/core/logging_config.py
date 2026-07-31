"""
AgentOS – Structured logging configuration using structlog.

All log records are emitted as JSON in production and as coloured console
output in development.  Every record carries the service name, environment,
and a correlation_id when one is present in the current context variable.
"""

from __future__ import annotations

import logging
import sys
from contextvars import ContextVar
from typing import Any, Dict, Optional

import structlog
from structlog.types import EventDict, WrappedLogger

# Context variable that holds the current request / task correlation id
correlation_id_var: ContextVar[Optional[str]] = ContextVar(
    "correlation_id", default=None
)


def _add_correlation_id(
    _logger: WrappedLogger, _method: str, event_dict: EventDict
) -> EventDict:
    """Inject correlation_id from context into every log record."""
    cid = correlation_id_var.get()
    if cid:
        event_dict["correlation_id"] = cid
    return event_dict


def _add_service_info(
    _logger: WrappedLogger, _method: str, event_dict: EventDict
) -> EventDict:
    """Inject static service metadata into every log record."""
    from core.config import settings  # late import to avoid circular dependency

    event_dict.setdefault("service", settings.APP_NAME.lower())
    event_dict.setdefault("env", settings.APP_ENV)
    return event_dict


def configure_logging(log_level: str = "info", json_logs: bool = True) -> None:
    """
    Configure structlog and stdlib logging for the entire application.

    Call this once at application startup (before any imports that log).
    """
    level = getattr(logging, log_level.upper(), logging.INFO)

    # ── Shared processors ────────────────────────────────────────────────────
    shared_processors: list[Any] = [
        structlog.contextvars.merge_contextvars,
        _add_correlation_id,
        _add_service_info,
        structlog.stdlib.add_log_level,
        structlog.stdlib.add_logger_name,
        structlog.processors.TimeStamper(fmt="iso", utc=True),
        structlog.processors.StackInfoRenderer(),
        structlog.processors.format_exc_info,
    ]

    if json_logs:
        # Production: JSON output to stdout
        renderer: Any = structlog.processors.JSONRenderer()
    else:
        # Development: coloured key=value output
        renderer = structlog.dev.ConsoleRenderer(colors=True)

    structlog.configure(
        processors=shared_processors
        + [
            structlog.stdlib.ProcessorFormatter.wrap_for_formatter,
        ],
        wrapper_class=structlog.make_filtering_bound_logger(level),
        context_class=dict,
        logger_factory=structlog.stdlib.LoggerFactory(),
        cache_logger_on_first_use=True,
    )

    formatter = structlog.stdlib.ProcessorFormatter(
        foreign_pre_chain=shared_processors,
        processors=[
            structlog.stdlib.ProcessorFormatter.remove_processors_meta,
            renderer,
        ],
    )

    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(formatter)

    root_logger = logging.getLogger()
    root_logger.handlers = [handler]
    root_logger.setLevel(level)

    # Quiet down overly verbose third-party loggers
    for noisy in (
        "uvicorn.access",
        "sqlalchemy.engine",
        "asyncio",
        "botocore",
        "boto3",
        "s3transfer",
        "urllib3",
    ):
        logging.getLogger(noisy).setLevel(logging.WARNING)


def get_logger(name: str) -> structlog.stdlib.BoundLogger:
    """Return a bound structlog logger for the given module name."""
    return structlog.get_logger(name)


def set_correlation_id(cid: str) -> None:
    """Set the correlation id for the current async context."""
    correlation_id_var.set(cid)
    structlog.contextvars.bind_contextvars(correlation_id=cid)


def clear_correlation_id() -> None:
    """Clear the correlation id from the current async context."""
    correlation_id_var.set(None)
    structlog.contextvars.unbind_contextvars("correlation_id")
