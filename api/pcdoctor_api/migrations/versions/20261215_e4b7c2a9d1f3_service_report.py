"""The customer service report: the shop's own details, and the customer's
name and notes on a work-log entry.

Revision ID: e4b7c2a9d1f3
Revises: c5e1a9d4f8b2
Create Date: 2026-12-15
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "e4b7c2a9d1f3"
down_revision = "c5e1a9d4f8b2"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "settings",
        sa.Column("key", sa.String(length=64), primary_key=True),
        sa.Column(
            "value", sa.JSON().with_variant(postgresql.JSONB(), "postgresql"), nullable=False
        ),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=True),
    )
    with op.batch_alter_table("work_log") as batch:
        batch.add_column(
            sa.Column("customer", sa.String(length=200), nullable=False, server_default="")
        )
        batch.add_column(sa.Column("customer_note", sa.Text(), nullable=False, server_default=""))


def downgrade() -> None:
    with op.batch_alter_table("work_log") as batch:
        batch.drop_column("customer_note")
        batch.drop_column("customer")
    op.drop_table("settings")
