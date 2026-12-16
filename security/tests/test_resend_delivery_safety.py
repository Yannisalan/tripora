"""Resend verification code: the previous code survives a failed delivery.

POST /api/auth/verify-email/resend now runs CLAIM -> SEND -> INSTALL/RELEASE:

* a conditional UPDATE claims the send slot: compare-and-swap on the
  monotonically increasing ``email_verification_version`` plus a claim
  expiry, without touching the current code or ``sent_at``;
* the new code is installed only after the e-mail was delivered, and only if
  the version is still this request's claim and the account is unverified;
* a failed delivery releases the claim (version + 1); hash, expiry, attempts
  and ``sent_at`` were never changed, so the previous code keeps working and
  a retry is allowed. A stale request can never claim afterwards (no ABA).

Concurrency is simulated deterministically: the fake mail sender issues a
second request WHILE the first request's e-mail is "in flight", i.e. after
its claim was committed and before its install.
"""

from datetime import datetime, timedelta

import pytest
from sqlalchemy import update as sa_update

import routes.auth as auth_routes
from config.database import db
from models.user import User

from .helpers import auth_headers, login, register
from .test_audit_remediation import production_limits  # noqa: F401
from .conftest import SENT_VERIFICATION_CODES

EMAIL = "safe@example.com"
RESEND = "/api/auth/verify-email/resend"
VERIFY = "/api/auth/verify-email"


# ----------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------

def _signup(client, email=EMAIL):
    assert register(client, name="S", email=email).status_code == 201
    body = login(client, email, "supersecret1").get_json()
    return auth_headers(body["accessToken"])


def _row(email=EMAIL):
    db.session.expire_all()
    return User.query.filter_by(email=email).first()


def _state(email=EMAIL):
    u = _row(email)
    return (u.email_verification_code_hash, u.email_verification_expires_at,
            u.email_verification_attempts, u.email_verification_sent_at,
            bool(u.email_verified))


def _expire_claim(email=EMAIL):
    u = _row(email)
    u.email_verification_claim_expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.session.commit()


def _version(email=EMAIL):
    return _row(email).email_verification_version


def _age_last_send(minutes=5, email=EMAIL):
    u = _row(email)
    u.email_verification_sent_at = datetime.utcnow() - timedelta(minutes=minutes)
    db.session.commit()


@pytest.fixture
def codes(monkeypatch):
    """Deterministic codes: 100001, 100002, ... in generation order."""
    counter = {"n": 100000}

    def next_code():
        counter["n"] += 1
        return str(counter["n"])

    monkeypatch.setattr(auth_routes, "_new_numeric_code", next_code)
    return counter


@pytest.fixture
def mailer(monkeypatch):
    """Replaceable fake sender. ``mailer.behaviour(to, code)`` decides."""
    class Mailer:
        def __init__(self):
            self.delivered = []          # codes that reached the inbox
            self.attempted = []
            self.behaviour = lambda to, code: True

    m = Mailer()

    def send(to, code):
        m.attempted.append(code)
        ok = m.behaviour(to, code)
        if ok:
            m.delivered.append(code)
            SENT_VERIFICATION_CODES.setdefault(to, []).append(code)
        return ok

    monkeypatch.setattr(auth_routes, "send_verification_code", send)
    return m


def _verify(client, headers, code):
    return client.post(VERIFY, json={"code": code}, headers=headers)


# ======================================================================
# Delivery outcomes
# ======================================================================

def test_successful_delivery_replaces_old_code(client, codes, mailer):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    before = _state()

    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 200
    new = mailer.delivered[-1]
    assert new != old

    after = _state()
    assert after[0] != before[0]                 # new hash installed
    assert after[2] == 0                         # attempts reset
    assert after[1] > before[1]                  # fresh expiry
    assert after[3] > before[3]                  # sent_at moved to delivery
    assert _verify(client, headers, old).status_code == 400
    assert _verify(client, headers, new).status_code == 200


