"""Tests for the Tripora weather forecast endpoint.

``GET /api/trips/<id>/weather`` proxies OpenWeather (Geocoding API + 5-day /
3-hour forecast). ``requests.get`` inside ``services.openweather_service`` is
replaced by an in-process fake for every test, so the suite never reaches
OpenWeather and never uses real API quota. The fake records every call so
tests can assert exactly how many provider requests a scenario costs.
"""

import json
import logging
from datetime import date, datetime, time, timedelta, timezone

import pytest
import requests

import routes.weather as weather_module
from services import openweather_service as ow
from .helpers import (
    auth_headers,
    create_logged_in_user,
    create_trip_and_get_id,
)

# Fixed "today" so date arithmetic in the route is deterministic in tests.
FIXED_TODAY = date(2026, 9, 16)
TEST_KEY = "ow-test-key-7f3c91d2SECRET"
COTONOU = {"name": "Cotonou", "lat": 6.36536, "lon": 2.41833, "country": "BJ"}

TRIP_PAYLOAD = {
    "destination": "Cotonou",
    "startDate": "2026-09-16",
    "endDate": "2026-09-18",
    "travelers": 2,
    "budget": "moderate",
    "travelStyle": "balanced",
    "interests": ["food", "culture"],
}


class _FakeResponse:
    def __init__(self, status_code, payload=None, text=None):
        self.status_code = status_code
        self._payload = payload
        self.text = text if text is not None else json.dumps(payload)

    def json(self):
        if self._payload is None:
            raise ValueError("not JSON")
        return self._payload


def forecast_body(first_day=FIXED_TODAY, offset=3600, slots=40, start_hour=0):
    """A realistic /data/2.5/forecast body: ``slots`` 3-hour entries starting
    at ``start_hour`` local time on ``first_day`` (UTC offset ``offset``)."""
    start_local = datetime.combine(first_day, time(start_hour))
    start_utc = start_local.replace(tzinfo=timezone.utc) - timedelta(seconds=offset)
    items = []
    for i in range(slots):
        dt = start_utc + timedelta(hours=3 * i)
        items.append({
            "dt": int(dt.timestamp()),
            "main": {"temp_min": 24.0 + (i % 8) * 0.5, "temp_max": 26.0 + (i % 8)},
            "weather": [{"id": 500 if i % 8 == 4 else 800,
                         "description": "light rain" if i % 8 == 4 else "clear sky"}],
            "pop": 0.6 if i % 8 == 4 else 0.1,
            "wind": {"speed": 5.0},
        })
    return {"cod": "200", "list": items,
            "city": {"name": "Cotonou", "country": "BJ", "timezone": offset}}


class FakeOpenWeather:
    """Routes fake requests by URL and records every call."""

    def __init__(self):
        self.calls = []
        self.geocode = [dict(COTONOU, local_names={"en": "Cotonou"})]
        self.forecast = forecast_body()
        self.forecast_status = 200
        self.error_text = None
        self.raise_on = {}

    def count(self, url):
        return sum(1 for u, _ in self.calls if u == url)

    def __call__(self, url, params=None, timeout=None):
        self.calls.append((url, dict(params or {})))
        assert timeout is not None, "every OpenWeather request needs a timeout"
        if url in self.raise_on:
            raise self.raise_on[url]
        if url == ow.GEOCODING_URL:
            return _FakeResponse(200, self.geocode)
        if url == ow.FORECAST_URL:
            if self.forecast_status != 200:
                return _FakeResponse(
                    self.forecast_status,
                    {"cod": self.forecast_status, "message": "error"},
                    text=self.error_text,
                )
            return _FakeResponse(200, self.forecast)
        raise AssertionError("unexpected URL " + url)


@pytest.fixture(autouse=True)
def _isolate(app, monkeypatch):
    """Fresh provider caches, a fake OpenWeather, a test key and a fixed
    "today" for every test; the DB cache table is emptied around it."""
    from config.database import db
    from models.weather_cache import WeatherCache

    ow.reset_caches()
    monkeypatch.setenv("OPENWEATHER_API_KEY", TEST_KEY)
    monkeypatch.setattr(weather_module, "_utc_today", lambda: FIXED_TODAY)
    with app.app_context():
        db.session.query(WeatherCache).delete()
        db.session.commit()
    yield
    ow.reset_caches()
    with app.app_context():
        db.session.query(WeatherCache).delete()
        db.session.commit()


