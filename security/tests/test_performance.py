"""Performance guards: query counts, provider caching and index definitions.

The counts are upper bounds on SQL statements per request. They exist to
catch an N+1 query or a reintroduced re-read, not to pin exact numbers.
"""

import os
import uuid
from contextlib import contextmanager
from datetime import date

import pytest
from sqlalchemy import event

from config.database import db

from .helpers import auth_headers, create_logged_in_user, create_trip_and_get_id

EXPENSE = {
    "amount": 12.5, "currency": "USD", "category": "food",
    "date": "2026-09-02", "paymentMethod": "card",
}
ADMIN = auth_headers("tripora-test-admin-token")


@contextmanager
def recorded_sql(app):
    statements = []

    def record(conn, cursor, statement, parameters, context, executemany):
        statements.append(statement)

    with app.app_context():
        engine = db.engine
    event.listen(engine, "before_cursor_execute", record)
    try:
        yield statements
    finally:
        event.remove(engine, "before_cursor_execute", record)


def selects(statements, table):
    return [
        s for s in statements
        if s.lstrip().upper().startswith("SELECT") and "FROM {}".format(table) in s
    ]


# ----------------------------------------------------------------------
# Query counts
# ----------------------------------------------------------------------

def test_list_queries_do_not_grow_with_the_number_of_rows(app, client):
    token = create_logged_in_user(client, email="perf-list@example.com")
    headers = auth_headers(token)
    trip_id = create_trip_and_get_id(client, token)
    client.post("/api/trips/{}/expenses".format(trip_id), json=EXPENSE, headers=headers)

    paths = ("/api/trips", "/api/trips/{}/expenses".format(trip_id))
    few = []
    for path in paths:
        with recorded_sql(app) as sql:
            assert client.get(path, headers=headers).status_code == 200
        few.append(len(sql))

    for _ in range(6):
        create_trip_and_get_id(client, token)
        client.post(
            "/api/trips/{}/expenses".format(trip_id), json=EXPENSE, headers=headers)

    for path, before in zip(paths, few):
        with recorded_sql(app) as sql:
            assert client.get(path, headers=headers).status_code == 200
        assert len(sql) == before, path


def test_writes_do_not_read_the_saved_row_again(app, client):
    token = create_logged_in_user(client, email="perf-write@example.com")
    headers = auth_headers(token)
    trip_id = create_trip_and_get_id(client, token)

    with recorded_sql(app) as sql:
        response = client.post(
            "/api/trips/{}/expenses".format(trip_id), json=EXPENSE, headers=headers)
    assert response.status_code == 201
    created = response.get_json()["expense"]
    assert created["id"] and created["createdAt"]
    assert selects(sql, "trip_expenses") == []

    with recorded_sql(app) as sql:
        response = client.patch(
            "/api/expenses/{}".format(created["id"]), json={"amount": 99}, headers=headers)
    assert response.get_json()["expense"]["amount"] == 99
    assert len(selects(sql, "trip_expenses")) == 1  # the ownership lookup


def test_write_responses_match_what_was_stored(client):
    token = create_logged_in_user(client, email="perf-same@example.com")
    headers = auth_headers(token)
    trip_id = create_trip_and_get_id(client, token)
    trip = client.get("/api/trips/{}".format(trip_id), headers=headers).get_json()["trip"]

    updated = client.patch("/api/trips/{}".format(trip_id), headers=headers, json={
        "destination": "Lisbon, Portugal", "startDate": trip["startDate"],
        "endDate": trip["endDate"], "travelers": 3, "budget": "Luxury",
        "interests": ["Food"],
    }).get_json()["trip"]
    stored = client.get("/api/trips/{}".format(trip_id), headers=headers).get_json()["trip"]
    assert updated == stored


def test_expense_and_admin_lists_do_not_load_itineraries(app, client):
    token = create_logged_in_user(client, email="perf-cols@example.com")
    trip_id = create_trip_and_get_id(client, token)

    for path, headers in (
        ("/api/trips/{}/expenses".format(trip_id), auth_headers(token)),
        ("/api/admin/trips", ADMIN),
    ):
        with recorded_sql(app) as sql:
            assert client.get(path, headers=headers).status_code == 200
        assert not any("itinerary" in s for s in sql), path