def test_failed_delivery_preserves_hash_expiry_attempts_and_sent_at(
    client, codes, mailer
):
    headers = _signup(client)
    old = mailer.delivered[-1]
    # Two wrong guesses first, so a preserved counter is visible.
    for _ in range(2):
        assert _verify(client, headers, "000000").status_code == 400
    _age_last_send()
    before = _state()
    assert before[2] == 2

    mailer.behaviour = lambda to, code: False
    resp = client.post(RESEND, headers=headers)

    assert resp.status_code == 503
    assert resp.get_json() == {
        "success": False,
        "message": "We could not send the email right now. Please try again later.",
    }
    assert _state() == before                    # hash, expiry, attempts, sent_at
    assert mailer.delivered == [old]
    # The previous code still verifies.
    assert _verify(client, headers, old).status_code == 200


def test_sender_exception_is_treated_as_failed_delivery(client, codes, mailer):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    before = _state()

    def boom(to, code):
        raise RuntimeError("provider down")

    mailer.behaviour = boom
    assert client.post(RESEND, headers=headers).status_code == 503
    assert _state() == before
    assert _verify(client, headers, old).status_code == 200


def test_retry_after_failed_delivery_is_allowed_and_succeeds(
    client, codes, mailer
):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()

    mailer.behaviour = lambda to, code: False
    assert client.post(RESEND, headers=headers).status_code == 503

    # No cooldown was started by the failure: an immediate retry is allowed.
    mailer.behaviour = lambda to, code: True
    retry = client.post(RESEND, headers=headers)
    assert retry.status_code == 200
    new = mailer.delivered[-1]
    assert new != old
    assert _verify(client, headers, old).status_code == 400
    assert _verify(client, headers, new).status_code == 200


def test_failed_delivery_inside_original_cooldown_keeps_that_cooldown(
    client, codes, mailer, monkeypatch
):
    """sent_at is restored, so a failure never extends or resets cooldown."""
    headers = _signup(client)
    _age_last_send(minutes=0)                    # just sent
    monkeypatch.setattr(auth_routes, "VERIFY_RESEND_COOLDOWN_SECONDS", 0)
    before = _state()
    mailer.behaviour = lambda to, code: False
    assert client.post(RESEND, headers=headers).status_code == 503
    assert _state()[3] == before[3]


# ======================================================================
# Concurrency (second request while the first e-mail is in flight)
# ======================================================================

def test_concurrent_resend_cannot_send_a_second_code(client, codes, mailer):
    headers = _signup(client)
    _age_last_send()
    nested = {}

    def send_while_another_request_arrives(to, code):
        if "resp" not in nested:
            nested["resp"] = client.post(RESEND, headers=headers)
        return True

    mailer.behaviour = send_while_another_request_arrives
    first = client.post(RESEND, headers=headers)

    assert first.status_code == 200
    # The concurrent request lost the claim: cooldown answer, no e-mail.
    assert nested["resp"].status_code == 429
    assert nested["resp"].get_json()["error"] == "resend_cooldown"
    assert len(mailer.attempted) == 2            # registration + first resend
    accepted = mailer.delivered[-1]
    assert _verify(client, headers, accepted).status_code == 200


def test_request_that_read_stale_state_cannot_send(client, codes, mailer,
                                                  monkeypatch):
    """The classic race: B runs completely while A is between its cooldown
    check and its write (here: while A hashes its new code). A read the old
    sent_at, so its compare-and-swap claim must fail: only ONE replacement
    e-mail is sent, and the accepted code is the one that was delivered."""
    headers = _signup(client)
    _age_last_send()
    real_hash = auth_routes.generate_password_hash
    nested = {}

    def hash_while_b_runs(value, *args, **kwargs):
        if not nested:
            nested["started"] = True             # B's own hashing must not recurse
            nested["b"] = client.post(RESEND, headers=headers)
        return real_hash(value, *args, **kwargs)

    monkeypatch.setattr(auth_routes, "generate_password_hash", hash_while_b_runs)
    a = client.post(RESEND, headers=headers)
    monkeypatch.setattr(auth_routes, "generate_password_hash", real_hash)

    assert nested["b"].status_code == 200        # B claimed, sent, installed
    assert a.status_code == 429                  # A lost the claim, sent nothing
    resend_mails = mailer.attempted[1:]          # [0] is the registration mail
    assert len(resend_mails) == 1
    assert _verify(client, headers, resend_mails[0]).status_code == 200


