"""The session id each private link's upload was sent with, so a copy of
somebody else's zip does not open the rest of their work-up's summary.

Links made before this keep seeing their run's session (as they did).

Revision ID: d2f8a3c6e1b9
Revises: a9c4e2f7b1d5
Create Date: 2026-12-25
"""

from __future__ import annotations

import sqlalchemy as sa
from alembic import op

revision = "d2f8a3c6e1b9"
down_revision = "a9c4e2f7b1d5"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("share_keys") as batch:
        batch.add_column(sa.Column("session_id", sa.String(length=64), nullable=True))
    op.execute(
        "UPDATE share_keys SET session_id = "
        "(SELECT runs.session_id FROM runs WHERE runs.id = share_keys.run_id)"
    )


def downgrade() -> None:
    with op.batch_alter_table("share_keys") as batch:
        batch.drop_column("session_id")
