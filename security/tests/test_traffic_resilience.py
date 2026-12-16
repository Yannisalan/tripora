"""Traffic spikes, abuse and failure handling (2026-12 resilience work).

Covers, with the in-memory test database:

* concurrent registration of the same NEW address (unique-index race) answers
  generically instead of HTTP 500, creates one account and sends one e-mail;
* the per-inbox account e-mail budget (register, password reset, resend),
  including aliases that deliver to the same inbox;
* a database failure while checking an access token is reported as 503
  (outage), not 401 (signed out);
* /api/health reports the rate-limit store;
* database fail-fast settings;
* the early-warning alerting module (thresholds, de-duplication, recovery,
  privacy, wiring).

The real multi-process / PostgreSQL / Redis burst runs are in
``security/load`` (see its README); they are not part of this suite.
"""

import logging

import pytest
from sqlalchemy import text

import routes.auth as auth_routes
from config.database import db
from config.settings import Config
from models.user import User
from services import alerting
from services.rate_limiter import limiter

from .helpers import auth_headers, create_logged_in_user, login, register
from .test_audit_remediation import production_limits  # noqa: F401


# ----------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------

@pytest.fixture
def buckets():
    """Set named bucket limits for one test; everything else stays unlimited."""
    touched = []

    def configure(**limits):
        for name, (limit, window) in limits.items():
            name = name.replace("__", ".")
            touched.append(name)
            limiter.configure_bucket(name, limit, window)
        limiter.reset()

    yield configure
    for name in touched:
        limiter.configure_bucket(name, None, 600)
    limiter.reset()


def _sent(capture, email):
    return len(capture.get(email, []))


# ======================================================================
# 1. Concurrent registration of the same new address
# ======================================================================

def test_unique_violation_on_register_is_answered_generically(
    client, capture_verification_emails, monkeypatch, caplog
):
    """The losing side of a same-address race: the lookup saw no row, but by
    commit time another request had inserted it, so the unique e-mail index
    rejects this insert. (The real race is reproduced against PostgreSQL by
    security/load/signup_burst.py --scenario same-email.)"""
    from sqlalchemy.exc import IntegrityError

    real_commit = db.session.commit
    state = {"armed": True}

    def racing_commit():
        if state["armed"]:
            state["armed"] = False
            raise IntegrityError("INSERT INTO users", {}, Exception("unique"))
        return real_commit()

    monkeypatch.setattr(db.session, "commit", racing_commit)
    with caplog.at_level(logging.ERROR):
        resp = register(client, name="Loser", email="race@example.com")

    assert resp.status_code == 201
    assert resp.get_json()["verificationRequired"] is True
    monkeypatch.undo()
    assert User.query.filter_by(email="race@example.com").count() == 0
    assert _sent(capture_verification_emails, "race@example.com") == 0
    assert not [r for r in caplog.records if r.levelno >= logging.ERROR]


# ======================================================================
# 2. Per-inbox account e-mail budget
# ======================================================================

def test_canonical_recipient_merges_aliases():
    c = auth_routes.canonical_recipient
    assert c("Victim+promo@Gmail.com") == "victim@gmail.com"
    assert c("v.i.c.t.i.m@googlemail.com") == "victim@gmail.com"
    assert c("first.last+x@example.com") == "first.last@example.com"
    assert c("  USER@Example.COM ") == "user@example.com"
    assert c("not-an-address") == "not-an-address"


def test_register_flood_to_one_inbox_is_capped(
    client, capture_verification_emails, buckets
):
    buckets(email__recipient=(5, 3600), email__recipient_daily=(10, 86400))
    email = "pending@example.com"
    statuses = [register(client, name="P{}".format(i), email=email,
                         password="pending-pass-{}".format(i)).status_code
                for i in range(8)]
    assert statuses == [201] * 8                 # always the generic answer
    assert _sent(capture_verification_emails, email) == 5
    assert User.query.filter_by(email=email).count() == 1


