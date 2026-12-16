"""A02: request logging must not let anyone create unlimited database rows.

``app.record_api_request`` used to write an ``activity_logs`` row for almost
every request, including anonymous, unmatched (404) and rate-limited (429)
ones. It now logs only requests from a signed-in user (valid, unrevoked
access token for an existing account), on a real route, that were not
refused for authentication (401/422) or rate limiting (429).

``conftest`` turns request logging off for the general suite; every test here
turns it on with ``monkeypatch`` AFTER its setup requests, and measures the
rows written by the request under test.
"""

import logging

import pytest
from flask import abort

import config.settings as settings_mod
from models.activity_log import ActivityLog
from services.rate_limiter import limiter

from .helpers import (
    auth_headers,
    create_logged_in_user,
    create_trip_and_get_id,
    delete_account,
    forge_expired_token,
    login,
    register,
)

LEGACY_ADMIN = auth_headers("tripora-test-admin-token")  # conftest test value


# ----------------------------------------------------------------------
# helpers / fixtures
# ----------------------------------------------------------------------

def _api_rows():
    return ActivityLog.query.filter_by(event_type="api_request").count()


def _page_rows():
    return ActivityLog.query.filter_by(event_type="page_view").count()


@pytest.fixture
def logging_on(monkeypatch):
    """Call to switch request logging on (after the test's own setup)."""
    def enable():
        monkeypatch.setattr(settings_mod.Config, "REQUEST_LOGGING_ENABLED", True)
    return enable


@pytest.fixture
def probe_routes(app):
    """Test-only routes for statuses no real route produces on demand.

    Registered before the first request (Flask refuses later registration).
    """
    app.add_url_rule(
        "/api/__a02/unprocessable", "a02_unprocessable",
        lambda: abort(422), methods=["GET"],
    )
    app.add_url_rule(
        "/api/__a02/unavailable", "a02_unavailable",
        lambda: abort(503), methods=["GET"],
    )
    app.add_url_rule(
        "/api/__a02/echo/<path:rest>", "a02_echo",
        lambda rest: ({"success": True}, 200), methods=["GET"],
    )
    return app


@pytest.fixture
def limited_bucket():
    """Give one named bucket a tiny limit; restore 'unlimited' afterwards."""
    touched = []

    def set_limit(name, limit):
        touched.append(name)
        limiter.configure_bucket(name, limit, 600)
        limiter.reset()

    yield set_limit
    for name in touched:
        limiter.configure_bucket(name, None, 600)
    limiter.reset()


# ----------------------------------------------------------------------
# Anonymous requests: never logged
# ----------------------------------------------------------------------

def test_anonymous_successful_requests_write_zero_rows(client, logging_on):
    register(client, name="Anon", email="anon@example.com")
    logging_on()
    before = _api_rows()

    assert client.get("/api/turnstile/config").status_code == 200
    assert register(
        client, name="Fresh", email="fresh@example.com"
    ).status_code == 201
    resp = login(client, "anon@example.com", "supersecret1")
    assert resp.status_code == 200
    refresh = client.post(
        "/api/auth/refresh",
        json={"refreshToken": resp.get_json()["refreshToken"]},
    )
    assert refresh.status_code == 200
    assert client.post("/api/auth/logout", json={}).status_code == 200

    assert _api_rows() == before


def test_anonymous_rejections_write_zero_rows(
    client, probe_routes, logging_on, limited_bucket
):
    logging_on()
    before = _api_rows()

    assert client.post("/api/auth/login", json={}).status_code == 400
    assert client.get("/api/trips").status_code == 401
    assert client.get(
        "/api/trips", headers=auth_headers("not-a-jwt")
    ).status_code == 401
    assert client.get("/no/such/path").status_code == 404
    assert client.delete("/api/auth/login").status_code == 405
    assert client.get("/api/__a02/unprocessable").status_code == 422

    limited_bucket("auth.login", 1)
    statuses = [
        client.post(
            "/api/auth/login", json={"email": "x@example.com", "password": "y"}
        ).status_code
        for _ in range(3)
    ]
    assert 429 in statuses

    assert _api_rows() == before


def test_flood_of_500_anonymous_requests_writes_zero_rows(
    client, logging_on, limited_bucket
):
    logging_on()
    limited_bucket("auth.login", 5)
    before = _api_rows()

    for i in range(500):
        kind = i % 5
        if kind == 0:
            client.get("/junk/{}".format(i))
        elif kind == 1:
            client.get("/api/trips")
        elif kind == 2:
            client.post("/api/auth/login", json={"email": "f@x.io", "password": "p"})
        elif kind == 3:
            client.get("/api/turnstile/config")
        else:
            client.put("/api/auth/login")

    assert _api_rows() == before


# ----------------------------------------------------------------------
# Authenticated requests
# ----------------------------------------------------------------------

