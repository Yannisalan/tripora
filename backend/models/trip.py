from datetime import datetime

from config.database import db


class Trip(db.Model):
    __tablename__ = "trips"

    # A user's trips, newest first (GET /api/trips). Also serves the
    # user_id foreign key on account deletion.
    __table_args__ = (
        db.Index(
            "ix_trips_user_id_created_at",
            "user_id",
            db.text("created_at DESC"),
        ),
        db.CheckConstraint(
            "budget_currency IS NULL OR (length(budget_currency) = 3 "
            "AND budget_currency = upper(budget_currency))",
            name="ck_trips_budget_currency",
        ),
    )

    # ============================================================
    # PRIMARY KEY
    # ============================================================

    id = db.Column(
        db.Integer,
        primary_key=True
    )

    # ============================================================
    # USER
    # ============================================================

    user_id = db.Column(
        db.Integer,
        db.ForeignKey("users.id"),
        nullable=True
    )

    user = db.relationship(
        "User",
        back_populates="trips"
    )

    # ============================================================
    # TRIP DETAILS
    # ============================================================

    destination = db.Column(
        db.String(255),
        nullable=False
    )

    start_date = db.Column(
        db.Date,
        nullable=False
    )

    end_date = db.Column(
        db.Date,
        nullable=False
    )

    travelers = db.Column(
        db.Integer,
        nullable=False
    )

    budget = db.Column(
        db.String(50),
        nullable=True
    )

    # Numeric budget, in ``budget_currency``. Kept alongside the categorical
    # ``budget`` label (Budget / Moderate / Luxury) which existing API clients
    # rely on.
    budget_amount = db.Column(
        db.Numeric(12, 2),
        nullable=True
    )

    # Currency of ``budget_amount``. NULL next to an amount means unknown
    # until the owner confirms it: the budget's original currency cannot be
    # established, or an older app, which cannot provide the currency, changed
    # the amount or added a budget to an existing trip that had none.
    # Never guess it, e.g. from the preferred currency.
    budget_currency = db.Column(
        db.String(3),
        nullable=True
    )

    travel_style = db.Column(
        db.String(100),
        nullable=True
    )

    # ============================================================
    # JSON DATA
    # ============================================================

    interests = db.Column(
        db.JSON,
        nullable=True
    )

    itinerary = db.Column(
        db.JSON,
        nullable=True
    )

    estimated_cost = db.Column(
        db.JSON,
        nullable=True
    )

    # ============================================================
    # CREATED AT
    # ============================================================

    created_at = db.Column(
        db.DateTime,
        default=datetime.utcnow,
        nullable=False
    )

    # ============================================================
    # EXPENSES
    # ============================================================

    expenses = db.relationship(
        "Expense",
        back_populates="trip",
        cascade="all, delete-orphan",
        passive_deletes=True,
    )