"""The currency of a trip's budget (``trips.budget_currency``).

A budget keeps the currency it was entered in. Budgets saved before the
column existed have an unknown currency (NULL) that must never be guessed,
neither in the database nor on the screen of an older app.
"""

import pytest
from sqlalchemy import event, text
from sqlalchemy.exc import IntegrityError

from .helpers import auth_headers, create_logged_in_user, create_trip_and_get_id

TRIP = {
    "destination": "Paris",
    "startDate": "2026-09-01",
    "endDate": "2026-09-04",
    "travelers": 2,
    "budget": "moderate",
    "travelStyle": "balanced",
    "interests": ["food", "culture"],
}


def _patch(client, token, trip_id, **fields):
    return client.patch(
        "/api/trips/{}".format(trip_id),
        json={**TRIP, **fields},
        headers=auth_headers(token),
    )


def _saved(client, token, trip_id, **fields):
    resp = _patch(client, token, trip_id, **fields)
    assert resp.status_code == 200, resp.get_json()
    trip = resp.get_json()["trip"]
    return trip["budgetAmount"], trip["budgetCurrency"]


def _generate(client, token, **fields):
    return client.post(
        "/api/trips/generate",
        json={**TRIP, **fields},
        headers=auth_headers(token),
    )


def _expenses(client, token, trip_id):
    resp = client.get(
        "/api/trips/{}/expenses".format(trip_id), headers=auth_headers(token)
    )
    assert resp.status_code == 200, resp.get_json()
    return resp.get_json()


def _stored(trip_id):
    from config.database import db
    from models.trip import Trip

    db.session.expire_all()
    trip = db.session.get(Trip, trip_id)
    amount = trip.budget_amount
    return (None if amount is None else float(amount)), trip.budget_currency


def _make_unknown(trip_id, amount=10000):
    """Turn the trip into one saved before budget_currency existed."""
    from config.database import db
    from models.trip import Trip

    Trip.query.filter_by(id=trip_id).update(
        {"budget_amount": amount, "budget_currency": None}
    )
    db.session.commit()


def _set_preference(client, token, **preferences):
    resp = client.patch(
        "/api/auth/me", json=preferences, headers=auth_headers(token)
    )
    assert resp.status_code == 200, resp.get_json()


@pytest.fixture
def usd_user(client):
    return create_logged_in_user(client, name="BudgetUsd", currency="USD")


@pytest.fixture
def trip_id(client, usd_user):
    return create_trip_and_get_id(client, usd_user)