@pytest.fixture
def fake(monkeypatch):
    fake = FakeOpenWeather()
    monkeypatch.setattr(ow.requests, "get", fake)
    return fake


@pytest.fixture
def clock(monkeypatch):
    """Controllable monotonic clock for the provider caches."""
    state = {"now": 1_000_000.0}
    monkeypatch.setattr(ow, "_now", lambda: state["now"])
    return state


def _weather(client, token, trip_id):
    return client.get(
        "/api/trips/{}/weather".format(trip_id),
        headers=auth_headers(token),
    )


def _user(client, tag):
    return create_logged_in_user(
        client, name="Wx" + tag, email="wx{}@example.com".format(tag.lower())
    )


def _age_row(app, trip_id, seconds):
    from config.database import db
    from models.weather_cache import WeatherCache
    with app.app_context():
        row = WeatherCache.query.filter_by(trip_id=trip_id).first()
        row.fetched_at = datetime.utcnow() - timedelta(seconds=seconds)
        db.session.commit()


# ------------------------------------------------------------
# 1. Successful retrieval
# ------------------------------------------------------------

def test_successful_forecast_retrieval(client, fake):
    token = _user(client, "Ok")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    assert body["cached"] is False
    assert [d["date"] for d in body["forecast"]] == [
        "2026-09-16", "2026-09-17", "2026-09-18"]
    day = body["forecast"][0]
    # Most severe slot of the day wins; pop -> %, m/s -> km/h.
    assert day["icon"] == "rain"
    assert day["label"] == "Light rain"
    assert day["tempMax"] == 33.0
    assert day["tempMin"] == 24.0
    assert day["precipitationProbability"] == 60
    assert day["windSpeedMax"] == 18.0
    assert body["location"]["name"] == "Cotonou"
    assert body["location"]["country"] == "BJ"
    assert body["dates"]["forecastStart"] == "2026-09-16"
    assert body["dates"]["forecastEnd"] == "2026-09-18"
    assert "unavailableFrom" not in body["dates"]

    # Geocode once by name, then forecast by coordinates in metric units.
    geo = [p for u, p in fake.calls if u == ow.GEOCODING_URL]
    fc = [p for u, p in fake.calls if u == ow.FORECAST_URL]
    assert len(geo) == 1 and geo[0]["q"] == "Cotonou"
    assert len(fc) == 1
    assert fc[0]["lat"] == COTONOU["lat"] and fc[0]["lon"] == COTONOU["lon"]
    assert fc[0]["units"] == "metric"
    assert "q" not in fc[0]


def test_ongoing_trip_shows_only_days_from_today(client, fake):
    token = _user(client, "Ongoing")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "startDate": "2026-09-14"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    assert body["dates"]["forecastStart"] == "2026-09-16"


def test_long_trip_marks_days_beyond_window_unavailable(client, fake):
    """A 30-day trip stays fully supported: the first days get a forecast,
    the rest are flagged as not available yet (nothing is invented)."""
    token = _user(client, "Long")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "endDate": "2026-10-15"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    dates = [d["date"] for d in body["forecast"]]
    # 40 slots from local midnight = 5 full days.
    assert dates == ["2026-09-16", "2026-09-17", "2026-09-18",
                     "2026-09-19", "2026-09-20"]
    assert body["dates"]["forecastEnd"] == "2026-09-20"
    assert body["dates"]["unavailableFrom"] == "2026-09-21"
    assert body["dates"]["unavailableTo"] == "2026-10-15"