def test_aliases_share_one_inbox_budget(
    client, capture_verification_emails, buckets
):
    buckets(email__recipient=(3, 3600), email__recipient_daily=(10, 86400))
    aliases = ["victim+{}@gmail.com".format(i) for i in range(3)] + [
        "v.ictim@googlemail.com", "vic.tim+z@gmail.com"]
    for i, address in enumerate(aliases):
        assert register(client, name="A", email=address,
                        password="alias-pass-{}".format(i)).status_code == 201
    total = sum(_sent(capture_verification_emails, a) for a in aliases)
    assert total == 3


def test_daily_inbox_budget(client, capture_verification_emails, buckets):
    buckets(email__recipient=(100, 3600), email__recipient_daily=(4, 86400))
    email = "daily@example.com"
    for i in range(6):
        register(client, name="D", email=email, password="daily-pass-{}".format(i))
    assert _sent(capture_verification_emails, email) == 4


def test_forgot_password_flood_is_capped_and_keeps_live_code(
    client, monkeypatch, buckets
):
    create_logged_in_user(client, name="Reset", email="reset@example.com")
    sent = []
    monkeypatch.setattr(auth_routes, "send_password_reset_code",
                        lambda to, code: sent.append(code) or True)
    buckets(email__recipient=(3, 3600), email__recipient_daily=(10, 86400))

    statuses = [client.post("/api/auth/forgot-password",
                            json={"email": "reset@example.com"}).status_code
                for _ in range(6)]
    assert statuses == [200] * 6
    assert len(sent) == 3

    # Suppressed requests did not invalidate the last code that WAS sent.
    resp = client.post("/api/auth/forgot-password/verify",
                       json={"email": "reset@example.com", "code": sent[-1]})
    assert resp.status_code == 200, resp.get_json()


def test_forgot_password_unknown_address_is_identical(client, buckets):
    buckets(email__recipient=(1, 3600), email__recipient_daily=(10, 86400))
    a = client.post("/api/auth/forgot-password", json={"email": "nobody@example.com"})
    b = client.post("/api/auth/forgot-password", json={"email": "nobody@example.com"})
    assert a.status_code == b.status_code == 200
    assert a.get_json() == b.get_json()


def test_resend_respects_inbox_budget(client, buckets, monkeypatch):
    register(client, name="R", email="resend@example.com")
    token = login(client, "resend@example.com", "supersecret1").get_json()["accessToken"]
    monkeypatch.setattr(auth_routes, "VERIFY_RESEND_COOLDOWN_SECONDS", 0)
    buckets(email__recipient=(2, 3600), email__recipient_daily=(10, 86400))

    first = client.post("/api/auth/verify-email/resend", headers=auth_headers(token))
    second = client.post("/api/auth/verify-email/resend", headers=auth_headers(token))
    third = client.post("/api/auth/verify-email/resend", headers=auth_headers(token))
    assert (first.status_code, second.status_code) == (200, 200)
    assert third.status_code == 429
    assert third.get_json()["error"] == "resend_limited"
    assert int(third.headers["Retry-After"]) > 0


def test_budget_is_per_inbox_not_global(client, capture_verification_emails, buckets):
    buckets(email__recipient=(1, 3600), email__recipient_daily=(10, 86400))
    for i in range(5):
        register(client, name="U", email="user{}@example.com".format(i))
    assert all(_sent(capture_verification_emails, "user{}@example.com".format(i)) == 1
               for i in range(5))


def test_production_bucket_table_has_inbox_budget(production_limits):  # noqa: F811
    assert limiter.peek("email.recipient", "k")["limit"] == 5
    assert limiter.peek("email.recipient_daily", "k")["limit"] == 10


# ======================================================================
# 3. Database failure during token checks: 503, not "signed out"
# ======================================================================