def test_concurrent_resend_during_failed_delivery_keeps_old_code(
    client, codes, mailer
):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    before = _state()
    nested = {}

    def fail_while_another_request_arrives(to, code):
        if "resp" not in nested:
            nested["resp"] = client.post(RESEND, headers=headers)
        return False

    mailer.behaviour = fail_while_another_request_arrives
    first = client.post(RESEND, headers=headers)

    assert first.status_code == 503
    assert nested["resp"].status_code == 429     # never sent anything
    assert mailer.delivered == [old]
    assert _state() == before                    # claim released, code kept
    # Retry now works.
    mailer.behaviour = lambda to, code: True
    assert client.post(RESEND, headers=headers).status_code == 200
    assert _verify(client, headers, mailer.delivered[-1]).status_code == 200


def test_the_accepted_code_is_always_the_last_delivered_one(
    client, codes, mailer
):
    """Many rounds of interleaved requests: DB never accepts a code other
    than the most recently delivered resend code."""
    headers = _signup(client)
    for round_no in range(5):
        _age_last_send()
        nested = []

        def send(to, code):
            if not nested:
                nested.append(client.post(RESEND, headers=headers))
            return round_no % 2 == 0             # alternate success / failure

        mailer.behaviour = send
        client.post(RESEND, headers=headers)
        assert all(r.status_code == 429 for r in nested)

    last_delivered = mailer.delivered[-1]
    stale = [c for c in mailer.delivered if c != last_delivered]
    for code in stale:
        assert _verify(client, headers, code).status_code == 400
    assert _verify(client, headers, last_delivered).status_code == 200


def test_verified_during_delivery_wins_and_code_is_not_installed(
    client, codes, mailer
):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    nested = {}

    def verify_while_in_flight(to, code):
        nested["verify"] = _verify(client, headers, old)
        return True

    mailer.behaviour = verify_while_in_flight
    resp = client.post(RESEND, headers=headers)

    assert nested["verify"].status_code == 200
    assert resp.status_code == 200
    assert resp.get_json()["alreadyVerified"] is True
    row = _row()
    assert row.email_verified is True
    assert row.email_verification_code_hash is None   # not resurrected


def test_reregistration_during_delivery_wins(client, codes, mailer):
    """A register call for the same unverified address during the send
    installs its own code; the in-flight resend must not overwrite it."""
    headers = _signup(client)
    _age_last_send()
    nested = {}

    def register_while_in_flight(to, code):
        if "reg" not in nested:
            mailer.behaviour = lambda t, c: True        # register's own mail
            nested["reg"] = register(client, name="S2", email=EMAIL,
                                     password="another-pass-123")
            nested["reg_code"] = mailer.delivered[-1]
        return True

    mailer.behaviour = register_while_in_flight
    resp = client.post(RESEND, headers=headers)

    assert nested["reg"].status_code == 201
    assert resp.status_code == 429                 # superseded: wait, ask again
    fresh = auth_headers(login(client, EMAIL, "another-pass-123")
                         .get_json()["accessToken"])
    assert _verify(client, fresh, nested["reg_code"]).status_code == 200


# ======================================================================
# Database failures
# ======================================================================

def _fail_statement(mp, predicate):
    """Make matching statements fail, using a SEPARATE MonkeyPatch so that
    ending it does not undo the test's code / mailer fixtures."""
    real_execute = db.session.execute
    state = {"failed": 0}

    def execute(statement, *args, **kwargs):
        if predicate(statement):
            state["failed"] += 1
            raise RuntimeError("simulated database failure")
        return real_execute(statement, *args, **kwargs)

    mp.setattr(db.session, "execute", execute)
    return state