def test_trip_beyond_window_reports_not_yet_without_any_request(client, fake):
    token = _user(client, "Later")
    trip_id = create_trip_and_get_id(
        client, token,
        **{**TRIP_PAYLOAD, "startDate": "2026-10-01", "endDate": "2026-10-20"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "forecast_not_yet_available"
    assert body["dates"]["unavailableFrom"] == "2026-10-01"
    assert fake.calls == []


def test_ended_trip_reports_trip_ended_without_any_request(client, fake):
    token = _user(client, "Ended")
    trip_id = create_trip_and_get_id(
        client, token,
        **{**TRIP_PAYLOAD, "startDate": "2026-09-01", "endDate": "2026-09-05"})

    body = _weather(client, token, trip_id).get_json()

    assert body["reason"] == "trip_ended"
    assert fake.calls == []


def test_trip_ownership_enforced(client, fake):
    alice = _user(client, "OwnA")
    bob = _user(client, "OwnB")
    trip_id = create_trip_and_get_id(client, alice, **TRIP_PAYLOAD)

    assert _weather(client, bob, trip_id).status_code == 404
    assert fake.calls == []


# ------------------------------------------------------------
# 2. Destinations
# ------------------------------------------------------------

def test_invalid_destination_reports_geocoding_failed(client, fake):
    fake.geocode = []
    token = _user(client, "Nowhere")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "Qwxzv Land"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "geocoding_failed"
    assert fake.count(ow.FORECAST_URL) == 0


def test_ambiguous_destination_is_not_silently_resolved(client, fake):
    fake.geocode = [
        {"name": "Paris", "lat": 48.8589, "lon": 2.32, "country": "FR"},
        {"name": "Paris", "lat": 33.6617, "lon": -95.5555, "country": "US",
         "state": "Texas"},
    ]
    token = _user(client, "Ambig")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "Paris"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "ambiguous_destination"
    assert fake.count(ow.FORECAST_URL) == 0


def test_country_only_destination_asks_for_a_city(client, fake):
    token = _user(client, "Country")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "Japan"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "country_only_destination"
    assert "city" in body["message"]
    assert fake.calls == []


def test_multilingual_destination_resolves(client, fake):
    fake.geocode = [{"name": "Roma", "lat": 41.89, "lon": 12.48, "country": "IT"}]
    token = _user(client, "Roma")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "Roma, Italia"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    geo = [p for u, p in fake.calls if u == ow.GEOCODING_URL]
    assert geo[0]["q"] == "Roma,IT"


def test_country_qualifier_disambiguates(client, fake):
    fake.geocode = [{"name": "Paris", "lat": 48.8589, "lon": 2.32, "country": "FR"}]
    token = _user(client, "Qual")
    trip_id = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "Paris, France"})

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    geo = [p for u, p in fake.calls if u == ow.GEOCODING_URL]
    assert geo[0]["q"] == "Paris,FR"


# ------------------------------------------------------------
# 3. Provider failures
# ------------------------------------------------------------

def test_missing_api_key_reports_unavailable_without_request(
    client, fake, monkeypatch
):
    monkeypatch.delenv("OPENWEATHER_API_KEY", raising=False)
    token = _user(client, "NoKey")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "forecast_unavailable"
    assert fake.calls == []


def test_timeout_reports_unavailable(client, fake):
    fake.raise_on[ow.FORECAST_URL] = requests.Timeout("read timed out")
    token = _user(client, "Timeout")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "forecast_unavailable"


@pytest.mark.parametrize("status", [401, 429, 500, 503])
def test_api_errors_report_unavailable(client, fake, status):
    fake.forecast_status = status
    token = _user(client, "Err{}".format(status))
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "forecast_unavailable"


@pytest.mark.parametrize("index,payload", list(enumerate([
    {"cod": "200"},                                   # no list
    {"list": [], "city": {"timezone": 0}},            # no slots
    {"list": [{"dt": "x"}], "city": {"timezone": 0}},  # unusable slot
    {"list": forecast_body()["list"], "city": {}},    # no timezone
    ["not", "a", "dict"],
])))
def test_malformed_responses_report_unavailable(client, fake, index, payload):
    fake.forecast = payload
    token = _user(client, "Bad{}".format(index))
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is False
    assert body["reason"] == "forecast_unavailable"