def test_db_failure_during_token_check_is_503_not_401(client, monkeypatch):
    token = create_logged_in_user(client, name="Outage")
    real_get = db.session.get

    def failing_get(model, ident, *a, **kw):
        if model is User:
            raise RuntimeError("simulated database outage")
        return real_get(model, ident, *a, **kw)

    monkeypatch.setattr(db.session, "get", failing_get)
    resp = client.get("/api/trips", headers=auth_headers(token))
    assert resp.status_code == 503
    assert resp.get_json()["success"] is False
    assert "session" not in resp.get_json()["message"].lower()


def test_revoked_token_is_still_401(client):
    token = create_logged_in_user(client, name="Rev")
    assert client.patch("/api/auth/me", json={
        "password": "brandnewpass9", "currentPassword": "supersecret1"},
        headers=auth_headers(token)).status_code == 200
    resp = client.get("/api/trips", headers=auth_headers(token))
    assert resp.status_code == 401


# ======================================================================
# 4. Health + database fail-fast settings
# ======================================================================

def test_health_reports_rate_limit_store(client):
    body = client.get("/api/health").get_json()
    assert body["status"] == "healthy"
    assert body["database"] == "connected"
    assert body["redis"] == "memory"       # tests run without Redis


def test_health_degraded_when_redis_unreachable(client, monkeypatch):
    monkeypatch.setattr(limiter, "storage_state", lambda: "unavailable")
    resp = client.get("/api/health")
    assert resp.status_code == 200          # still serving traffic
    assert resp.get_json()["status"] == "degraded"


def test_database_fails_fast_settings():
    # conftest replaces Config.SQLALCHEMY_ENGINE_OPTIONS with SQLite options,
    # so load config/settings.py afresh to see what a deployment builds.
    import importlib.util
    from pathlib import Path

    path = Path(__file__).resolve().parents[2] / "backend" / "config" / "settings.py"
    spec = importlib.util.spec_from_file_location("settings_fresh", path)
    fresh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fresh)
    Fresh = fresh.Config
    opts = Fresh.SQLALCHEMY_ENGINE_OPTIONS
    assert opts["pool_timeout"] == Fresh.DB_POOL_TIMEOUT == 30
    assert opts["connect_args"]["connect_timeout"] == Fresh.DB_CONNECT_TIMEOUT == 10
    assert opts["connect_args"]["keepalives"] == 1
    assert opts["connect_args"]["tcp_user_timeout"] == 10000
    assert opts["pool_pre_ping"] is True



# ======================================================================
# 5. Early-warning alerting
# ======================================================================

@pytest.fixture
def alerts(monkeypatch):
    sent = []
    monkeypatch.setenv("ALERT_WEBHOOK_URL", "https://alerts.invalid/hook")
    monkeypatch.delenv("REDIS_URL", raising=False)
    alerting.reset_for_tests()
    previous = alerting.set_sender(sent.append)
    clock = {"t": 1_000_000.0}
    monkeypatch.setattr(alerting, "_now", lambda: clock["t"])
    monkeypatch.setattr(alerting, "_ensure_ticker", lambda: None)
    yield sent, clock
    alerting.set_sender(previous)
    alerting.reset_for_tests()


def test_alerting_disabled_without_webhook(monkeypatch):
    monkeypatch.delenv("ALERT_WEBHOOK_URL", raising=False)
    sent = []
    previous = alerting.set_sender(sent.append)
    try:
        for _ in range(50):
            alerting.record(alerting.DB_ERROR)
        alerting.check_recoveries()
    finally:
        alerting.set_sender(previous)
    assert sent == []


def test_threshold_opens_one_incident_without_storm(alerts):
    sent, clock = alerts
    for _ in range(2):
        alerting.record(alerting.DB_ERROR, "OperationalError")
    assert sent == []                                   # below threshold (3)
    for _ in range(40):
        alerting.record(alerting.DB_ERROR, "OperationalError")
        clock["t"] += 1
    assert len(sent) == 1                               # de-duplicated
    alert = sent[0]
    assert alert["kind"] == "alert" and alert["severity"] == "critical"
    assert alert["signal"] == "db_error" and alert["detail"] == "OperationalError"
    assert alert["service"] == "tripora-backend"
    assert alert["time"].endswith("Z")


