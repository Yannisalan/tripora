"""Resend verification code: POST /api/auth/verify-email/resend (existing).

Server-side guarantees the Flutter "Send a new code" button relies on:

* only a signed-in session can ask (the address is the session's own; an
  e-mail in the body is ignored), so it cannot probe other accounts;
* 60 s cooldown answered as 429 ``resend_cooldown`` with ``retryAfter`` and
  ``Retry-After`` that agree;
* per-user request limit (5 / hour) answered as 429 with ``Retry-After``;
* each DELIVERED resend replaces the previous code: the old code stops
  working, the newest code verifies; attempts and expiry restart with it
  (a failed delivery keeps the previous code; see
  test_resend_delivery_safety.py);
* an already verified account gets ``alreadyVerified`` and no e-mail.
"""

from datetime import datetime, timedelta

import routes.auth as auth_routes
from config.database import db
from models.user import User

from .helpers import auth_headers, last_verification_code, login, register
from .test_audit_remediation import production_limits  # noqa: F401
from .conftest import SENT_VERIFICATION_CODES

EMAIL = "resend@example.com"
RESEND = "/api/auth/verify-email/resend"
VERIFY = "/api/auth/verify-email"


def _signup(client, email=EMAIL):
    assert register(client, name="R", email=email).status_code == 201
    body = login(client, email, "supersecret1").get_json()
    return auth_headers(body["accessToken"])


def _expire_cooldown(email=EMAIL):
    user = User.query.filter_by(email=email).first()
    user.email_verification_sent_at = datetime.utcnow() - timedelta(minutes=5)
    db.session.commit()


def _sent(email=EMAIL):
    return len(SENT_VERIFICATION_CODES.get(email, []))


def test_cooldown_answer_agrees_on_retry_after(client):
    headers = _signup(client)
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 429
    body = resp.get_json()
    assert body["error"] == "resend_cooldown"
    assert 1 <= body["retryAfter"] <= 61
    assert int(resp.headers["Retry-After"]) == body["retryAfter"]
    assert _sent() == 1                           # only the registration e-mail


def test_old_code_fails_and_newest_code_verifies(client, monkeypatch):
    codes = iter(["111111", "222222"])
    monkeypatch.setattr(auth_routes, "_new_numeric_code", lambda: next(codes))
    headers = _signup(client)
    assert last_verification_code(EMAIL) == "111111"
    _expire_cooldown()

    resent = client.post(RESEND, headers=headers)
    assert resent.status_code == 200
    assert resent.get_json()["success"] is True
    assert last_verification_code(EMAIL) == "222222"

    old = client.post(VERIFY, json={"code": "111111"}, headers=headers)
    assert old.status_code == 400
    new = client.post(VERIFY, json={"code": "222222"}, headers=headers)
    assert new.status_code == 200
    assert new.get_json()["user"]["emailVerified"] is True


def test_expired_code_then_resend_then_verify(client):
    headers = _signup(client)
    user = User.query.filter_by(email=EMAIL).first()
    user.email_verification_expires_at = datetime.utcnow() - timedelta(seconds=1)
    user.email_verification_sent_at = datetime.utcnow() - timedelta(minutes=31)
    db.session.commit()

    expired = client.post(VERIFY, json={"code": last_verification_code(EMAIL)},
                          headers=headers)
    assert expired.status_code == 400
    assert expired.get_json()["error"] == "code_expired"

    assert client.post(RESEND, headers=headers).status_code == 200
    assert client.post(VERIFY, json={"code": last_verification_code(EMAIL)},
                       headers=headers).status_code == 200


def test_locked_code_is_replaced_by_resend(client):
    headers = _signup(client)
    good = last_verification_code(EMAIL)
    wrong = "000000" if good != "000000" else "999999"
    for _ in range(5):
        client.post(VERIFY, json={"code": wrong}, headers=headers)
    locked = client.post(VERIFY, json={"code": good}, headers=headers)
    assert locked.status_code == 400 and locked.get_json()["error"] == "code_expired"

    _expire_cooldown()
    assert client.post(RESEND, headers=headers).status_code == 200
    assert client.post(VERIFY, json={"code": last_verification_code(EMAIL)},
                       headers=headers).status_code == 200


def test_per_user_request_limit(client, production_limits, monkeypatch):  # noqa: F811
    monkeypatch.setattr(auth_routes, "VERIFY_RESEND_COOLDOWN_SECONDS", 0)
    headers = _signup(client)
    statuses = [client.post(RESEND, headers=headers) for _ in range(7)]
    codes = [r.status_code for r in statuses]
    # Whichever server limit trips first (the 5/hour per-user request bucket,
    # or the 5/hour per-inbox e-mail budget, which also counts the
    # registration e-mail), the answer is 429 with a wait, never 5xx.
    assert codes[0] == 200
    assert set(codes) <= {200, 429}
    first_429 = codes.index(429)
    assert 4 <= first_429 <= 5, codes
    assert all(c == 429 for c in codes[first_429:]), codes
    for r in statuses[first_429:]:
        assert int(r.headers["Retry-After"]) > 0


def test_body_email_is_ignored_and_reveals_nothing(client):
    """The code always goes to the session's own address."""
    other = "someone-else@example.com"
    assert register(client, name="O", email=other).status_code == 201
    headers = _signup(client)
    _expire_cooldown()
    before_other = _sent(other)

    resp = client.post(RESEND, json={"email": other}, headers=headers)
    assert resp.status_code == 200
    assert _sent(other) == before_other           # nothing sent to the other
    assert _sent(EMAIL) == 2
    assert other not in str(resp.get_json())


def test_already_verified_sends_nothing(client):
    headers = _signup(client)
    assert client.post(VERIFY, json={"code": last_verification_code(EMAIL)},
                       headers=headers).status_code == 200
    before = _sent()
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 200
    assert resp.get_json()["alreadyVerified"] is True
    assert _sent() == before


def test_requires_a_session(client):
    assert client.post(RESEND).status_code == 401
    assert client.post(RESEND, json={"email": EMAIL}).status_code == 401


def test_delivery_failure_is_503_and_previous_code_still_works(client, monkeypatch):
    headers = _signup(client)
    first = last_verification_code(EMAIL)
    _expire_cooldown()
    monkeypatch.setattr(auth_routes, "send_verification_code", lambda to, code: False)
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 503
    assert resp.get_json()["success"] is False
    # The replacement was never delivered, so the previous code was kept.
    assert client.post(VERIFY, json={"code": first}, headers=headers).status_code == 200
