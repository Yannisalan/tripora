"""indexes that match the real query patterns

Added:

* ``ix_trips_user_id_created_at``: GET /api/trips reads one user's trips,
  newest first. ``trips`` had no index besides its primary key, so every trip
  list (and account deletion) scanned the whole table.
* ``ix_activity_logs_event_type_created_at``: the admin log view filters by
  type and sorts by date; the admin counters group by type.

Dropped (indexes only, no data):

* ``ix_activity_logs_event_type``: a prefix of the new composite index.
* ``ix_activity_logs_path``: no query filters or sorts by path, yet every
  logged request had to maintain it.

On PostgreSQL every index is built or dropped CONCURRENTLY, so trips and
logging keep working while this runs. That needs autocommit, so an interrupted
run can leave an INVALID index behind; re-running the migration removes it and
builds it again.

Revision ID: f3a4b5c6d7e8
Revises: e2f3a4b5c6d7
Create Date: 2026-12-23
"""
from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision = "f3a4b5c6d7e8"
down_revision = "e2f3a4b5c6d7"
branch_labels = None
depends_on = None


TRIPS = ("ix_trips_user_id_created_at", "trips",
         ["user_id", sa.text("created_at DESC")])
LOGS = ("ix_activity_logs_event_type_created_at", "activity_logs",
        ["event_type", "created_at"])
OLD_TYPE = ("ix_activity_logs_event_type", "activity_logs", ["event_type"])
OLD_PATH = ("ix_activity_logs_path", "activity_logs", ["path"])


def _replace(create, drop):
    """Create the first set of indexes, then drop the second."""
    if op.get_bind().dialect.name != "postgresql":
        for name, table, columns in create:
            op.create_index(name, table, columns)
        for name, table, _columns in drop:
            op.drop_index(name, table_name=table)
        return

    with op.get_context().autocommit_block():
        for name, table, columns in create:
            invalid = op.get_bind().execute(
                sa.text(
                    "SELECT 1 FROM pg_index "
                    "WHERE indexrelid = to_regclass(:name) AND NOT indisvalid"
                ),
                {"name": name},
            ).scalar()
            if invalid:
                op.drop_index(
                    name, table_name=table, postgresql_concurrently=True)
            op.create_index(
                name, table, columns,
                postgresql_concurrently=True, if_not_exists=True)
        for name, table, _columns in drop:
            op.drop_index(
                name, table_name=table,
                postgresql_concurrently=True, if_exists=True)


def upgrade():
    _replace(create=(TRIPS, LOGS), drop=(OLD_TYPE, OLD_PATH))


def downgrade():
    _replace(create=(OLD_TYPE, OLD_PATH), drop=(TRIPS, LOGS))