def test_admin_stats_figures(app, client):
    from models.activity_log import ActivityLog

    token = create_logged_in_user(client, email="perf-stats@example.com")
    create_trip_and_get_id(client, token)
    with app.app_context():
        for kind, count in (("page_view", 2), ("api_request", 3), ("other", 4)):
            for _ in range(count):
                db.session.add(ActivityLog(event_type=kind, path="/x"))
        db.session.commit()

    with recorded_sql(app) as sql:
        stats = client.get("/api/admin/stats", headers=ADMIN).get_json()["stats"]
    assert stats["users"] == {"total": 1, "verified": 1, "recent7d": 1}
    assert stats["trips"] == {"total": 1}
    assert stats["activity"] == {"pageViews": 2, "apiRequests": 3}
    assert len(selects(sql, "activity_logs")) == 1


def test_cli_admin_list_uses_one_query(app):
    from models.admin_security import AdminMfa
    from models.user import User

    with app.app_context():
        for i in range(4):
            db.session.add(User(
                name="A", email="adm{}@example.com".format(i), role="admin",
                email_verified=True))
        db.session.flush()
        first = User.query.order_by(User.id).first()
        db.session.add(AdminMfa(user_id=first.id, secret_encrypted="x"))
        db.session.commit()

    with recorded_sql(app) as sql:
        result = app.test_cli_runner().invoke(args=["admin", "list"])
    assert result.exit_code == 0, result.output
    assert result.output.count("@example.com") == 4
    assert len(selects(sql, "users")) == 1
    assert selects(sql, "admin_mfa") == []


# ----------------------------------------------------------------------
# Transactions and clean-up
# ----------------------------------------------------------------------

def test_generation_holds_no_transaction_during_the_ai_call(client, monkeypatch):
    import routes.trips as trips_module

    token = create_logged_in_user(client, email="perf-ai@example.com")
    original = trips_module.generate_itinerary
    seen = []

    def spy(*args, **kwargs):
        seen.append(db.session().in_transaction())
        return original(*args, **kwargs)

    monkeypatch.setattr(trips_module, "generate_itinerary", spy)
    create_trip_and_get_id(client, token)
    assert seen == [False]


def test_deleting_a_trip_removes_its_stored_forecast(app, client):
    from models.weather_cache import WeatherCache

    token = create_logged_in_user(client, email="perf-del@example.com")
    trip_id = create_trip_and_get_id(client, token)
    other_id = create_trip_and_get_id(client, token)
    with app.app_context():
        for tid in (trip_id, other_id):
            db.session.add(WeatherCache(
                trip_id=tid, destination="Paris", start_date=date.today(),
                end_date=date.today(), data={}))
        db.session.commit()

    assert client.delete(
        "/api/trips/{}".format(trip_id), headers=auth_headers(token)).status_code == 200
    with app.app_context():
        assert [r.trip_id for r in WeatherCache.query.all()] == [other_id]


# ----------------------------------------------------------------------
# Shared cache
# ----------------------------------------------------------------------

class _BrokenRedis:
    def __init__(self):
        self.calls = 0

    def pipeline(self, **_):
        self.calls += 1
        raise ConnectionError("down")

    def set(self, *_, **__):
        self.calls += 1
        raise ConnectionError("down")


def test_cache_works_without_redis_and_does_not_hammer_it():
    from services.cache import Cache

    broken = _BrokenRedis()
    cache = Cache()
    cache.use_redis(broken)
    assert cache.get("k") is None
    cache.set("k", {"a": 1}, 60)
    assert cache.get("k") == {"a": 1}
    cache.get("other")
    assert broken.calls == 1, "skipped while in its cooldown"


def test_cache_entries_expire_are_bounded_and_are_copies(monkeypatch):
    import services.cache as module

    now = [1000.0]
    monkeypatch.setattr(module.time, "time", lambda: now[0])
    monkeypatch.setattr(module, "MAX_LOCAL_ENTRIES", 3)
    cache = module.Cache()

    cache.set("k", {"list": [1]}, 60)
    cache.get("k")["list"].append(2)
    assert cache.get("k") == {"list": [1]}, "callers cannot change the entry"
    now[0] += 61
    assert cache.get("k") is None

    for i in range(5):
        cache.set(str(i), i, 60)
    assert [cache.get(str(i)) for i in range(5)] == [None, None, 2, 3, 4]


@pytest.mark.skipif(
    not os.getenv("TRIPORA_TEST_REDIS_URL"), reason="TRIPORA_TEST_REDIS_URL not set")
def test_cache_is_shared_through_redis():
    import redis
    from services.cache import Cache

    client = redis.Redis.from_url(os.environ["TRIPORA_TEST_REDIS_URL"])
    worker_a, worker_b = Cache(), Cache()
    worker_a.use_redis(client)
    worker_b.use_redis(client)
    key = Cache.key("test", uuid.uuid4().hex)
    try:
        worker_a.set(key, {"a": [1]}, 60)
        assert worker_b.get(key) == {"a": [1]}
        assert 0 < client.ttl(key) <= 60
    finally:
        client.delete(key)
        client.close()


