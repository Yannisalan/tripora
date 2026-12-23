"""currency of a trip's budget

Adds ``trips.budget_currency``. Until now ``budget_amount`` was stored without
its currency and labelled with the owner's current preferred currency, so
changing that preference silently relabelled every budget.

Existing budgets stay NULL, meaning "unknown until the owner confirms it".
Nothing recorded their original currency, so there is deliberately no default
and no backfill. A trip without a budget amount is NULL as well.

Adding a nullable column without a default rewrites nothing, and older
application code ignores the column.

Downgrading drops the column, which loses every confirmed currency.

Revision ID: a4b5c6d7e8f9
Revises: f3a4b5c6d7e8
Create Date: 2026-12-24
"""
from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision = "a4b5c6d7e8f9"
down_revision = "f3a4b5c6d7e8"
branch_labels = None
depends_on = None

CHECK_NAME = "ck_trips_budget_currency"


def upgrade():
    with op.batch_alter_table("trips") as batch_op:
        batch_op.add_column(
            sa.Column("budget_currency", sa.String(length=3), nullable=True)
        )
        batch_op.create_check_constraint(
            CHECK_NAME,
            "budget_currency IS NULL OR (length(budget_currency) = 3 "
            "AND budget_currency = upper(budget_currency))",
        )


def downgrade():
    with op.batch_alter_table("trips") as batch_op:
        batch_op.drop_constraint(CHECK_NAME, type_="check")
        batch_op.drop_column("budget_currency")