class TestKnownCurrency:
    def test_eur_budget_on_a_usd_account(self, client, usd_user, trip_id):
        assert _saved(client, usd_user, trip_id, budgetAmount=1500,
                      budgetCurrency="EUR") == (1500.0, "EUR")
        assert _stored(trip_id) == (1500.0, "EUR")

        body = _expenses(client, usd_user, trip_id)
        assert body["budgetAmount"] == 1500.0
        assert body["budgetCurrency"] == "EUR"
        assert body["budgetCurrencyKnown"] is True
        assert body["unconfirmedBudgetAmount"] is None

        for path in ("/api/trips", "/api/trips/{}".format(trip_id)):
            got = client.get(path, headers=auth_headers(usd_user)).get_json()
            trip = got["trip"] if "trip" in got else got["trips"][0]
            assert trip["budgetCurrency"] == "EUR"

    def test_generate_stores_the_given_currency(self, client, usd_user):
        trip = _generate(client, usd_user, budgetAmount=900,
                         budgetCurrency="eur").get_json()["trip"]
        assert (trip["budgetAmount"], trip["budgetCurrency"]) == (900.0, "EUR")

    def test_preference_changes_never_touch_the_budget(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        for change in (
            {"preferredCurrency": "GBP"},
            {"preferredLanguage": "fr"},
            {"preferredLanguage": "de", "preferredCurrency": "USD"},
        ):
            _set_preference(client, usd_user, **change)
            assert _stored(trip_id) == (1500.0, "EUR")
            body = _expenses(client, usd_user, trip_id)
            assert (body["budgetAmount"], body["budgetCurrency"]) == (
                1500.0, "EUR")

    def test_changing_the_currency_does_not_convert(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        assert _saved(client, usd_user, trip_id, budgetAmount=1500,
                      budgetCurrency="USD") == (1500.0, "USD")

    def test_regenerating_the_itinerary_keeps_it(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        resp = client.post("/api/trips/{}/regenerate".format(trip_id),
                           headers=auth_headers(usd_user))
        assert resp.status_code == 200, resp.get_json()
        assert resp.get_json()["trip"]["budgetCurrency"] == "EUR"
        assert _stored(trip_id) == (1500.0, "EUR")

    @pytest.mark.parametrize("bad", ["XYZ", "", "EURO", 5, ["EUR"], True])
    def test_invalid_currency_changes_nothing(
            self, client, usd_user, trip_id, bad):
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        resp = _patch(client, usd_user, trip_id, budgetAmount=2000,
                      budgetCurrency=bad)
        assert resp.status_code == 400
        assert resp.get_json()["message"] == "Budget currency is invalid."
        assert _generate(client, usd_user, budgetAmount=1,
                         budgetCurrency=bad).status_code == 400
        assert _stored(trip_id) == (1500.0, "EUR")

    def test_a_save_always_writes_amount_and_currency_together(
            self, client, app, usd_user, trip_id):
        # Otherwise two overlapping edits could mix their values.
        from config.database import db

        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        updates = []

        def record(_conn, _cursor, statement, *_args):
            if statement.startswith("UPDATE trips"):
                updates.append(statement)

        event.listen(db.engine, "before_cursor_execute", record)
        try:
            _saved(client, usd_user, trip_id, budgetAmount=1500,
                   budgetCurrency="USD")
            _saved(client, usd_user, trip_id, budgetAmount=1600,
                   budgetCurrency="USD")
        finally:
            event.remove(db.engine, "before_cursor_execute", record)
        assert len(updates) == 2
        for statement in updates:
            assert "budget_amount=" in statement
            assert "budget_currency=" in statement


class TestNoBudget:
    def test_everything_is_empty(self, client, usd_user, trip_id):
        assert _stored(trip_id) == (None, None)
        assert _saved(client, usd_user, trip_id) == (None, None)
        body = _expenses(client, usd_user, trip_id)
        assert body["budgetAmount"] is None
        assert body["unconfirmedBudgetAmount"] is None
        assert body["budgetCurrencyKnown"] is False
        # Older apps label the empty budget field with this.
        assert body["budgetCurrency"] == "USD"


class TestUnknownCurrency:
    """Budgets from before the column existed."""

    def test_no_response_labels_the_amount(self, client, usd_user, trip_id):
        _make_unknown(trip_id)
        body = _expenses(client, usd_user, trip_id)
        # What older apps would show with a currency symbol.
        assert body["budgetAmount"] is None
        assert body["budgetCurrencyKnown"] is False
        assert body["unconfirmedBudgetAmount"] == 10000.0

        trip = client.get("/api/trips/{}".format(trip_id),
                          headers=auth_headers(usd_user)).get_json()["trip"]
        # Kept here: older apps never display it, but send it back on edits.
        assert trip["budgetAmount"] == 10000.0
        assert trip["budgetCurrency"] is None

    def test_reads_preferences_and_edits_do_not_confirm_it(
            self, client, usd_user, trip_id):
        _make_unknown(trip_id)
        _expenses(client, usd_user, trip_id)
        _set_preference(client, usd_user, preferredCurrency="GBP")
        older = {"budgetAmount": 10000}
        newer = {"budgetAmount": 10000, "budgetCurrency": None}
        for fields in (older, newer):
            assert _saved(client, usd_user, trip_id, destination="Lyon",
                          **fields) == (10000.0, None)
        assert _stored(trip_id) == (10000.0, None)

    def test_an_older_app_changing_the_amount_leaves_it_unknown(
            self, client, usd_user, trip_id):
        _make_unknown(trip_id)
        assert _saved(client, usd_user, trip_id,
                      budgetAmount=12000) == (12000.0, None)

    def test_explicit_confirmation(self, client, usd_user, trip_id):
        _make_unknown(trip_id)
        assert _saved(client, usd_user, trip_id, budgetAmount=10000,
                      budgetCurrency="EUR") == (10000.0, "EUR")
        assert _expenses(client, usd_user, trip_id)["budgetAmount"] == 10000.0

    def test_a_stale_unknown_copy_cannot_undo_or_borrow_a_confirmation(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=10000,
               budgetCurrency="EUR")
        assert _saved(client, usd_user, trip_id, budgetAmount=10000,
                      budgetCurrency=None) == (10000.0, "EUR")
        # Another amount in an unknown currency is not suddenly in EUR.
        assert _saved(client, usd_user, trip_id, budgetAmount=700,
                      budgetCurrency=None) == (700.0, None)


class TestOlderApps:
    """Requests without a budgetCurrency field."""

    def test_a_new_trip_uses_the_current_account_currency(
            self, client, usd_user):
        _set_preference(client, usd_user, preferredCurrency="GBP")
        trip = _generate(client, usd_user, budgetAmount=800,
                         preferredCurrency="JPY").get_json()["trip"]
        assert (trip["budgetAmount"], trip["budgetCurrency"]) == (800.0, "GBP")
        assert _stored(trip["id"]) == (800.0, "GBP")

    def test_a_first_budget_on_an_existing_trip_is_unknown(
            self, client, usd_user, trip_id):
        assert _stored(trip_id) == (None, None)
        assert _saved(client, usd_user, trip_id,
                      budgetAmount=800) == (800.0, None)
        assert _stored(trip_id) == (800.0, None)
        body = _expenses(client, usd_user, trip_id)
        assert body["budgetAmount"] is None
        assert body["budgetCurrencyKnown"] is False
        assert body["unconfirmedBudgetAmount"] == 800.0

    def test_a_stale_copy_of_a_removed_budget_is_unknown(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=10000,
               budgetCurrency="EUR", budgetChanged=True)
        assert _saved(client, usd_user, trip_id, budgetAmount=None,
                      budgetCurrency=None, budgetChanged=True) == (None, None)
        assert _saved(client, usd_user, trip_id, destination="Lyon",
                      budgetAmount=10000) == (10000.0, None)
        assert _stored(trip_id) == (10000.0, None)

    def test_edits_keep_the_stored_currency(self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        assert _saved(client, usd_user, trip_id, destination="Lyon",
                      budgetAmount=1500) == (1500.0, "EUR")
        assert _stored(trip_id) == (1500.0, "EUR")

    def test_the_oldest_apps_empty_amount_keeps_the_budget(
            self, client, usd_user, trip_id):
        # Before 43c1d22 every trip edit sent budgetAmount: null.
        _saved(client, usd_user, trip_id, budgetAmount=1500,
               budgetCurrency="EUR")
        for fields in ({"budgetAmount": None}, {}):
            assert _saved(client, usd_user, trip_id, destination="Lyon",
                          **fields) == (1500.0, "EUR")
        _make_unknown(trip_id)
        assert _saved(client, usd_user, trip_id,
                      budgetAmount=None) == (10000.0, None)

    def test_a_different_amount_becomes_unknown(
            self, client, usd_user, trip_id):
        # Typed under an old label, or an outdated copy: nobody can tell.
        _saved(client, usd_user, trip_id, budgetAmount=500,
               budgetCurrency="USD")
        assert _saved(client, usd_user, trip_id, destination="Lyon",
                      budgetAmount=10000) == (10000.0, None)
        body = _expenses(client, usd_user, trip_id)
        assert body["budgetAmount"] is None
        assert body["unconfirmedBudgetAmount"] == 10000.0

    def test_new_budget_with_an_explicit_null_stays_unknown(
            self, client, usd_user, trip_id):
        assert _saved(client, usd_user, trip_id, budgetAmount=800,
                      budgetCurrency=None) == (800.0, None)


class TestBudgetChangedMarker:
    """Current apps say whether the user changed the budget."""

    def test_other_edits_leave_the_budget_alone(
            self, client, usd_user, trip_id):
        _saved(client, usd_user, trip_id, budgetAmount=500,
               budgetCurrency="USD", budgetChanged=True)
        # This device still has the budget from before that change.
        for stale in (
            {"budgetAmount": 10000, "budgetCurrency": "EUR"},
            {"budgetAmount": 10000, "budgetCurrency": None},
            {"budgetAmount": None, "budgetCurrency": None},
        ):
            # The answer carries the current budget, not the stale one.
            assert _saved(client, usd_user, trip_id, destination="Lyon",
                          budgetChanged=False, **stale) == (500.0, "USD")
        assert _stored(trip_id) == (500.0, "USD")

    def test_adding_a_first_budget(self, client, usd_user, trip_id):
        assert _stored(trip_id) == (None, None)
        assert _saved(client, usd_user, trip_id, budgetAmount=800,
                      budgetCurrency="EUR",
                      budgetChanged=True) == (800.0, "EUR")
        assert _stored(trip_id) == (800.0, "EUR")
        assert _expenses(client, usd_user, trip_id)[
            "budgetCurrencyKnown"] is True

    def test_removing_the_budget(self, client, usd_user, trip_id):
        for unknown in (False, True):
            _saved(client, usd_user, trip_id, budgetAmount=500,
                   budgetCurrency="USD", budgetChanged=True)
            if unknown:
                _make_unknown(trip_id)
            assert _saved(client, usd_user, trip_id, budgetAmount=None,
                          budgetCurrency=None,
                          budgetChanged=True) == (None, None)
            assert _stored(trip_id) == (None, None)

    def test_a_change_needs_a_currency(self, client, usd_user, trip_id):
        for fields in ({}, {"budgetCurrency": None}):
            resp = _patch(client, usd_user, trip_id, budgetAmount=500,
                          budgetChanged=True, **fields)
            assert resp.status_code == 400
            assert resp.get_json()["message"] == "Budget currency is required."
        assert _stored(trip_id) == (None, None)

    @pytest.mark.parametrize("bad", ["true", 1, None, []])
    def test_the_marker_must_be_a_boolean(
            self, client, usd_user, trip_id, bad):
        resp = _patch(client, usd_user, trip_id, budgetAmount=500,
                      budgetCurrency="EUR", budgetChanged=bad)
        assert resp.status_code == 400
        assert _stored(trip_id) == (None, None)


class TestSlowSaves:
    """Another device changes the budget while the AI rebuilds a trip."""

    MINE = {"budgetAmount": 10000, "budgetCurrency": "EUR"}
    NEW_DATES = {"endDate": "2026-09-06"}

    @pytest.fixture
    def slow_ai(self, client, usd_user, trip_id, monkeypatch):
        """While the AI works, another device sets the budget to 500 USD."""
        import routes.trips as trips_module
        from config.database import db

        _saved(client, usd_user, trip_id, budgetChanged=True, **self.MINE)
        updates = []

        def record(_conn, _cursor, statement, *_args):
            if statement.startswith("UPDATE trips"):
                updates.append(statement)

        def build(*_args, **_kwargs):
            # Any query flushes pending changes, like the weather lookup.
            Trip.query.with_entities(Trip.id).first()
            assert updates == [], "the row is locked during the AI call"
            db.session.connection().execute(
                text("UPDATE trips SET budget_amount = 500, "
                     "budget_currency = 'USD' WHERE id = :id"),
                {"id": trip_id},
            )
            return []

        from models.trip import Trip

        event.listen(db.engine, "before_cursor_execute", record)
        monkeypatch.setattr(trips_module, "_build_itinerary", build)
        yield
        event.remove(db.engine, "before_cursor_execute", record)

    @pytest.mark.parametrize("fields", [
        {**MINE, "budgetChanged": False},
        {"budgetAmount": 10000},  # older app
        {"budgetAmount": None},  # oldest app
    ])
    def test_a_date_change_keeps_the_newer_budget(
            self, client, usd_user, trip_id, slow_ai, fields):
        assert _saved(client, usd_user, trip_id, **self.NEW_DATES,
                      **fields) == (500.0, "USD")
        assert _stored(trip_id) == (500.0, "USD")

    def test_regenerating_keeps_the_newer_budget(
            self, client, usd_user, trip_id, slow_ai):
        resp = client.post("/api/trips/{}/regenerate".format(trip_id),
                           headers=auth_headers(usd_user))
        assert resp.status_code == 200, resp.get_json()
        assert resp.get_json()["trip"]["budgetCurrency"] == "USD"
        assert _stored(trip_id) == (500.0, "USD")

    @pytest.mark.parametrize("mine", [
        (10000, "EUR"),  # this request's own values did not change
        (10000, "GBP"),
        (700, "EUR"),
        (None, None),
    ])
    def test_two_budget_changes_last_one_wins_whole(
            self, client, usd_user, trip_id, slow_ai, mine):
        amount, currency = mine
        expected = (None if amount is None else float(amount), currency)
        assert _saved(client, usd_user, trip_id, budgetAmount=amount,
                      budgetCurrency=currency, budgetChanged=True,
                      **self.NEW_DATES) == expected
        assert _stored(trip_id) == expected


@pytest.mark.parametrize("bad", ["eur", "E"])
def test_the_database_rejects_malformed_codes(client, trip_id, bad):
    from config.database import db
    from models.trip import Trip

    with pytest.raises(IntegrityError):
        Trip.query.filter_by(id=trip_id).update({"budget_currency": bad})
        db.session.commit()
    db.session.rollback()