# ----------------------------------------------------------------------
# Exchange rates
# ----------------------------------------------------------------------

@pytest.fixture
def rates(monkeypatch):
    import routes.rates as module

    monkeypatch.setattr(
        module, "_cache", {"usd_rates": None, "fetched_at": None, "retry_at": 0.0})
    module.calls = []
    module.answer = {"USD": 1.0, "EUR": 0.9}

    def fetch():
        module.calls.append(1)
        if isinstance(module.answer, Exception):
            raise module.answer
        return dict(module.answer)

    monkeypatch.setattr(module, "_fetch_live_usd_rates", fetch)
    return module


def test_rates_are_refreshed_after_they_expire(rates):
    from services.cache import cache

    assert rates.get_usd_rates()["EUR"] == 0.9
    rates.get_usd_rates()
    assert len(rates.calls) == 1

    rates._cache["fetched_at"] -= rates._CACHE_TTL_SECONDS + 1
    cache.clear_local()
    rates.answer = {"USD": 1.0, "EUR": 0.8}
    assert rates.get_usd_rates()["EUR"] == 0.8


def test_rates_outage_serves_the_last_table_and_pauses_retries(rates):
    from services.cache import cache

    rates.get_usd_rates()
    rates._cache["fetched_at"] -= rates._CACHE_TTL_SECONDS + 1
    cache.clear_local()
    rates.answer = RuntimeError("down")
    for _ in range(3):
        assert rates.get_usd_rates()["EUR"] == 0.9
    assert len(rates.calls) == 2, "one attempt, then a pause"


def test_cost_conversion_survives_an_outage_with_no_rates(rates):
    rates.answer = RuntimeError("down")
    cost = {"estimatedTotal": 100, "currency": "USD"}
    assert rates.convert_cost_from_usd(cost, "EUR") is not None
    assert len(rates.calls) == 1


def test_public_rates_are_cacheable_but_not_for_signed_in_calls(rates, client):
    public = client.get("/api/rates/base/USD")
    assert public.headers["Cache-Control"] == "public, max-age=3600"
    signed = client.get("/api/rates/base/USD", headers={"Authorization": "Bearer x"})
    assert signed.headers["Cache-Control"] == "no-store"


# ----------------------------------------------------------------------
# Flight provider
# ----------------------------------------------------------------------

@pytest.fixture
def provider(monkeypatch):
    import services.travelpayouts_service as service

    class Response:
        def __init__(self, payload):
            self.payload = payload
            self.status_code = 200

        def raise_for_status(self):
            pass

        def json(self):
            return self.payload

    calls = []
    answers = {}

    def get(url, *args, **kwargs):
        calls.append(url)
        answer = answers["value"]
        if isinstance(answer, Exception):
            raise answer
        return Response(answer)

    monkeypatch.setattr(service.requests, "get", get)
    service_calls = type("P", (), {})()
    service_calls.service, service_calls.calls, service_calls.answers = service, calls, answers
    return service_calls


def test_city_codes_are_looked_up_once(provider):
    provider.answers["value"] = [{"name": "London", "code": "LON", "type": "city"}]
    assert provider.service.resolve_city_to_iata("London") == "LON"
    assert provider.service.resolve_city_to_iata(" london ") == "LON"
    assert len(provider.calls) == 1


def test_a_failed_city_lookup_is_not_remembered(provider):
    provider.answers["value"] = OSError("down")
    with pytest.raises(provider.service.TravelpayoutsError):
        provider.service.resolve_city_to_iata("London")
    provider.answers["value"] = [{"name": "London", "code": "LON", "type": "city"}]
    assert provider.service.resolve_city_to_iata("London") == "LON"


# ----------------------------------------------------------------------
# HTTP and schema
# ----------------------------------------------------------------------

def test_preflight_answers_can_be_reused(app, client):
    from config.settings import Config

    response = client.options("/api/trips", headers={
        "Origin": Config.cors_origins()[0],
        "Access-Control-Request-Method": "GET",
        "Access-Control-Request-Headers": "authorization",
    })
    assert response.headers["Access-Control-Max-Age"] == "600"


def test_models_declare_the_query_indexes():
    from models.activity_log import ActivityLog
    from models.trip import Trip

    assert "ix_trips_user_id_created_at" in {i.name for i in Trip.__table__.indexes}
    names = {i.name for i in ActivityLog.__table__.indexes}
    assert "ix_activity_logs_event_type_created_at" in names
    assert "ix_activity_logs_path" not in names
