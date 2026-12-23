"""An expense may be dated up to today, where the user is.

The clock is fixed, so results do not depend on when or where this runs.
"""

from datetime import datetime

import pytest

from .helpers import auth_headers, create_logged_in_user, create_trip_and_get_id

FUTURE = "Expense date cannot be in the future."
INDIA, NEPAL, NEW_YORK = 330, 345, -300
SAMOA, KIRIBATI = -660, 840  # Pago Pago (UTC-11), Kiritimati (UTC+14)


@pytest.fixture
def user(client):
    return create_logged_in_user(client, name="ExpDates")


@pytest.fixture
def trip_id(client, user):
    return create_trip_and_get_id(client, user)


@pytest.fixture
def clock(monkeypatch):
    """Set the server's UTC time as the expense routes see it."""
    def set_utc(text):
        fixed = datetime.fromisoformat(text)

        class FixedDatetime(datetime):
            @classmethod
            def utcnow(cls):
                return fixed

        monkeypatch.setattr("routes.expenses.datetime", FixedDatetime)
    return set_utc


def _create(client, token, trip_id, day, **extra):
    return client.post(
        "/api/trips/{}/expenses".format(trip_id),
        json={"amount": 10, "currency": "USD", "category": "food",
              "date": day, **extra},
        headers=auth_headers(token),
    )


def _edit(client, token, expense_id, **fields):
    return client.patch("/api/expenses/{}".format(expense_id), json=fields,
                        headers=auth_headers(token))


def _assert_future(response):
    assert (response.status_code, response.get_json()["message"]) == (
        400, FUTURE)


# server UTC time, user's offset, user's today, user's tomorrow
ZONES = [
    pytest.param("2026-12-23T18:30", INDIA, "2026-12-24", "2026-12-25",
                 id="India 00:00"),
    pytest.param("2026-12-23T23:59", INDIA, "2026-12-24", "2026-12-25",
                 id="India 05:29"),
    pytest.param("2026-12-23T18:29", INDIA, "2026-12-23", "2026-12-24",
                 id="India 23:59"),
    pytest.param("2026-12-23T18:15", NEPAL, "2026-12-24", "2026-12-25",
                 id="Nepal 00:00"),
    pytest.param("2026-12-23T23:59", 0, "2026-12-23", "2026-12-24",
                 id="UTC 23:59"),
    pytest.param("2026-12-24T00:00", 0, "2026-12-24", "2026-12-25",
                 id="UTC 00:00"),
    pytest.param("2026-12-24T04:59", NEW_YORK, "2026-12-23", "2026-12-24",
                 id="New York 23:59"),
    pytest.param("2026-12-24T05:00", NEW_YORK, "2026-12-24", "2026-12-25",
                 id="New York 00:00"),
    pytest.param("2026-12-24T10:59", SAMOA, "2026-12-23", "2026-12-24",
                 id="Samoa 23:59"),
    pytest.param("2026-12-23T10:00", KIRIBATI, "2026-12-24", "2026-12-25",
                 id="Kiribati 00:00"),
    pytest.param("2026-12-31T20:00", INDIA, "2027-01-01", "2027-01-02",
                 id="India new year"),
]


@pytest.mark.parametrize("utc, offset, today, tomorrow", ZONES)
def test_create_allows_the_users_today_but_not_tomorrow(
        client, user, trip_id, clock, utc, offset, today, tomorrow):
    clock(utc)
    created = _create(client, user, trip_id, today, utcOffsetMinutes=offset)
    assert created.status_code == 201, created.get_json()
    assert created.get_json()["expense"]["date"] == today
    _assert_future(
        _create(client, user, trip_id, tomorrow, utcOffsetMinutes=offset))


@pytest.mark.parametrize("utc, offset, today, tomorrow", ZONES)
def test_edit_allows_the_users_today_but_not_tomorrow(
        client, user, trip_id, clock, utc, offset, today, tomorrow):
    clock(utc)
    expense_id = _create(client, user, trip_id, "2026-12-01").get_json()[
        "expense"]["id"]
    edited = _edit(client, user, expense_id, date=today,
                   utcOffsetMinutes=offset)
    assert edited.status_code == 200, edited.get_json()
    assert edited.get_json()["expense"]["date"] == today
    _assert_future(_edit(client, user, expense_id, date=tomorrow,
                         utcOffsetMinutes=offset))


# Older apps send no offset. An unusable one is treated the same way.
@pytest.mark.parametrize("extra", [
    {}, *({"utcOffsetMinutes": value} for value in (
        None, "330", 330.5, True, 841, -721, 10 ** 30, [330])),
])
def test_without_a_usable_offset_today_anywhere_is_allowed(
        client, user, trip_id, clock, extra):
    clock("2026-12-23T18:30")  # already the 24th in India
    assert _create(client, user, trip_id, "2026-12-24",
                   **extra).status_code == 201
    _assert_future(_create(client, user, trip_id, "2026-12-25", **extra))


def test_without_an_offset_a_day_that_has_begun_nowhere_is_refused(
        client, user, trip_id, clock):
    clock("2026-12-23T09:59")  # 23:59 on the 23rd at UTC+14
    _assert_future(_create(client, user, trip_id, "2026-12-24"))


def test_expense_keeps_its_date_after_the_user_travels_west(
        client, user, trip_id, clock):
    clock("2026-12-23T20:00")
    expense_id = _create(client, user, trip_id, "2026-12-24",
                         utcOffsetMinutes=INDIA).get_json()["expense"]["id"]
    # The app always sends the date, here from a place where it is the 23rd.
    edited = _edit(client, user, expense_id, amount=25, date="2026-12-24",
                   utcOffsetMinutes=NEW_YORK)
    assert edited.status_code == 200, edited.get_json()
    assert edited.get_json()["expense"]["amount"] == 25
    assert edited.get_json()["expense"]["date"] == "2026-12-24"
    _assert_future(_edit(client, user, expense_id, date="2026-12-25",
                         utcOffsetMinutes=NEW_YORK))