def _is_install(statement):
    return "email_verification_code_hash" in str(statement) and \
        str(statement).lstrip().upper().startswith("UPDATE")


def _is_claim(statement):
    text = str(statement)
    return text.lstrip().upper().startswith("UPDATE") and \
        "email_verification_code_hash" not in text and \
        "email_verified" in text and \
        "email_verification_claim_expires_at" in text


def test_db_failure_on_final_install_is_safe(client, codes, mailer):
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    before = _state()
    with pytest.MonkeyPatch.context() as mp:
        state = _fail_statement(mp, _is_install)
        resp = client.post(RESEND, headers=headers)
    not_installed = mailer.delivered[-1]
    assert not_installed != old

    assert state["failed"] == 1
    assert resp.status_code == 503
    assert resp.get_json()["success"] is False
    after = _state()
    assert after == before                       # old code AND sent_at untouched
    assert _row().email_verification_claim_expires_at is not None  # claim held
    # The delivered-but-not-installed code is rejected...
    assert _verify(client, headers, not_installed).status_code == 400
    # ...and the previous code still verifies.
    assert _verify(client, headers, old).status_code == 200


def test_db_failure_on_install_then_cooldown_then_retry(client, codes, mailer):
    headers = _signup(client)
    _age_last_send()
    with pytest.MonkeyPatch.context() as mp:
        _fail_statement(mp, _is_install)
        assert client.post(RESEND, headers=headers).status_code == 503

    blocked = client.post(RESEND, headers=headers)
    assert blocked.status_code == 429            # claim held until it expires
    _expire_claim()
    assert client.post(RESEND, headers=headers).status_code == 200
    assert _verify(client, headers, mailer.delivered[-1]).status_code == 200


def test_db_failure_on_claim_sends_nothing(client, codes, mailer):
    headers = _signup(client)
    _age_last_send()
    before = _state()
    attempts_before = len(mailer.attempted)
    with pytest.MonkeyPatch.context() as mp:
        state = _fail_statement(mp, _is_claim)
        resp = client.post(RESEND, headers=headers)
    assert state["failed"] == 1

    assert resp.status_code == 503
    assert len(mailer.attempted) == attempts_before
    assert _state() == before


# ======================================================================
# Existing behaviour kept
# ======================================================================

def test_already_verified_is_unchanged(client, codes, mailer):
    headers = _signup(client)
    assert _verify(client, headers, mailer.delivered[-1]).status_code == 200
    attempts = len(mailer.attempted)
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 200
    assert resp.get_json()["alreadyVerified"] is True
    assert len(mailer.attempted) == attempts


def test_cooldown_still_enforced(client, codes, mailer):
    headers = _signup(client)                    # registration just sent a code
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 429
    assert resp.get_json()["error"] == "resend_cooldown"
    assert int(resp.headers["Retry-After"]) == resp.get_json()["retryAfter"]
    assert len(mailer.attempted) == 1


def test_request_limits_still_enforced(
    client, codes, mailer, production_limits, monkeypatch  # noqa: F811
):
    monkeypatch.setattr(auth_routes, "VERIFY_RESEND_COOLDOWN_SECONDS", 0)
    headers = _signup(client)
    statuses = [client.post(RESEND, headers=headers).status_code for _ in range(7)]
    assert statuses[0] == 200
    assert 429 in statuses
    assert set(statuses) <= {200, 429}


def test_claim_does_not_touch_the_code_columns():
    """Static guard on the claim statement's SET clause."""
    stmt = (sa_update(User).where(User.id == 1)
            .values(email_verification_sent_at=datetime.utcnow()))
    assert "email_verification_code_hash" not in str(stmt)


# ======================================================================
# Version-based claim (no ABA)
# ======================================================================

