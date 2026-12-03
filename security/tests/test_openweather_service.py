"""Unit tests for ``services.openweather_service``.

No test reaches OpenWeather: ``requests.get`` is replaced by an in-process
fake that records each call, and the cache clock is controlled.
"""

import threading
import time as real_time
from datetime import date

import pytest
import requests

from services import openweather_service as ow
from .test_weather import TEST_KEY, _FakeResponse, forecast_body


class Fake:
    def __init__(self):
        self.calls = []
        self.responses = {}
        self.delay = 0.0
        self.lock = threading.Lock()

    def count(self, url):
        return sum(1 for u, _ in self.calls if u == url)

    def __call__(self, url, params=None, timeout=None):
        with self.lock:
            self.calls.append((url, dict(params or {})))
        if self.delay:
            real_time.sleep(self.delay)
        response = self.responses[url]
        if isinstance(response, Exception):
            raise response
        return response


@pytest.fixture(autouse=True)
def env(monkeypatch):
    ow.reset_caches()
    monkeypatch.setenv("OPENWEATHER_API_KEY", TEST_KEY)
    yield
    ow.reset_caches()


@pytest.fixture
def fake(monkeypatch):
    fake = Fake()
    monkeypatch.setattr(ow.requests, "get", fake)
    return fake


@pytest.fixture
def clock(monkeypatch):
    state = {"now": 5_000.0}
    monkeypatch.setattr(ow, "_now", lambda: state["now"])
    return state


def geo(*places):
    return _FakeResponse(200, list(places))


PARIS_FR = {"name": "Paris", "lat": 48.8589, "lon": 2.32, "country": "FR"}
PARIS_TX = {"name": "Paris", "lat": 33.66, "lon": -95.55, "country": "US",
            "state": "Texas"}


# ------------------------------------------------------------
# Geocoding
# ------------------------------------------------------------

def test_single_result_resolves(fake):
    fake.responses[ow.GEOCODING_URL] = geo(PARIS_FR)
    result = ow.resolve_destination("Paris")
    assert result.status == "ok"
    assert result.location == {"name": "Paris", "country": "FR", "state": "",
                               "latitude": 48.8589, "longitude": 2.32}
    assert fake.calls[0][1]["limit"] == ow.GEOCODE_LIMIT


def test_distinct_places_are_ambiguous(fake):
    fake.responses[ow.GEOCODING_URL] = geo(PARIS_FR, PARIS_TX)
    result = ow.resolve_destination("Paris")
    assert result.status == "ambiguous"
    assert {c["country"] for c in result.candidates} == {"FR", "US"}


def test_nearby_duplicates_are_one_place(fake):
    fake.responses[ow.GEOCODING_URL] = geo(
        PARIS_FR, dict(PARIS_FR, lat=48.86, lon=2.35, state="Ile-de-France"))
    assert ow.resolve_destination("Paris").status == "ok"


def test_exact_name_beats_fuzzy_matches(fake):
    fake.responses[ow.GEOCODING_URL] = geo(
        {"name": "Parisot", "lat": 44.26, "lon": 1.86, "country": "FR"},
        dict(PARIS_FR, local_names={"fr": "Paris"}),
    )
    result = ow.resolve_destination("paris")
    assert result.status == "ok"
    assert result.location["latitude"] == 48.8589


def test_state_qualifier_narrows_results(fake):
    fake.responses[ow.GEOCODING_URL] = geo(
        {"name": "Atlanta", "lat": 33.749, "lon": -84.388, "country": "US",
         "state": "Georgia"},
        {"name": "Atlanta", "lat": 33.11, "lon": -94.16, "country": "US",
         "state": "Texas"},
    )
    result = ow.resolve_destination("Atlanta, Georgia")
    assert result.status == "ok"
    assert result.location["state"] == "Georgia"
    # "Georgia" is never narrowed to the country GE.
    assert fake.calls[0][1]["q"] == "Atlanta"


@pytest.mark.parametrize("destination", [
    "Japan", "France", "Germany", "Allemagne", "Giappone", "Deutschland",
    "  ESPAÑA ", "Estados Unidos", "Polynésie française", "Japan, Japan",
])
def test_country_only_destination_asks_for_a_city_without_request(
    fake, destination
):
    assert ow.resolve_destination(destination).status == "country_only"
    assert fake.calls == []


@pytest.mark.parametrize("destination,code", [
    ("Singapore", "SG"), ("Monaco", "MC"), ("Luxembourg", "LU"),
    ("Singapur", "SG"),
])
def test_city_states_resolve_inside_their_country(fake, destination, code):
    fake.responses[ow.GEOCODING_URL] = geo(
        {"name": destination, "lat": 40.0, "lon": -80.0, "country": "US"},
        {"name": destination, "lat": 1.29, "lon": 103.85, "country": code},
    )
    result = ow.resolve_destination(destination)
    assert result.status == "ok"
    assert result.location["country"] == code