def test_recovery_sent_once_after_quiet_window(alerts):
    sent, clock = alerts
    for _ in range(3):
        alerting.record(alerting.DB_ERROR)
    assert len(sent) == 1
    alerting.check_recoveries()
    assert len(sent) == 1                               # still failing
    clock["t"] += alerting.RULES[alerting.DB_ERROR].window + 1
    alerting.check_recoveries()
    alerting.check_recoveries()
    assert [m["kind"] for m in sent] == ["alert", "resolved"]
    assert "RESOLVED" in sent[1]["text"]
    # A new burst after recovery opens a NEW incident.
    for _ in range(3):
        alerting.record(alerting.DB_ERROR)
    assert [m["kind"] for m in sent] == ["alert", "resolved", "alert"]


class _FakeSharedStore:
    """Stand-in for the Redis store (shared counters + incident keys)."""

    def __init__(self):
        self.mem = alerting._MemoryStore()

    def add(self, *a):
        return self.mem.add(*a)

    def count(self, *a):
        return self.mem.count(*a)

    def try_open(self, *a):
        return self.mem.try_open(*a)

    def open_signals(self):
        return self.mem.open_signals()

    def try_close(self, *a):
        return self.mem.try_close(*a)


def test_incident_opened_during_redis_outage_still_recovers(alerts, monkeypatch):
    """Opened in process memory (Redis down); closed after Redis is back."""
    sent, clock = alerts
    for _ in range(3):
        alerting.record(alerting.DB_ERROR)          # no Redis: memory store
    assert [m["kind"] for m in sent] == ["alert"]
    monkeypatch.setattr(alerting, "_redis_store", _FakeSharedStore())
    monkeypatch.setattr(alerting, "_redis_checked", True)
    clock["t"] += alerting.RULES[alerting.DB_ERROR].window + 1
    alerting.check_recoveries()
    assert [m["kind"] for m in sent] == ["alert", "resolved"]


def test_signals_are_independent(alerts):
    sent, _ = alerts
    for _ in range(3):
        alerting.record(alerting.EMAIL_FAILURE)
    for _ in range(5):
        alerting.record(alerting.AI_FAILURE)
    assert sorted(m["signal"] for m in sent) == ["ai_failure", "email_failure"]


def test_alert_detail_is_sanitised_and_contains_no_secrets(alerts):
    sent, _ = alerts
    nasty = "victim@example.com token=eyJhbGci.secret code=123456 <b>"
    for _ in range(3):
        alerting.record(alerting.DB_ERROR, nasty)
    text_all = sent[0]["text"] + str(sent[0])
    assert "@" not in text_all and " " not in sent[0]["detail"]
    assert len(sent[0]["detail"]) <= 60
    assert "https://alerts.invalid" not in text_all     # webhook URL never echoed


def test_threshold_env_override(alerts, monkeypatch):
    sent, _ = alerts
    monkeypatch.setenv("ALERT_THRESHOLD_HTTP_5XX", "2")
    alerting.record(alerting.HTTP_5XX, "500")
    alerting.record(alerting.HTTP_5XX, "500")
    assert len(sent) == 1 and sent[0]["threshold"] == 2


def test_app_counts_5xx_and_429(alerts, client, monkeypatch, buckets):
    sent, _ = alerts
    monkeypatch.setenv("ALERT_THRESHOLD_HTTP_5XX", "2")
    monkeypatch.setenv("ALERT_THRESHOLD_HTTP_429", "3")
    import routes.trips as trips_module

    from .helpers import create_trip_and_get_id
    token = create_logged_in_user(client, name="Five")
    create_trip_and_get_id(client, token)
    monkeypatch.setattr(trips_module, "trip_to_dict",
                        lambda t: (_ for _ in ()).throw(RuntimeError("boom")))
    assert client.get("/api/trips", headers=auth_headers(token)).status_code == 500
    assert client.get("/api/trips", headers=auth_headers(token)).status_code == 500
    assert any(m["signal"] == "http_5xx" for m in sent)

    buckets(**{"auth__login": (1, 600)})
    for _ in range(4):
        client.post("/api/auth/login", json={"email": "a@b.co", "password": "x"})
    assert any(m["signal"] == "http_429" for m in sent)