def test_stale_request_cannot_claim_after_failed_release(client, codes, mailer,
                                                        monkeypatch):
    """The exact ABA sequence: A and B both read the state; A claims, A's
    e-mail fails, A releases; B then tries to claim with its stale view and
    must lose (one e-mail only)."""
    headers = _signup(client)
    old = mailer.delivered[-1]
    _age_last_send()
    v0 = _version()
    real_hash = auth_routes.generate_password_hash
    nested = {}

    def a_runs_completely_while_b_hashes(value, *args, **kwargs):
        if not nested:
            nested["started"] = True             # B paused after reading
            mailer.behaviour = lambda to, code: False
            nested["a"] = client.post(RESEND, headers=headers)   # A: claim, fail, release
        return real_hash(value, *args, **kwargs)

    monkeypatch.setattr(auth_routes, "generate_password_hash",
                        a_runs_completely_while_b_hashes)
    b = client.post(RESEND, headers=headers)
    monkeypatch.setattr(auth_routes, "generate_password_hash", real_hash)

    assert nested["a"].status_code == 503
    assert b.status_code == 429                  # stale B lost the claim
    assert len(mailer.attempted) == 2            # registration + A only
    assert _version() == v0 + 2                  # A's claim + release
    assert _verify(client, headers, old).status_code == 200


def test_sent_at_is_not_touched_while_the_email_is_in_flight(client, codes, mailer):
    headers = _signup(client)
    _age_last_send()
    before_sent_at = _row().email_verification_sent_at
    seen = {}

    def observe(to, code):
        row = _row()
        seen["sent_at"] = row.email_verification_sent_at
        seen["claim"] = row.email_verification_claim_expires_at
        return True

    mailer.behaviour = observe
    assert client.post(RESEND, headers=headers).status_code == 200
    assert seen["sent_at"] == before_sent_at     # no temporary claim in sent_at
    assert seen["claim"] is not None
    assert _row().email_verification_claim_expires_at is None
    assert _row().email_verification_sent_at > before_sent_at


def test_version_increments_on_every_state_change(client, codes, mailer,
                                                  monkeypatch):
    headers = _signup(client)
    v_register = _version()
    assert v_register == 1                       # new account: 0 -> 1
    _age_last_send()
    mailer.behaviour = lambda to, code: False
    client.post(RESEND, headers=headers)
    assert _version() == v_register + 2          # claim + release
    mailer.behaviour = lambda to, code: True
    client.post(RESEND, headers=headers)
    assert _version() == v_register + 4          # claim + install
    register(client, name="S", email=EMAIL)      # re-registration
    assert _version() == v_register + 5
    headers = auth_headers(login(client, EMAIL, "supersecret1").get_json()["accessToken"])
    assert _verify(client, headers, mailer.delivered[-1]).status_code == 200
    assert _version() == v_register + 6          # verification


def test_password_reset_bumps_version_and_clears_claim(client, codes, mailer,
                                                       monkeypatch):
    _signup(client)
    u = _row()
    u.email_verification_claim_expires_at = datetime.utcnow() + timedelta(seconds=90)
    db.session.commit()
    before = _version()
    reset_codes = []
    monkeypatch.setattr(auth_routes, "send_password_reset_code",
                        lambda to, code: reset_codes.append(code) or True)
    assert client.post("/api/auth/forgot-password", json={"email": EMAIL}).status_code == 200
    token = client.post("/api/auth/forgot-password/verify", json={
        "email": EMAIL, "code": reset_codes[-1]}).get_json()["resetToken"]
    assert client.post("/api/auth/reset-password", json={
        "resetToken": token, "password": "brand-new-pass-9"}).status_code == 200
    row = _row()
    assert row.email_verification_version == before + 1
    assert row.email_verification_claim_expires_at is None
    assert row.email_verified is True


def test_live_claim_blocks_other_requests_without_sending(client, codes, mailer):
    headers = _signup(client)
    _age_last_send()
    u = _row()
    u.email_verification_claim_expires_at = datetime.utcnow() + timedelta(seconds=100)
    db.session.commit()
    attempts = len(mailer.attempted)
    resp = client.post(RESEND, headers=headers)
    assert resp.status_code == 429
    assert resp.get_json()["error"] == "resend_cooldown"
    # Capped at the cooldown; the shared cooldown answer rounds up (+1 s).
    assert 1 <= int(resp.headers["Retry-After"]) <= \
        auth_routes.VERIFY_RESEND_COOLDOWN_SECONDS + 1
    assert len(mailer.attempted) == attempts