def test_authenticated_success_writes_one_row_with_user(client, logging_on):
    token = create_logged_in_user(client, name="Member")
    me = client.get("/api/auth/me", headers=auth_headers(token)).get_json()
    user_id = me["user"]["id"]
    logging_on()
    before = _api_rows()

    assert client.get("/api/trips", headers=auth_headers(token)).status_code == 200

    assert _api_rows() == before + 1
    row = ActivityLog.query.filter_by(event_type="api_request").order_by(
        ActivityLog.id.desc()
    ).first()
    assert row.user_id == user_id
    assert row.path == "/api/trips"
    assert row.method == "GET"
    assert row.status_code == 200


def test_authenticated_403_404_500_are_still_logged(
    client, logging_on, monkeypatch
):
    token = create_logged_in_user(client, name="Owner")
    create_trip_and_get_id(client, token)
    register(client, name="Pending", email="pending@example.com")
    pending = login(client, "pending@example.com", "supersecret1").get_json()[
        "accessToken"
    ]
    logging_on()

    def status_logged(call, expected):
        before = _api_rows()
        assert call().status_code == expected
        row = ActivityLog.query.filter_by(event_type="api_request").order_by(
            ActivityLog.id.desc()
        ).first()
        return _api_rows() - before, row.status_code

    # 403: unverified email on a verified-only route.
    assert status_logged(
        lambda: client.get("/api/trips", headers=auth_headers(pending)), 403
    ) == (1, 403)

    # 404: a trip that is not the caller's (IDOR probing stays visible).
    assert status_logged(
        lambda: client.get("/api/trips/999999", headers=auth_headers(token)), 404
    ) == (1, 404)

    # 500: a real route failing internally.
    import routes.trips as trips_module

    def boom(_trip):
        raise RuntimeError("simulated failure")

    monkeypatch.setattr(trips_module, "trip_to_dict", boom)
    assert status_logged(
        lambda: client.get("/api/trips", headers=auth_headers(token)), 500
    ) == (1, 500)


def test_authenticated_429_writes_zero_rows(client, logging_on, limited_bucket):
    token = create_logged_in_user(client, name="Hasty")
    limited_bucket("DEFAULT_READ", 1)
    logging_on()
    before = _api_rows()

    first = client.get("/api/trips", headers=auth_headers(token))
    second = client.get("/api/trips", headers=auth_headers(token))

    assert (first.status_code, second.status_code) == (200, 429)
    assert _api_rows() == before + 1  # only the admitted request


def test_authenticated_unmatched_route_writes_zero_rows(client, logging_on):
    token = create_logged_in_user(client, name="Wanderer")
    logging_on()
    before = _api_rows()

    for i in range(20):
        assert client.get(
            "/api/does-not-exist/{}".format(i), headers=auth_headers(token)
        ).status_code == 404

    assert _api_rows() == before


def test_authenticated_422_writes_zero_rows(client, probe_routes, logging_on):
    token = create_logged_in_user(client, name="Odd")
    logging_on()
    before = _api_rows()

    assert client.get(
        "/api/__a02/unprocessable", headers=auth_headers(token)
    ).status_code == 422

    assert _api_rows() == before


def test_authenticated_503_writes_zero_rows(client, probe_routes, logging_on):
    """503 = unavailable (e.g. database outage): logging it would hit the
    failing database a second time."""
    token = create_logged_in_user(client, name="Busy")
    logging_on()
    before = _api_rows()

    assert client.get(
        "/api/__a02/unavailable", headers=auth_headers(token)
    ).status_code == 503

    assert _api_rows() == before


# ----------------------------------------------------------------------
# Stale tokens
# ----------------------------------------------------------------------

def _no_logging_errors(caplog):
    return not [
        r for r in caplog.records
        if r.levelno >= logging.ERROR
        or "Failed to record API request activity" in r.getMessage()
    ]


def test_revoked_token_writes_no_rows_or_errors(client, logging_on, caplog):
    token = create_logged_in_user(client, name="Rotated")
    assert client.patch(
        "/api/auth/me",
        json={"password": "brandnewpass9", "currentPassword": "supersecret1"},
        headers=auth_headers(token),
    ).status_code == 200
    logging_on()
    before = _api_rows()

    with caplog.at_level(logging.DEBUG):
        # Protected route: 401. Public route: served, but not attributed.
        assert client.get("/api/trips", headers=auth_headers(token)).status_code == 401
        assert client.get(
            "/api/turnstile/config", headers=auth_headers(token)
        ).status_code == 200

    assert _api_rows() == before
    assert _no_logging_errors(caplog)


def test_deleted_account_token_writes_no_rows_or_errors(
    client, logging_on, caplog
):
    token = create_logged_in_user(client, name="Gone")
    assert delete_account(client, token).status_code == 200
    logging_on()
    before = _api_rows()

    with caplog.at_level(logging.DEBUG):
        assert client.get("/api/trips", headers=auth_headers(token)).status_code == 401
        assert client.get(
            "/api/turnstile/config", headers=auth_headers(token)
        ).status_code == 200

    assert _api_rows() == before
    assert _no_logging_errors(caplog)


