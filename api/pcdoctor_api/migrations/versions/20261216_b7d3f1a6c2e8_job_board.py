"""The job board: a stage on each work-log entry (where the machine is in
the shop) and since when it has been there.

Existing entries: an open job is taken to be on the bench (diagnosing); a
fixed or not-fixed job is taken to be picked up. Both count from the entry's
last change.

Revision ID: b7d3f1a6c2e8
Revises: e4b7c2a9d1f3
Create Date: 2026-12-16
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision = "b7d3f1a6c2e8"
down_revision = "e4b7c2a9d1f3"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("work_log") as batch:
        batch.add_column(
            sa.Column("stage", sa.String(length=20), nullable=False, server_default="checked_in")
        )
        batch.add_column(sa.Column("stage_since", sa.DateTime(timezone=True), nullable=True))
        batch.create_index("ix_work_log_stage", ["stage"])
    op.execute(
        "UPDATE work_log SET "
        "stage = CASE WHEN status = 'open' THEN 'diagnosing' ELSE 'picked_up' END, "
        "stage_since = COALESCE(updated_at, created_at)"
    )


def downgrade() -> None:
    with op.batch_alter_table("work_log") as batch:
        batch.drop_index("ix_work_log_stage")
        batch.drop_column("stage_since")
        batch.drop_column("stage")
