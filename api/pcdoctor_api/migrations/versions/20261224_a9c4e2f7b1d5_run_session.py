"""A session id on each run: the uploads of one work-up or diagnosis carry
the same id, so the health summary groups exactly those runs.

Revision ID: a9c4e2f7b1d5
Revises: b7d3f1a6c2e8
Create Date: 2026-12-24
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision = "a9c4e2f7b1d5"
down_revision = "b7d3f1a6c2e8"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("runs") as batch:
        batch.add_column(sa.Column("session_id", sa.String(length=64), nullable=True))
        batch.create_index("ix_runs_session_id", ["session_id"])


def downgrade() -> None:
    with op.batch_alter_table("runs") as batch:
        batch.drop_index("ix_runs_session_id")
        batch.drop_column("session_id")