def test_failure_is_not_retried_within_a_minute(client, fake, clock):
    fake.forecast_status = 500
    token = _user(client, "Burst")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    for _ in range(3):
        _weather(client, token, trip_id)
    assert fake.count(ow.FORECAST_URL) == 1

    clock["now"] += ow.FAILURE_TTL_SECONDS + 1
    fake.forecast_status = 200
    assert _weather(client, token, trip_id).get_json()["available"] is True
    assert fake.count(ow.FORECAST_URL) == 2


# ------------------------------------------------------------
# 4. Caching
# ------------------------------------------------------------

def test_cache_hit_makes_no_provider_request(client, fake):
    token = _user(client, "Hit")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    first = _weather(client, token, trip_id).get_json()
    second = _weather(client, token, trip_id).get_json()

    assert second["cached"] is True
    assert second["forecast"] == first["forecast"]
    assert len(fake.calls) == 2  # one geocode + one forecast in total


def test_same_destination_shared_across_trips(client, fake):
    """Home hero and Trip Weather for different trips to the same place
    reuse one geocode and one forecast."""
    token = _user(client, "Share")
    a = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    b = create_trip_and_get_id(
        client, token, **{**TRIP_PAYLOAD, "destination": "  cotonou "})

    body_a = _weather(client, token, a).get_json()
    body_b = _weather(client, token, b).get_json()

    assert body_a["forecast"] == body_b["forecast"]
    assert fake.count(ow.GEOCODING_URL) == 1
    assert fake.count(ow.FORECAST_URL) == 1


def test_cache_expiration_refetches_forecast_not_geocode(client, fake, clock, app):
    token = _user(client, "Expire")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    _weather(client, token, trip_id)

    clock["now"] += ow.FORECAST_TTL_SECONDS + 1
    _age_row(app, trip_id, weather_module._CACHE_TTL_SECONDS + 1)
    body = _weather(client, token, trip_id).get_json()

    assert body["cached"] is False
    assert fake.count(ow.FORECAST_URL) == 2
    assert fake.count(ow.GEOCODING_URL) == 1  # coordinates cached 30 days


def test_restarted_worker_reuses_stored_coordinates(client, fake, app):
    token = _user(client, "Restart")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    _weather(client, token, trip_id)

    ow.reset_caches()  # simulated restart: in-memory caches are gone
    _age_row(app, trip_id, weather_module._CACHE_TTL_SECONDS + 1)
    _weather(client, token, trip_id)

    assert fake.count(ow.GEOCODING_URL) == 1
    assert fake.count(ow.FORECAST_URL) == 2


def test_provider_failure_serves_recent_forecast_as_stale(client, fake, clock, app):
    token = _user(client, "Stale")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    first = _weather(client, token, trip_id).get_json()

    clock["now"] += ow.FORECAST_TTL_SECONDS + 1
    _age_row(app, trip_id, weather_module._CACHE_TTL_SECONDS + 1)
    fake.forecast_status = 429
    body = _weather(client, token, trip_id).get_json()

    assert body["available"] is True
    assert body["stale"] is True
    assert body["forecast"] == first["forecast"]


# ------------------------------------------------------------
# 5. Invalidation on trip edits
# ------------------------------------------------------------

def _patch_trip(client, token, trip_id, **changes):
    resp = client.patch(
        "/api/trips/{}".format(trip_id),
        json={**TRIP_PAYLOAD, **changes},
        headers=auth_headers(token),
    )
    assert resp.status_code == 200, resp.get_json()


def _row(app, trip_id):
    from models.weather_cache import WeatherCache
    with app.app_context():
        return WeatherCache.query.filter_by(trip_id=trip_id).first()


def test_destination_change_invalidates_forecast(client, fake, app):
    token = _user(client, "Move")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    _weather(client, token, trip_id)
    assert _row(app, trip_id) is not None

    _patch_trip(client, token, trip_id, destination="Porto-Novo")
    assert _row(app, trip_id) is None

    fake.geocode = [{"name": "Porto-Novo", "lat": 6.4969, "lon": 2.6289,
                     "country": "BJ"}]
    body = _weather(client, token, trip_id).get_json()

    assert body["cached"] is False
    assert body["destination"] == "Porto-Novo"
    assert body["location"]["name"] == "Porto-Novo"
    geo = [p["q"] for u, p in fake.calls if u == ow.GEOCODING_URL]
    assert geo == ["Cotonou", "Porto-Novo"]