def test_expired_token_writes_no_rows(client, app, logging_on):
    create_logged_in_user(client, name="Late")
    expired = forge_expired_token("1", app.config["JWT_SECRET_KEY"])
    logging_on()
    before = _api_rows()

    assert client.get("/api/trips", headers=auth_headers(expired)).status_code == 401
    assert client.get(
        "/api/turnstile/config", headers=auth_headers(expired)
    ).status_code == 200

    assert _api_rows() == before


def test_logging_failure_never_breaks_a_successful_response(
    client, logging_on, monkeypatch, caplog
):
    """An unexpected error while resolving the user is contained."""
    import app as app_module

    token = create_logged_in_user(client, name="Sturdy")
    expected = client.get("/api/trips", headers=auth_headers(token))
    assert expected.status_code == 200
    logging_on()
    before = _api_rows()

    def broken():
        raise RuntimeError("simulated logging bug")

    monkeypatch.setattr(app_module, "_request_log_user_id", broken)
    with caplog.at_level(logging.ERROR):
        resp = client.get("/api/trips", headers=auth_headers(token))

    assert resp.status_code == 200
    assert resp.get_json() == expected.get_json()
    assert _api_rows() == before
    failures = [
        r for r in caplog.records
        if "Failed to record API request activity" in r.getMessage()
    ]
    assert len(failures) == 1
    assert failures[0].exc_info is not None


# ----------------------------------------------------------------------
# Path length
# ----------------------------------------------------------------------

def test_overlong_path_is_truncated_to_255(client, probe_routes, logging_on):
    token = create_logged_in_user(client, name="Longpath")
    logging_on()
    path = "/api/__a02/echo/" + "a" * 600

    assert client.get(path, headers=auth_headers(token)).status_code == 200

    row = ActivityLog.query.filter_by(event_type="api_request").order_by(
        ActivityLog.id.desc()
    ).first()
    assert len(row.path) == 255
    assert row.path == path[:255]


# ----------------------------------------------------------------------
# Page-view beacon (unchanged)
# ----------------------------------------------------------------------

def test_page_view_beacon_unchanged(client, logging_on, limited_bucket):
    token = create_logged_in_user(client, name="Viewer")
    me = client.get("/api/auth/me", headers=auth_headers(token)).get_json()
    logging_on()
    api_before, pv_before = _api_rows(), _page_rows()

    anonymous = client.post("/api/admin/page-view", json={"path": "/home"})
    assert anonymous.status_code == 201
    assert isinstance(anonymous.get_json()["logId"], int)

    signed_in = client.post(
        "/api/admin/page-view",
        json={"path": "/planner", "userId": 999999},
        headers=auth_headers(token),
    )
    assert signed_in.status_code == 201
    row = ActivityLog.query.filter_by(event_type="page_view", path="/planner").first()
    assert row.user_id == me["user"]["id"]  # TRP-08: from the token only

    assert client.post("/api/admin/page-view", json={}).status_code == 400

    assert _page_rows() == pv_before + 2
    assert _api_rows() == api_before  # the beacon never writes api_request rows

    limited_bucket("admin.track_page_view", 1)
    statuses = [
        client.post("/api/admin/page-view", json={"path": "/x"}).status_code
        for _ in range(3)
    ]
    assert statuses == [201, 429, 429]
    assert _page_rows() == pv_before + 3
    assert _api_rows() == api_before


# ----------------------------------------------------------------------
# Global switch and admin stats
# ----------------------------------------------------------------------

def test_request_logging_disabled_writes_nothing(client, monkeypatch):
    token = create_logged_in_user(client, name="Quiet")
    monkeypatch.setattr(settings_mod.Config, "REQUEST_LOGGING_ENABLED", False)
    before = _api_rows()

    assert client.get("/api/trips", headers=auth_headers(token)).status_code == 200

    assert _api_rows() == before


def test_admin_stats_counts_api_requests_and_page_views(client, logging_on):
    token = create_logged_in_user(client, name="Counted")
    logging_on()
    ActivityLog.query.delete()

    for _ in range(3):
        client.get("/api/trips", headers=auth_headers(token))   # logged
    client.get("/api/trips")                                     # anonymous 401
    client.get("/nowhere")                                       # unmatched
    client.post("/api/admin/page-view", json={"path": "/a"})
    client.post("/api/admin/page-view", json={"path": "/b"})

    resp = client.get("/api/admin/stats", headers=LEGACY_ADMIN)
    assert resp.status_code == 200
    activity = resp.get_json()["stats"]["activity"]
    assert activity == {"pageViews": 2, "apiRequests": 3}