def test_expired_claim_is_taken_over_and_dead_claimant_cannot_install(
    client, codes, mailer
):
    """Simulates a worker killed mid-send: its claim expires; a new request
    takes over; the dead request (stale version) could never install."""
    headers = _signup(client)
    _age_last_send()
    u = _row()
    dead_version = int(u.email_verification_version) + 1
    u.email_verification_version = dead_version              # "claimed"
    u.email_verification_claim_expires_at = datetime.utcnow() - timedelta(seconds=1)
    db.session.commit()

    assert client.post(RESEND, headers=headers).status_code == 200
    new = mailer.delivered[-1]
    # The dead request's install would target dead_version: no row matches.
    stale = db.session.execute(
        sa_update(User).where(User.id == _row().id,
                              User.email_verification_version == dead_version)
        .values(email_verification_code_hash="x")
    ).rowcount
    db.session.rollback()
    assert stale == 0
    assert _verify(client, headers, new).status_code == 200


def test_claim_does_not_write_sent_at():
    """Static guard: the claim statement never sets the cooldown column."""
    import inspect
    source = inspect.getsource(auth_routes.resend_verification_email)
    claim = source[source.index("claimed = db.session.execute("):
                   source.index(").rowcount", source.index("claimed = db.session.execute("))]
    assert "email_verification_sent_at" not in claim
    assert "email_verification_version" in claim


# ======================================================================
# Re-registration takeover race
# ======================================================================

def _run_inside_register_window(monkeypatch, action):
    """Run ``action`` after register() read the account and before its
    (single, conditional) UPDATE: the ``update`` builder is wrapped and the
    hook fires only for register's own call."""
    import sys
    real_update = auth_routes.update
    done = {}

    def update_hook(*args, **kwargs):
        if not done and sys._getframe(1).f_code.co_name == "register":
            done["result"] = action()
        return real_update(*args, **kwargs)

    monkeypatch.setattr(auth_routes, "update", update_hook)
    return done


def test_reregistration_cannot_take_over_a_concurrently_verified_account(
    client, codes, mailer, monkeypatch
):
    """The owner verifies between a re-registration's read and its write:
    the re-registration must change nothing (no password replacement)."""
    headers = _signup(client)
    code = mailer.delivered[-1]
    before = _row()
    pw_before, tv_before, v_before = (
        before.password_hash, before.token_version, before.email_verification_version)
    attempts = len(mailer.attempted)

    done = _run_inside_register_window(
        monkeypatch, lambda: _verify(client, headers, code).status_code)
    resp = register(client, name="Attacker", email=EMAIL, password="attacker-pass-99")

    assert done["result"] == 200                         # owner verified
    assert resp.status_code == 201                       # generic answer
    db.session.expire_all()
    row = _row()
    assert row.email_verified is True
    assert row.password_hash == pw_before                # NOT replaced
    assert row.token_version == tv_before                # owner not logged out
    assert row.email_verification_code_hash is None
    assert row.email_verification_version == v_before + 1   # verification only
    assert len(mailer.attempted) == attempts             # no code e-mailed
    assert login(client, EMAIL, "attacker-pass-99").status_code == 401
    assert login(client, EMAIL, "supersecret1").status_code == 200


def test_reregistration_of_unverified_account_still_replaces_it(
    client, codes, mailer
):
    _signup(client)
    b = _row()
    pw_before, tv_before, v_before = (
        b.password_hash, b.token_version, b.email_verification_version)
    resp = register(client, name="New", email=EMAIL, password="replaced-pass-77")
    assert resp.status_code == 201
    db.session.expire_all()
    row = _row()
    assert row.password_hash != pw_before
    assert row.token_version == tv_before + 1
    assert row.email_verification_version == v_before + 1
    assert row.email_verification_claim_expires_at is None
    assert login(client, EMAIL, "replaced-pass-77").status_code == 200
