"""email verification version and resend claim expiry

Revision ID: e2f3a4b5c6d7
Revises: d5e6f7a8b9c0
Create Date: 2026-12-17 00:00:00.000000

Adds two columns to ``users`` for the delivery-safe "send a new code" flow:

* ``email_verification_version`` (INTEGER NOT NULL DEFAULT 0): optimistic
  concurrency counter for the verification-code state. Incremented by every
  resend claim, release and install, and by registration, e-mail
  verification and password reset, so a stale request can never win a
  conditional update (prevents the ABA race of the earlier timestamp claim).
* ``email_verification_claim_expires_at`` (TIMESTAMP NULL): set while a
  resend e-mail is in flight; a claim past its expiry may be taken over.

Existing rows get version 0 and no claim. No data is rewritten. Grants: the
table-level grants in backend/db/roles.sql cover new columns; RLS policies
are row-based and unaffected.
"""

from alembic import op
import sqlalchemy as sa


# Revision identifiers, used by Alembic.
revision = "e2f3a4b5c6d7"
down_revision = "d5e6f7a8b9c0"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column(
        "users",
        sa.Column(
            "email_verification_version",
            sa.Integer(),
            nullable=False,
            server_default="0",
        ),
    )
    op.add_column(
        "users",
        sa.Column(
            "email_verification_claim_expires_at",
            sa.DateTime(),
            nullable=True,
        ),
    )


def downgrade():
    op.drop_column("users", "email_verification_claim_expires_at")
    op.drop_column("users", "email_verification_version")
