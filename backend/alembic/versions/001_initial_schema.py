"""Initial schema – all AgentOS tables.

Revision ID: 001
Create Date: 2026-07-30
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision: str = "001"
down_revision: str | None = None
branch_labels: str | None = None
depends_on: str | None = None


def upgrade() -> None:
    # ── tasks ─────────────────────────────────────────────────────────────────
    op.create_table(
        "tasks",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("short_id", sa.String(26), nullable=False),
        sa.Column("title", sa.String(500), nullable=False),
        sa.Column("description", sa.Text(), nullable=True),
        sa.Column("status", sa.String(30), nullable=False, server_default="CREATED"),
        sa.Column("task_category", sa.String(60), nullable=True),
        sa.Column("confidence_score", sa.Float(), nullable=True),
        sa.Column("risk_level", sa.String(20), nullable=True),
        sa.Column("required_capabilities", postgresql.ARRAY(sa.String()), nullable=True),
        sa.Column("estimated_cost_usd", sa.Float(), nullable=True),
        sa.Column("estimated_latency_seconds", sa.Integer(), nullable=True),
        sa.Column("execution_tier", sa.String(30), nullable=True),
        sa.Column("input_references", postgresql.JSONB(), nullable=True),
        sa.Column("preferred_output_formats", postgresql.ARRAY(sa.String()), nullable=True),
        sa.Column("max_cost_usd", sa.Float(), nullable=True),
        sa.Column("max_latency_seconds", sa.Integer(), nullable=True),
        sa.Column("max_retries", sa.Integer(), nullable=True),
        sa.Column("max_repair_attempts", sa.Integer(), nullable=True),
        sa.Column("requires_approval", sa.Boolean(), nullable=False, server_default="false"),
        sa.Column("approval_reason", sa.Text(), nullable=True),
        sa.Column("approved_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("actual_cost_usd", sa.Float(), nullable=True),
        sa.Column("total_tokens_used", sa.Integer(), nullable=True),
        sa.Column("execution_context", postgresql.JSONB(), nullable=True),
        sa.Column("final_output_summary", sa.Text(), nullable=True),
        sa.Column("final_manifest", postgresql.JSONB(), nullable=True),
        sa.Column("known_limitations", postgresql.JSONB(), nullable=True),
        sa.Column("correlation_id", sa.String(64), nullable=True),
        sa.Column("retry_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("repair_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column("queued_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("started_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("completed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("failed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("error_code", sa.String(60), nullable=True),
        sa.Column("error_message", sa.Text(), nullable=True),
        sa.Column("error_details", postgresql.JSONB(), nullable=True),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("short_id"),
    )
    op.create_index("ix_tasks_short_id", "tasks", ["short_id"], unique=True)
    op.create_index("ix_tasks_status", "tasks", ["status"])

    # ── subtasks ──────────────────────────────────────────────────────────────
    op.create_table(
        "subtasks",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("task_id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("label", sa.String(200), nullable=False),
        sa.Column("execution_order", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("dependency_ids", postgresql.ARRAY(postgresql.UUID(as_uuid=True)), nullable=True),
        sa.Column("parallel_with_ids", postgresql.ARRAY(postgresql.UUID(as_uuid=True)), nullable=True),
        sa.Column("objective", sa.Text(), nullable=False),
        sa.Column("acceptance_criteria", postgresql.JSONB(), nullable=True),
        sa.Column("inputs", postgresql.JSONB(), nullable=True),
        sa.Column("expected_outputs", postgresql.JSONB(), nullable=True),
        sa.Column("capability_class", sa.String(60), nullable=False),
        sa.Column("worker_config", postgresql.JSONB(), nullable=True),
        sa.Column("max_retries", sa.Integer(), nullable=False, server_default="3"),
        sa.Column("max_time_budget_seconds", sa.Integer(), nullable=False, server_default="300"),
        sa.Column("max_cost_budget_usd", sa.Float(), nullable=False, server_default="1.0"),
        sa.Column("risk_level", sa.String(20), nullable=False, server_default="low"),
        sa.Column("status", sa.String(20), nullable=False, server_default="PENDING"),
        sa.Column("result_key", sa.String(512), nullable=True),
        sa.Column("result_summary", sa.Text(), nullable=True),
        sa.Column("confidence_estimate", sa.Float(), nullable=True),
        sa.Column("validation_notes", postgresql.JSONB(), nullable=True),
        sa.Column("tool_call_records", postgresql.JSONB(), nullable=True),
        sa.Column("resource_usage", postgresql.JSONB(), nullable=True),
        sa.Column("evidence_references", postgresql.JSONB(), nullable=True),
        sa.Column("retry_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("repair_count", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("celery_task_id", sa.String(200), nullable=True),
        sa.Column("worker_type", sa.String(60), nullable=True),
        sa.Column("correlation_id", sa.String(64), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column("queued_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("started_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("completed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("failed_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("elapsed_seconds", sa.Float(), nullable=True),
        sa.Column("error_code", sa.String(60), nullable=True),
        sa.Column("error_message", sa.Text(), nullable=True),
        sa.Column("error_details", postgresql.JSONB(), nullable=True),
        sa.ForeignKeyConstraint(["task_id"], ["tasks.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_subtasks_task_id_status", "subtasks", ["task_id", "status"])
    op.create_index("ix_subtasks_task_id_order", "subtasks", ["task_id", "execution_order"])

    # ── task_events ───────────────────────────────────────────────────────────
    op.create_table(
        "task_events",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("task_id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("subtask_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("event_type", sa.String(60), nullable=False),
        sa.Column("actor_type", sa.String(30), nullable=False),
        sa.Column("actor_id", sa.String(200), nullable=True),
        sa.Column("from_status", sa.String(30), nullable=True),
        sa.Column("to_status", sa.String(30), nullable=True),
        sa.Column("reason", sa.Text(), nullable=True),
        sa.Column("metadata", postgresql.JSONB(), nullable=True),
        sa.Column("correlation_id", sa.String(64), nullable=True),
        sa.Column(
            "occurred_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.ForeignKeyConstraint(["task_id"], ["tasks.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["subtask_id"], ["subtasks.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_task_events_task_id_occurred_at", "task_events", ["task_id", "occurred_at"])
    op.create_index("ix_task_events_correlation_id", "task_events", ["correlation_id"])
    op.create_index("ix_task_events_event_type", "task_events", ["event_type"])

    # ── artifacts ─────────────────────────────────────────────────────────────
    op.create_table(
        "artifacts",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("task_id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("subtask_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("filename", sa.String(500), nullable=False),
        sa.Column("display_name", sa.String(500), nullable=True),
        sa.Column("bucket", sa.String(200), nullable=False),
        sa.Column("storage_key", sa.String(1024), nullable=False),
        sa.Column("content_type", sa.String(200), nullable=False, server_default="application/octet-stream"),
        sa.Column("size_bytes", sa.Integer(), nullable=True),
        sa.Column("sha256_hex", sa.String(64), nullable=True),
        sa.Column("artifact_type", sa.String(60), nullable=False),
        sa.Column("producer", sa.String(100), nullable=True),
        sa.Column("source_url", sa.Text(), nullable=True),
        sa.Column("retrieved_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("confidence", sa.Float(), nullable=True),
        sa.Column("publisher_metadata", postgresql.JSONB(), nullable=True),
        sa.Column("provenance", postgresql.JSONB(), nullable=True),
        sa.Column("is_safe", sa.Boolean(), nullable=True),
        sa.Column("safety_scan_result", postgresql.JSONB(), nullable=True),
        sa.Column("presigned_url", sa.Text(), nullable=True),
        sa.Column("presigned_url_expires_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.ForeignKeyConstraint(["task_id"], ["tasks.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["subtask_id"], ["subtasks.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_artifacts_task_id_created_at", "artifacts", ["task_id", "created_at"])
    op.create_index("ix_artifacts_artifact_type", "artifacts", ["artifact_type"])

    # ── task_plans ────────────────────────────────────────────────────────────
    op.create_table(
        "task_plans",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("task_id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("plan_graph", postgresql.JSONB(), nullable=False),
        sa.Column("plan_document_key", sa.String(1024), nullable=True),
        sa.Column("plan_score", sa.Float(), nullable=True),
        sa.Column("utility_score", sa.Float(), nullable=True),
        sa.Column("reliability_score", sa.Float(), nullable=True),
        sa.Column("cost_score", sa.Float(), nullable=True),
        sa.Column("latency_score", sa.Float(), nullable=True),
        sa.Column("risk_score", sa.Float(), nullable=True),
        sa.Column("confidence_score", sa.Float(), nullable=True),
        sa.Column("alternative_plans", postgresql.JSONB(), nullable=True),
        sa.Column("total_subtasks", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("parallel_groups", sa.Integer(), nullable=True),
        sa.Column("critical_path_length", sa.Integer(), nullable=True),
        sa.Column("completed_subtasks", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("failed_subtasks", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("skipped_subtasks", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("estimated_cost_usd", sa.Float(), nullable=True),
        sa.Column("estimated_latency_seconds", sa.Integer(), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.ForeignKeyConstraint(["task_id"], ["tasks.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("task_id"),
    )

    # ── capability_definitions ────────────────────────────────────────────────
    op.create_table(
        "capability_definitions",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("name", sa.String(100), nullable=False),
        sa.Column("version", sa.String(20), nullable=False, server_default="1.0.0"),
        sa.Column("display_name", sa.String(200), nullable=False),
        sa.Column("description", sa.Text(), nullable=True),
        sa.Column("input_schema", postgresql.JSONB(), nullable=False),
        sa.Column("output_schema", postgresql.JSONB(), nullable=False),
        sa.Column("risk_class", sa.String(20), nullable=False, server_default="low"),
        sa.Column("requires_approval", sa.Boolean(), nullable=False, server_default="false"),
        sa.Column("allowed_network_destinations", postgresql.JSONB(), nullable=True),
        sa.Column("allowed_filesystem_paths", postgresql.JSONB(), nullable=True),
        sa.Column("allowed_package_sources", postgresql.JSONB(), nullable=True),
        sa.Column("permitted_task_categories", postgresql.JSONB(), nullable=True),
        sa.Column("max_concurrent_global", sa.Integer(), nullable=True),
        sa.Column("max_concurrent_per_tenant", sa.Integer(), nullable=True),
        sa.Column("max_concurrent_per_task", sa.Integer(), nullable=True),
        sa.Column("is_active", sa.Boolean(), nullable=False, server_default="true"),
        sa.Column("deprecated", sa.Boolean(), nullable=False, server_default="false"),
        sa.Column("deprecation_message", sa.Text(), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("name", "version", name="uq_capability_name_version"),
    )

    # ── agent_memory_entries ──────────────────────────────────────────────────
    op.create_table(
        "agent_memory_entries",
        sa.Column("id", postgresql.UUID(as_uuid=True), nullable=False),
        sa.Column("source_task_id", postgresql.UUID(as_uuid=True), nullable=True),
        sa.Column("category", sa.String(60), nullable=False),
        sa.Column("title", sa.String(500), nullable=False),
        sa.Column("content", sa.Text(), nullable=False),
        sa.Column("embedding_key", sa.String(512), nullable=True),
        sa.Column("structured_data", postgresql.JSONB(), nullable=True),
        sa.Column("source_type", sa.String(60), nullable=True),
        sa.Column("source_reference", sa.Text(), nullable=True),
        sa.Column("confidence", sa.Float(), nullable=True),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("retention_policy", sa.String(30), nullable=False, server_default="permanent"),
        sa.Column("is_deleted", sa.Boolean(), nullable=False, server_default="false"),
        sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.ForeignKeyConstraint(["source_task_id"], ["tasks.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_memory_created_at", "agent_memory_entries", ["created_at"])
    op.create_index("ix_memory_category", "agent_memory_entries", ["category"])
    op.create_index("ix_memory_is_deleted", "agent_memory_entries", ["is_deleted"])


def downgrade() -> None:
    op.drop_table("agent_memory_entries")
    op.drop_table("capability_definitions")
    op.drop_table("task_plans")
    op.drop_table("artifacts")
    op.drop_table("task_events")
    op.drop_table("subtasks")
    op.drop_table("tasks")
