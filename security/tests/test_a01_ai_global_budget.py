"""A01: the platform-wide AI budget (AI_GLOBAL) must only be charged for AI
calls that will actually run.

Before the fix, ``app.enforce_rate_limits`` charged AI_GLOBAL for every
non-GET request to an AI endpoint before authentication, email verification
and the per-user bucket. Anonymous traffic could therefore exhaust the shared
budget and block AI planning (and every trip edit) for all users.

These tests use the production bucket table (``production_limits``) and give
AI_GLOBAL a very long window so a fixed-window boundary cannot reset the
counter in the middle of a test.
"""

import pytest

from config.database import db
from models.trip import Trip
from services.ai_budget import AI_GLOBAL_BUCKET, AI_GLOBAL_KEY
from services.rate_limiter import limiter

from .helpers import (
    auth_headers,
    create_logged_in_user,
    create_trip_and_get_id,
    forge_expired_token,
    forge_valid_access_token,
    login,
    register,
)
from .test_audit_remediation import production_limits  # noqa: F401

# Long enough that the fixed window never rolls over during a test.
_NO_ROLLOVER_WINDOW = 10 ** 9

TRIP = {
    "destination": "Paris",
    "startDate": "2026-09-01",
    "endDate": "2026-09-04",
    "travelers": 2,
    "budget": "moderate",
    "travelStyle": "balanced",
    "interests": ["food", "culture"],
}

SWAP = {"day": 1, "time": "Morning"}


def _global_count():
    return limiter.peek(AI_GLOBAL_BUCKET, AI_GLOBAL_KEY)["count"]


def _set_global_limit(limit):
    limiter.configure_bucket(AI_GLOBAL_BUCKET, limit, _NO_ROLLOVER_WINDOW)


@pytest.fixture
def ai_limits(production_limits):  # noqa: F811
    """Production buckets plus a large, non-rolling AI_GLOBAL budget."""
    _set_global_limit(1000)
    limiter.reset()
    yield


def _ai_requests(client, trip_id, headers=None):
    """One request to each AI route. Returns the list of status codes."""
    headers = headers or {}
    return [
        client.post("/api/trips/generate", json=TRIP, headers=headers).status_code,
        client.post(
            "/api/trips/{}/regenerate".format(trip_id), headers=headers
        ).status_code,
        client.post(
            "/api/trips/{}/swap-activity".format(trip_id), json=SWAP,
            headers=headers,
        ).status_code,
        client.patch(
            "/api/trips/{}".format(trip_id),
            json=dict(TRIP, endDate="2026-09-05"),
            headers=headers,
        ).status_code,
    ]


def _owned_trip(client):
    """A verified user and one of their trips, with the counter reset to 0."""
    token = create_logged_in_user(client, name="Owner")
    trip_id = create_trip_and_get_id(client, token)
    limiter.reset()
    _set_global_limit(1000)
    return token, trip_id


# ----------------------------------------------------------------------
# 1. Anonymous requests
# ----------------------------------------------------------------------

def test_anonymous_requests_do_not_charge_ai_global(client, ai_limits):
    _, trip_id = _owned_trip(client)

    statuses = _ai_requests(client, trip_id)

    assert statuses == [401, 401, 401, 401]
    assert _global_count() == 0


def test_anonymous_flood_cannot_block_real_users(client, ai_limits):
    """The original exploit: N anonymous calls then a real user's call."""
    token, trip_id = _owned_trip(client)
    _set_global_limit(3)

    for _ in range(10):
        client.post("/api/trips/generate", json=TRIP)

    assert _global_count() == 0
    resp = client.post(
        "/api/trips/{}/regenerate".format(trip_id), headers=auth_headers(token)
    )
    assert resp.status_code == 200, resp.get_json()


# ----------------------------------------------------------------------
# 2. Invalid authentication
# ----------------------------------------------------------------------

def test_invalid_tokens_do_not_charge_ai_global(client, app, ai_limits):
    _, trip_id = _owned_trip(client)
    secret = app.config["JWT_SECRET_KEY"]

    bad_tokens = {
        "malformed": "not-a-jwt",
        "expired": forge_expired_token("1", secret),
        "wrong_secret": forge_valid_access_token("1", "x" * 48),
        "unknown_user": forge_valid_access_token("999999", secret),
    }

    for label, token in bad_tokens.items():
        statuses = _ai_requests(client, trip_id, auth_headers(token))
        assert all(s in (401, 422) for s in statuses), (label, statuses)

    assert _global_count() == 0


def test_revoked_token_does_not_charge_ai_global(client, ai_limits):
    """A token invalidated by a password change (token_version bump)."""
    token, trip_id = _owned_trip(client)
    changed = client.patch(
        "/api/auth/me",
        json={"password": "brandnewpass9", "currentPassword": "supersecret1"},
        headers=auth_headers(token),
    )
    assert changed.status_code == 200, changed.get_json()

    statuses = _ai_requests(client, trip_id, auth_headers(token))

    assert statuses == [401, 401, 401, 401]
    assert _global_count() == 0


# ----------------------------------------------------------------------
# 3. Unverified accounts
# ----------------------------------------------------------------------

def test_unverified_account_does_not_charge_ai_global(client, ai_limits):
    _, trip_id = _owned_trip(client)
    assert register(
        client, name="Pending", email="pending@example.com"
    ).status_code == 201
    resp = login(client, "pending@example.com", "supersecret1")
    assert resp.status_code == 200
    assert resp.get_json()["user"]["emailVerified"] is False
    token = resp.get_json()["accessToken"]

    statuses = _ai_requests(client, trip_id, auth_headers(token))

    assert statuses == [403, 403, 403, 403]
    assert _global_count() == 0