def test_database_errors_are_counted_but_constraint_violations_are_not(
    alerts, app
):
    sent, _ = alerts
    for _ in range(3):
        with pytest.raises(Exception):
            db.session.execute(text("SELECT * FROM no_such_table_xyz"))
        db.session.rollback()
    assert [m["signal"] for m in sent] == ["db_error"]

    sent.clear()
    alerting.reset_for_tests()
    from .helpers import register as reg  # noqa: F401
    for _ in range(3):
        db.session.add(User(name="x", email="dup@example.com", password_hash="h"))
        with pytest.raises(Exception):
            db.session.flush()
            db.session.add(User(name="y", email="dup@example.com", password_hash="h"))
            db.session.flush()
        db.session.rollback()
    assert sent == []


def test_redis_failure_is_reported(alerts):
    sent, _ = alerts
    from services.rate_limiter import RateLimiter, StorageError

    class Broken:
        def increment(self, *a):
            raise StorageError("down")

        def get(self, *a):
            raise StorageError("down")

    rl = RateLimiter()
    rl.use_storage(Broken(), retry_seconds=0)
    rl.configure_bucket("x", 100, 60)
    for _ in range(3):
        rl.check("x", "k")
    assert [m["signal"] for m in sent] == ["redis_error"]


def test_signup_spike_alert(alerts, client, monkeypatch):
    sent, _ = alerts
    monkeypatch.setenv("ALERT_THRESHOLD_SIGNUP_SPIKE", "3")
    for i in range(3):
        register(client, name="S", email="spike{}@example.com".format(i))
    assert [m["signal"] for m in sent] == ["signup_spike"]


def test_email_delivery_failure_alert(alerts, client, monkeypatch):
    sent, _ = alerts
    monkeypatch.setattr(auth_routes, "send_verification_code",
                        lambda to, code: False)
    for i in range(3):
        register(client, name="E", email="mailfail{}@example.com".format(i))
    assert [m["signal"] for m in sent] == ["email_failure"]


def test_webhook_failure_never_breaks_requests(monkeypatch, client):
    monkeypatch.setenv("ALERT_WEBHOOK_URL", "http://127.0.0.1:9/unreachable")
    monkeypatch.setenv("ALERT_THRESHOLD_SIGNUP_SPIKE", "1")
    monkeypatch.delenv("REDIS_URL", raising=False)
    alerting.reset_for_tests()
    monkeypatch.setattr(alerting, "_ensure_ticker", lambda: None)
    try:
        # Real sender (background thread) against a closed port.
        assert register(client, name="W", email="w@example.com").status_code == 201
    finally:
        alerting.reset_for_tests()


def test_payload_formats(monkeypatch):
    calls = []

    class R:
        status_code = 204

    import httpx
    monkeypatch.setattr(httpx, "post", lambda url, **kw: calls.append((url, kw)) or R())
    payload = {"kind": "alert", "severity": "critical", "title": "T",
               "text": "line1\nline2"}
    for url, expect in (
        ("https://discord.com/api/webhooks/1/x", "content"),
        ("https://hooks.slack.com/services/x", "text"),
        ("https://ntfy.sh/tripora-x", None),
    ):
        monkeypatch.setenv("ALERT_WEBHOOK_URL", url)
        monkeypatch.delenv("ALERT_WEBHOOK_FORMAT", raising=False)
        alerting._default_send(payload)
        sent_url, kw = calls[-1]
        assert sent_url == url
        if expect:
            assert kw["json"][expect].startswith("line1")
        else:
            assert kw["content"] == b"line1\nline2"
            assert kw["headers"]["Priority"] == "high"
