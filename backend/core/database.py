"""
AgentOS – Async SQLAlchemy database engine, session factory, and base model.
"""

from __future__ import annotations

import contextlib
from typing import AsyncGenerator

from sqlalchemy import event, text
from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)
from sqlalchemy.orm import DeclarativeBase, MappedColumn
from sqlalchemy.pool import NullPool

from core.config import settings
from core.logging_config import get_logger

logger = get_logger(__name__)


def _make_engine() -> AsyncEngine:
    kwargs: dict = {
        "echo": settings.APP_DEBUG,
        "future": True,
        "pool_pre_ping": True,
    }
    if settings.is_test:
        # Use NullPool for tests so each test gets a clean connection
        kwargs["poolclass"] = NullPool
    else:
        kwargs["pool_size"] = settings.DATABASE_POOL_SIZE
        kwargs["max_overflow"] = settings.DATABASE_MAX_OVERFLOW
        kwargs["pool_timeout"] = settings.DATABASE_POOL_TIMEOUT
        kwargs["pool_recycle"] = settings.DATABASE_POOL_RECYCLE

    engine = create_async_engine(settings.async_database_url, **kwargs)

    @event.listens_for(engine.sync_engine, "connect")
    def _set_postgres_pragmas(dbapi_conn, _connection_record):
        """Apply session-level PG settings for every new connection."""
        cursor = dbapi_conn.cursor()
        try:
            cursor.execute("SET timezone = 'UTC'")
            cursor.execute("SET statement_timeout = '60s'")
            cursor.execute("SET lock_timeout = '10s'")
        finally:
            cursor.close()

    return engine


engine: AsyncEngine = _make_engine()

AsyncSessionLocal: async_sessionmaker[AsyncSession] = async_sessionmaker(
    bind=engine,
    class_=AsyncSession,
    expire_on_commit=False,
    autoflush=False,
    autocommit=False,
)


class Base(DeclarativeBase):
    """Shared declarative base for all ORM models."""

    pass


async def get_db() -> AsyncGenerator[AsyncSession, None]:
    """FastAPI dependency that yields a transactional AsyncSession."""
    async with AsyncSessionLocal() as session:
        try:
            yield session
            await session.commit()
        except Exception:
            await session.rollback()
            raise
        finally:
            await session.close()


@contextlib.asynccontextmanager
async def get_db_context() -> AsyncGenerator[AsyncSession, None]:
    """Context manager version for use outside FastAPI dependency injection."""
    async with AsyncSessionLocal() as session:
        try:
            yield session
            await session.commit()
        except Exception:
            await session.rollback()
            raise
        finally:
            await session.close()


async def check_db_health() -> bool:
    """Return True if the database is reachable and responsive."""
    try:
        async with AsyncSessionLocal() as session:
            await session.execute(text("SELECT 1"))
        return True
    except Exception as exc:
        logger.error("Database health check failed", error=str(exc))
        return False


async def dispose_engine() -> None:
    """Dispose the engine connection pool (called on application shutdown)."""
    await engine.dispose()
    logger.info("Database engine disposed")