@pytest.mark.parametrize("destination,query,code", [
    ("Roma, Italia", "Roma,IT", "IT"),
    ("Lisboa, Portugal", "Lisboa,PT", "PT"),
    ("München, Deutschland", "München,DE", "DE"),
    ("Munich, Allemagne", "Munich,DE", "DE"),
    ("Sevilla, España", "Sevilla,ES", "ES"),
    ("Sevilla, espana", "Sevilla,ES", "ES"),
    ("Kyoto, Giappone", "Kyoto,JP", "JP"),
    ("Rio de Janeiro, Brasil", "Rio de Janeiro,BR", "BR"),
    ("Zürich, Suisse", "Zürich,CH", "CH"),
    ("Nueva York, Estados Unidos", "Nueva York,US", "US"),
    ("Edimbourg, Royaume-Uni", "Edimbourg,GB", "GB"),
    ("Abidjan, Côte d’Ivoire", "Abidjan,CI", "CI"),
    ("Bora Bora, French Polynesia", "Bora Bora,PF", "PF"),
    ("Bora Bora, Polynésie française", "Bora Bora,PF", "PF"),
    ("Nouméa, Nouvelle-Calédonie", "Nouméa,NC", "NC"),
])
def test_multilingual_country_qualifiers(fake, destination, query, code):
    name = destination.split(",")[0]
    fake.responses[ow.GEOCODING_URL] = geo(
        {"name": name, "lat": 10.0, "lon": 10.0, "country": code})
    result = ow.resolve_destination(destination)
    assert fake.calls[0][1]["q"] == query
    assert result.status == "ok"
    assert result.location["country"] == code


def test_us_state_names_in_french_are_not_the_country_georgia(fake):
    fake.responses[ow.GEOCODING_URL] = geo(
        {"name": "Atlanta", "lat": 33.749, "lon": -84.388, "country": "US",
         "state": "Georgia"},
        {"name": "Atlanta", "lat": 33.11, "lon": -94.16, "country": "US",
         "state": "Texas"},
    )
    ow.resolve_destination("Atlanta, Géorgie")
    assert fake.calls[0][1]["q"] == "Atlanta"


@pytest.mark.parametrize("destination,places", [
    ("Paris", [PARIS_FR, PARIS_TX]),
    ("London", [{"name": "London", "lat": 51.51, "lon": -0.13, "country": "GB"},
                {"name": "London", "lat": 42.98, "lon": -81.25, "country": "CA",
                 "state": "Ontario"}]),
    ("Rome", [{"name": "Rome", "lat": 41.89, "lon": 12.48, "country": "IT"},
              {"name": "Rome", "lat": 34.26, "lon": -85.16, "country": "US",
               "state": "Georgia"}]),
])
def test_ambiguous_cities_ask_for_the_country(fake, destination, places):
    fake.responses[ow.GEOCODING_URL] = geo(*places)
    assert ow.resolve_destination(destination).status == "ambiguous"


def test_city_names_that_look_like_countries_still_resolve(fake):
    # Salvador (Brazil), Guadalupe and Tahiti are places, not countries.
    for name in ("Salvador", "Guadalupe", "Tahiti"):
        ow.reset_caches()
        fake.calls.clear()
        fake.responses[ow.GEOCODING_URL] = geo(
            {"name": name, "lat": -12.97, "lon": -38.5, "country": "BR"})
        assert ow.resolve_destination(name).status == "ok"
        assert fake.calls[0][1]["q"] == name


def test_no_results_is_not_found_and_cached(fake, clock):
    fake.responses[ow.GEOCODING_URL] = geo()
    assert ow.resolve_destination("Qwxzv").status == "not_found"
    assert ow.resolve_destination("qwxzv ").status == "not_found"
    assert fake.count(ow.GEOCODING_URL) == 1
    clock["now"] += ow.GEOCODE_NEGATIVE_TTL_SECONDS + 1
    ow.resolve_destination("Qwxzv")
    assert fake.count(ow.GEOCODING_URL) == 2


def test_geocode_cached_for_30_days(fake, clock):
    fake.responses[ow.GEOCODING_URL] = geo(PARIS_FR)
    ow.resolve_destination("Paris, France")
    clock["now"] += ow.GEOCODE_TTL_SECONDS - 10
    ow.resolve_destination("paris,  france")
    assert fake.count(ow.GEOCODING_URL) == 1
    clock["now"] += 20
    ow.resolve_destination("Paris, France")
    assert fake.count(ow.GEOCODING_URL) == 2