# ----------------------------------------------------------------------
# 4. Per-user rate-limit rejections
# ----------------------------------------------------------------------

def test_per_user_rejections_do_not_charge_ai_global(client, ai_limits):
    token = create_logged_in_user(client, name="Busy")
    limiter.reset()
    _set_global_limit(1000)
    per_user_limit = limiter.peek("trips.generate_trip", "x")["limit"]
    assert per_user_limit == 5

    statuses = [
        client.post(
            "/api/trips/generate", json=TRIP, headers=auth_headers(token)
        ).status_code
        for _ in range(per_user_limit + 3)
    ]

    assert statuses == [200] * per_user_limit + [429] * 3
    assert _global_count() == per_user_limit


def test_invalid_input_and_foreign_trips_do_not_charge_ai_global(
    client, ai_limits
):
    """Rejected before the AI call: bad payload, someone else's trip."""
    _, other_trip = _owned_trip(client)
    token = create_logged_in_user(client, name="Intruder")
    limiter.reset()
    _set_global_limit(1000)
    headers = auth_headers(token)

    assert client.post(
        "/api/trips/generate", json={"destination": "Paris"}, headers=headers
    ).status_code == 400
    assert client.post(
        "/api/trips/{}/regenerate".format(other_trip), headers=headers
    ).status_code == 404
    assert client.post(
        "/api/trips/{}/swap-activity".format(other_trip), json=SWAP,
        headers=headers,
    ).status_code == 404
    assert client.patch(
        "/api/trips/{}".format(other_trip),
        json=dict(TRIP, endDate="2026-09-05"), headers=headers,
    ).status_code == 404

    assert _global_count() == 0


# ----------------------------------------------------------------------
# 5. Legitimate AI requests
# ----------------------------------------------------------------------

def test_each_legitimate_ai_call_charges_ai_global_once(client, ai_limits):
    token, trip_id = _owned_trip(client)

    statuses = _ai_requests(client, trip_id, auth_headers(token))

    assert statuses == [200, 200, 200, 200]
    assert _global_count() == 4


def test_exhausted_budget_blocks_ai_with_unchanged_response(client, ai_limits):
    token, trip_id = _owned_trip(client)
    _set_global_limit(1)
    headers = auth_headers(token)

    assert client.post(
        "/api/trips/{}/regenerate".format(trip_id), headers=headers
    ).status_code == 200

    blocked = client.post("/api/trips/generate", json=TRIP, headers=headers)
    assert blocked.status_code == 429
    assert blocked.get_json() == {
        "success": False,
        "message": "Rate limit exceeded. Please try again later.",
    }
    # The global bucket's figures, not the per-user bucket's.
    assert blocked.headers["X-RateLimit-Limit"] == "1"
    assert blocked.headers["X-RateLimit-Remaining"] == "0"
    assert int(blocked.headers["Retry-After"]) >= 0
    assert "X-RateLimit-Reset" in blocked.headers

    # The budget is shared: another verified user is blocked too.
    other = create_logged_in_user(client, name="Second")
    assert client.post(
        "/api/trips/generate", json=TRIP, headers=auth_headers(other)
    ).status_code == 429

    # Every AI route is blocked, and a blocked date edit changes nothing.
    assert client.post(
        "/api/trips/{}/swap-activity".format(trip_id), json=SWAP,
        headers=headers,
    ).status_code == 429
    edit = client.patch(
        "/api/trips/{}".format(trip_id),
        json=dict(TRIP, endDate="2026-09-06", travelers=5), headers=headers,
    )
    assert edit.status_code == 429
    db.session.expire_all()
    trip = db.session.get(Trip, trip_id)
    assert trip.end_date.isoformat() == "2026-09-04"
    assert trip.travelers == 2


def test_budget_store_outage_in_closed_mode_returns_503(
    client, ai_limits, monkeypatch
):
    from services.rate_limiter import RateLimitUnavailable

    token, trip_id = _owned_trip(client)
    real_check = limiter.check

    def check(bucket, key):
        if bucket == AI_GLOBAL_BUCKET:
            raise RateLimitUnavailable(bucket)
        return real_check(bucket, key)

    monkeypatch.setattr(limiter, "check", check)
    resp = client.post(
        "/api/trips/{}/regenerate".format(trip_id), headers=auth_headers(token)
    )
    assert resp.status_code == 503
    assert resp.headers["Retry-After"] == "30"
    assert resp.get_json()["success"] is False


# ----------------------------------------------------------------------
# 6. Ordinary trip edits
# ----------------------------------------------------------------------

def test_edit_without_date_change_does_not_charge_ai_global(client, ai_limits):
    token, trip_id = _owned_trip(client)

    resp = client.patch(
        "/api/trips/{}".format(trip_id),
        json=dict(TRIP, travelers=3, destination="Lyon",
                  interests=["museums"]),
        headers=auth_headers(token),
    )

    assert resp.status_code == 200, resp.get_json()
    assert resp.get_json()["trip"]["travelers"] == 3
    assert _global_count() == 0


def test_ordinary_edit_still_works_when_ai_budget_is_spent(client, ai_limits):
    token, trip_id = _owned_trip(client)
    _set_global_limit(1)
    headers = auth_headers(token)
    assert client.post(
        "/api/trips/{}/regenerate".format(trip_id), headers=headers
    ).status_code == 200
    assert client.post(
        "/api/trips/generate", json=TRIP, headers=headers
    ).status_code == 429

    resp = client.patch(
        "/api/trips/{}".format(trip_id),
        json=dict(TRIP, travelers=4), headers=headers,
    )

    assert resp.status_code == 200, resp.get_json()
    assert resp.get_json()["trip"]["travelers"] == 4