def test_date_change_invalidates_forecast(client, fake, app):
    token = _user(client, "Dates")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    _weather(client, token, trip_id)

    _patch_trip(client, token, trip_id, startDate="2026-09-17",
                endDate="2026-09-19")
    assert _row(app, trip_id) is None

    body = _weather(client, token, trip_id).get_json()
    assert [d["date"] for d in body["forecast"]] == [
        "2026-09-17", "2026-09-18", "2026-09-19"]


def test_unrelated_edit_keeps_forecast(client, fake, app):
    token = _user(client, "Keep")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)
    _weather(client, token, trip_id)

    _patch_trip(client, token, trip_id, travelers=3)
    assert _row(app, trip_id) is not None


# ------------------------------------------------------------
# 6. API key protection
# ------------------------------------------------------------

def test_api_key_never_reaches_responses_or_logs(client, fake, caplog):
    caplog.set_level(logging.DEBUG)
    leaked_url = "{}?lat=1&lon=2&appid={}".format(ow.FORECAST_URL, TEST_KEY)
    fake.raise_on[ow.FORECAST_URL] = requests.ConnectionError(
        "Max retries exceeded with url: " + leaked_url)
    token = _user(client, "Leak")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    error_body = _weather(client, token, trip_id).get_data(as_text=True)
    del fake.raise_on[ow.FORECAST_URL]
    ow.reset_caches()
    ok_body = _weather(client, token, trip_id).get_data(as_text=True)

    assert TEST_KEY not in error_body
    assert TEST_KEY not in ok_body
    assert "appid" not in ok_body
    assert TEST_KEY not in caplog.text
    # The key is sent to OpenWeather (as appid), never anywhere else.
    assert all(p.get("appid") == TEST_KEY for _, p in fake.calls)


def test_provider_error_body_is_redacted_in_logs(client, fake, caplog):
    caplog.set_level(logging.DEBUG)
    fake.forecast_status = 401
    fake.error_text = "Invalid API key appid=" + TEST_KEY
    token = _user(client, "Redact")
    trip_id = create_trip_and_get_id(client, token, **TRIP_PAYLOAD)

    _weather(client, token, trip_id)

    assert "HTTP 401" in caplog.text
    assert TEST_KEY not in caplog.text


# ------------------------------------------------------------
# 7. Itinerary generation helper
# ------------------------------------------------------------

def test_generation_gets_only_forecast_days(app, fake):
    with app.app_context():
        days = weather_module.get_forecast_for_generation(
            "Cotonou", date(2026, 9, 18), date(2026, 10, 2))
    assert [d["date"] for d in days] == ["2026-09-18", "2026-09-19", "2026-09-20"]


def test_generation_beyond_window_makes_no_request(app, fake):
    with app.app_context():
        days = weather_module.get_forecast_for_generation(
            "Cotonou", date(2026, 10, 10), date(2026, 10, 30))
    assert days == []
    assert fake.calls == []


@pytest.mark.parametrize(
    "problem", ["timeout", "missing_key", "ambiguous", "country_only"])
def test_generation_never_raises(app, fake, monkeypatch, problem):
    if problem == "timeout":
        fake.raise_on[ow.FORECAST_URL] = requests.Timeout()
    elif problem == "missing_key":
        monkeypatch.delenv("OPENWEATHER_API_KEY")
    elif problem == "ambiguous":
        fake.geocode = [
            {"name": "Cotonou", "lat": 6.36, "lon": 2.41, "country": "BJ"},
            {"name": "Cotonou", "lat": 40.0, "lon": -80.0, "country": "US"},
        ]
    destination = "Benin" if problem == "country_only" else "Cotonou"
    with app.app_context():
        assert weather_module.get_forecast_for_generation(
            destination, FIXED_TODAY, FIXED_TODAY + timedelta(days=2)) == []