@pytest.mark.parametrize("value", ["", "   ", ",,", "a\x00b", "x" * 256, None, 42])
def test_invalid_destinations_make_no_request(fake, value):
    assert ow.resolve_destination(value).status == "invalid"
    assert fake.calls == []


@pytest.mark.parametrize("response,kind", [
    (_FakeResponse(401, {"cod": 401}), "unauthorized"),
    (_FakeResponse(429, {"cod": 429}), "rate_limited"),
    (_FakeResponse(502, None, text="bad gateway"), "http_error"),
    (_FakeResponse(200, None, text="<html>"), "malformed"),
    (_FakeResponse(200, {"not": "a list"}), "malformed"),
    (_FakeResponse(200, [{"name": "X", "lat": "nan?", "lon": 1}]), "malformed"),
    (requests.Timeout(), "timeout"),
    (requests.ConnectionError(), "network"),
])
def test_geocoding_errors_raise_provider_error(fake, response, kind):
    fake.responses[ow.GEOCODING_URL] = response
    with pytest.raises(ow.WeatherProviderError) as info:
        ow.resolve_destination("Paris")
    assert info.value.kind == kind


def test_missing_key_raises_without_request(fake, monkeypatch):
    monkeypatch.setenv("OPENWEATHER_API_KEY", "   ")
    with pytest.raises(ow.WeatherProviderError) as info:
        ow.resolve_destination("Paris")
    assert info.value.kind == "not_configured"
    assert fake.calls == []


def test_remember_location_skips_geocoding(fake):
    assert ow.remember_location("Lisbon", {"latitude": 38.7, "longitude": -9.1})
    assert ow.resolve_destination(" lisbon").status == "ok"
    assert fake.calls == []
    assert not ow.remember_location("Bad", {"latitude": 200, "longitude": 0})


# ------------------------------------------------------------
# Forecast
# ------------------------------------------------------------

def test_days_are_grouped_in_destination_local_time(fake):
    # Tokyo (+9h): local midnight is 15:00 UTC the previous day.
    fake.responses[ow.FORECAST_URL] = _FakeResponse(
        200, forecast_body(date(2026, 9, 16), offset=9 * 3600, slots=16))
    days = ow.get_daily_forecast(35.68, 139.69).days
    assert [d["date"] for d in days] == ["2026-09-16", "2026-09-17"]


def test_short_trailing_day_is_dropped_but_partial_today_kept(fake):
    # Starts at 18:00 local: today has 2 slots (kept), the 6th day 6 slots
    # (kept); a final day with fewer than 4 slots is dropped.
    fake.responses[ow.FORECAST_URL] = _FakeResponse(
        200, forecast_body(date(2026, 9, 16), offset=0, slots=40, start_hour=18))
    dates = [d["date"] for d in ow.get_daily_forecast(1.0, 1.0).days]
    assert dates[0] == "2026-09-16"
    assert dates[-1] == "2026-09-21"
    fake.responses[ow.FORECAST_URL] = _FakeResponse(
        200, forecast_body(date(2026, 9, 16), offset=0, slots=19, start_hour=18))
    ow.reset_caches()
    dates = [d["date"] for d in ow.get_daily_forecast(1.0, 1.0).days]
    assert dates == ["2026-09-16", "2026-09-17", "2026-09-18"]


@pytest.mark.parametrize("code,icon", [
    (211, "thunderstorm"), (301, "drizzle"), (502, "rain"),
    (511, "freezing_rain"), (612, "freezing_rain"), (601, "snow"),
    (741, "fog"), (781, "thunderstorm"), (800, "clear"),
    (801, "mostly_clear"), (802, "partly_cloudy"), (804, "cloudy"),
    (999, "unknown"), (None, "unknown"),
])
def test_condition_ids_map_to_tripora_icons(code, icon):
    assert ow.icon_for(code) == icon


