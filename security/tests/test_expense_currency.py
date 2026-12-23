"""Which currencies an expense can have.

New expenses are limited to the currencies the app can convert. Expenses
stored earlier in another currency stay readable and editable.
"""

import pytest

from .helpers import auth_headers, create_logged_in_user, create_trip_and_get_id

UNSUPPORTED = [
    "BRL", "CNY", "DKK", "HKD", "KRW", "MXN", "NOK", "NZD", "SAR", "SEK",
    "SGD", "TRY", "ZAR",
]
EXPENSE = {"amount": 42.5, "category": "food", "date": "2026-09-02"}


@pytest.fixture
def user(client):
    return create_logged_in_user(client, name="ExpCurrency")


@pytest.fixture
def trip_id(client, user):
    return create_trip_and_get_id(client, user)


def _create(client, token, trip_id, currency):
    return client.post(
        "/api/trips/{}/expenses".format(trip_id),
        json={**EXPENSE, "currency": currency},
        headers=auth_headers(token),
    )


def _edit(client, token, expense_id, **fields):
    return client.patch("/api/expenses/{}".format(expense_id), json=fields,
                        headers=auth_headers(token))


def _list(client, token, trip_id):
    return client.get("/api/trips/{}/expenses".format(trip_id),
                      headers=auth_headers(token)).get_json()["expenses"]


def _stored_earlier(client, token, trip_id, currency):
    """An expense from when the API still accepted ``currency``."""
    from config.database import db
    from models.expense import Expense

    expense_id = _create(client, token, trip_id, "USD").get_json()[
        "expense"]["id"]
    Expense.query.filter_by(id=expense_id).update({"currency": currency})
    db.session.commit()
    return expense_id


def test_expenses_budgets_and_rates_use_the_same_currencies():
    from models.expense import VALID_CURRENCIES as expense_currencies
    from routes.auth import VALID_CURRENCIES as budget_currencies
    from routes.rates import LIVE_CURRENCIES, STATIC_USD_RATES

    convertible = {"USD", *LIVE_CURRENCIES, *STATIC_USD_RATES}
    assert set(expense_currencies) == set(budget_currencies) == convertible
    assert not convertible & set(UNSUPPORTED)


def test_cfa_expense_life_cycle(client, user, trip_id):
    resp = _create(client, user, trip_id, "CFA")
    assert resp.status_code == 201, resp.get_json()
    expense = resp.get_json()["expense"]
    assert (expense["amount"], expense["currency"]) == (42.5, "CFA")

    resp = _edit(client, user, expense["id"], amount=5000, currency="CFA")
    assert resp.status_code == 200, resp.get_json()
    assert [(e["amount"], e["currency"]) for e in _list(
        client, user, trip_id)] == [(5000.0, "CFA")]

    for currency in ("EUR", "CFA"):
        resp = _edit(client, user, expense["id"], currency=currency)
        assert resp.get_json()["expense"]["currency"] == currency

    assert client.delete("/api/expenses/{}".format(expense["id"]),
                         headers=auth_headers(user)).status_code == 200
    assert _list(client, user, trip_id) == []


@pytest.mark.parametrize("currency", UNSUPPORTED)
def test_unsupported_currency(client, user, trip_id, currency):
    message = "Currency {} is not supported.".format(currency)

    for sent in (currency, currency.lower()):
        resp = _create(client, user, trip_id, sent)
        assert resp.status_code == 400
        assert resp.get_json()["message"] == message
    assert _list(client, user, trip_id) == []

    # One stored earlier can be read and edited, and keeps its currency.
    expense_id = _stored_earlier(client, user, trip_id, currency)
    resp = _edit(client, user, expense_id, **{**EXPENSE, "amount": 50},
                 currency=currency)
    assert resp.status_code == 200, resp.get_json()
    assert [(e["amount"], e["currency"]) for e in _list(
        client, user, trip_id)] == [(50.0, currency)]

    # It can move to a supported currency, but not back.
    assert _edit(client, user, expense_id, currency="EUR").status_code == 200
    resp = _edit(client, user, expense_id, currency=currency)
    assert resp.status_code == 400
    assert resp.get_json()["message"] == message


def test_cannot_switch_to_another_unsupported_currency(client, user, trip_id):
    expense_id = _stored_earlier(client, user, trip_id, "NOK")
    resp = _edit(client, user, expense_id, currency="SEK")
    assert resp.status_code == 400
    assert resp.get_json()["message"] == "Currency SEK is not supported."


@pytest.mark.parametrize("bad", ["EURO", "<b>", "12", {"a": 1}])
def test_other_invalid_input_is_not_echoed(client, user, trip_id, bad):
    resp = _create(client, user, trip_id, bad)
    assert resp.status_code == 400
    assert resp.get_json()["message"] == "Currency is invalid."