def test_concurrent_requests_share_one_fetch(fake):
    fake.responses[ow.FORECAST_URL] = _FakeResponse(200, forecast_body())
    fake.delay = 0.2
    results = []

    def worker():
        results.append(ow.get_daily_forecast(6.36, 2.41).days)

    threads = [threading.Thread(target=worker) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    assert fake.count(ow.FORECAST_URL) == 1
    assert len(results) == 8
    assert all(r == results[0] for r in results)


def test_concurrent_geocodes_share_one_fetch(fake):
    fake.responses[ow.GEOCODING_URL] = geo(PARIS_FR)
    fake.delay = 0.2
    threads = [threading.Thread(target=ow.resolve_destination, args=("Paris",))
               for _ in range(6)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert fake.count(ow.GEOCODING_URL) == 1


def test_forecast_cache_shared_by_nearby_coordinates_and_expires(fake, clock):
    fake.responses[ow.FORECAST_URL] = _FakeResponse(200, forecast_body())
    ow.get_daily_forecast(6.361, 2.418)
    ow.get_daily_forecast(6.364, 2.421)  # same 0.01-degree cell
    assert fake.count(ow.FORECAST_URL) == 1
    clock["now"] += ow.FORECAST_TTL_SECONDS + 1
    ow.get_daily_forecast(6.361, 2.418)
    assert fake.count(ow.FORECAST_URL) == 2


def test_stale_forecast_only_within_24_hours(fake, clock):
    fake.responses[ow.FORECAST_URL] = _FakeResponse(200, forecast_body())
    good = ow.get_daily_forecast(1.0, 1.0).days
    fake.responses[ow.FORECAST_URL] = requests.Timeout()

    clock["now"] += ow.FORECAST_TTL_SECONDS + 1
    stale = ow.get_daily_forecast(1.0, 1.0)
    assert stale.stale is True and stale.days == good

    clock["now"] += ow.STALE_MAX_AGE_SECONDS
    with pytest.raises(ow.WeatherProviderError):
        ow.get_daily_forecast(1.0, 1.0)


@pytest.mark.parametrize("lat,lon", [(91, 0), (0, 181), (float("nan"), 0),
                                     ("1", 2), (True, 1)])
def test_invalid_coordinates_rejected(fake, lat, lon):
    with pytest.raises(ValueError):
        ow.get_daily_forecast(lat, lon)
    with pytest.raises(ValueError):
        ow.get_current_weather(lat, lon)
    assert fake.calls == []


# ------------------------------------------------------------
# Current weather (implemented, not wired to any screen)
# ------------------------------------------------------------

CURRENT_BODY = {
    "dt": 1789560000,
    "timezone": 3600,
    "weather": [{"id": 802, "description": "scattered clouds"}],
    "main": {"temp": 29.44, "feels_like": 33.1, "humidity": 74},
    "wind": {"speed": 4.0},
}


def test_current_weather_normalized_and_cached_10_minutes(fake, clock):
    fake.responses[ow.CURRENT_URL] = _FakeResponse(200, CURRENT_BODY)
    now = ow.get_current_weather(6.36, 2.41)
    assert now["temp"] == 29.4
    assert now["icon"] == "partly_cloudy"
    assert now["label"] == "Scattered clouds"
    assert now["windSpeed"] == 14.4
    assert now["utcOffsetSeconds"] == 3600
    params = fake.calls[0][1]
    assert params["units"] == "metric" and params["lat"] == 6.36

    ow.get_current_weather(6.36, 2.41)
    assert fake.count(ow.CURRENT_URL) == 1
    clock["now"] += ow.CURRENT_TTL_SECONDS + 1
    ow.get_current_weather(6.36, 2.41)
    assert fake.count(ow.CURRENT_URL) == 2


def test_current_weather_malformed(fake):
    fake.responses[ow.CURRENT_URL] = _FakeResponse(200, {"main": {}})
    with pytest.raises(ow.WeatherProviderError) as info:
        ow.get_current_weather(6.36, 2.41)
    assert info.value.kind == "malformed"


def test_redact_removes_key_and_appid():
    text = ow._redact("url?appid={}&x=1 key {}".format(TEST_KEY, TEST_KEY))
    assert TEST_KEY not in text
    assert "appid=***" in text


# ------------------------------------------------------------
# Country table
# ------------------------------------------------------------

def test_country_table_names_are_unambiguous():
    import importlib
    import services.country_codes as cc
    importlib.reload(cc)  # raises on any name mapped to two codes
    assert cc.country_code_for("Italia") == "IT"


def test_english_names_and_codes_still_match():
    from services.country_codes import country_code_for
    for name, code in [("Italy", "IT"), ("United Kingdom", "GB"),
                       ("USA", "US"), ("Holland", "NL"), ("FR", "FR"),
                       ("Ivory Coast", "CI"), ("vietnam", "VN")]:
        assert country_code_for(name) == code


def test_every_app_destination_country_is_known():
    import re
    from pathlib import Path
    from services.country_codes import country_code_for
    source = (Path(__file__).resolve().parents[2]
              / "frontend" / "lib" / "data" / "destinations.dart")
    countries = set(re.findall(r"country:\s*'((?:[^'\\]|\\.)*)'",
                               source.read_text(encoding="utf-8")))
    countries = {c.replace("\\'", "'") for c in countries}
    assert countries, "no destinations parsed"
    missing = sorted(c for c in countries if not country_code_for(c))
    assert missing == []
