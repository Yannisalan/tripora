"""OpenWeather client: Tripora's only external weather provider.

Endpoints used (all on the free plan, all with ``units=metric``):

- Geocoding API      ``/geo/1.0/direct``    destination -> coordinates
                                            (a country-only destination is
                                            never geocoded: a city is asked
                                            for instead)
- 5-day forecast     ``/data/2.5/forecast`` 3-hour slots, about 5 days ahead
- Current weather    ``/data/2.5/weather``  implemented, not called by any
                                            screen yet

The API key is read from ``OPENWEATHER_API_KEY`` at request time. It stays on
the server: it is never returned, and it never reaches a log line (only
status codes and exception class names are logged; provider bodies are
redacted).

Caching (in memory, per worker process; no extra infrastructure):

- geocoding: 30 days per normalized destination; "not found" and
  "ambiguous" answers for 24 hours
- forecast:  60 minutes per coordinate pair (rounded to 0.01 degrees), so
  every trip and every screen for the same place shares one fetch
- current:   10 minutes per coordinate pair
- failures (timeout, HTTP error, malformed body): 60 seconds, so a provider
  outage is not hammered with retries

A per-key lock makes concurrent requests for the same key wait for the
single in-flight fetch instead of issuing their own. When a forecast fetch
fails, the last good forecast (up to 24 hours old) is served with
``stale=True``.
"""

import logging
import math
import os
import re
import threading
import time
import unicodedata
from dataclasses import dataclass, field
from datetime import datetime, timezone

import requests

from services.country_codes import CITY_STATES, country_code_for, fold

logger = logging.getLogger(__name__)

GEOCODING_URL = "https://api.openweathermap.org/geo/1.0/direct"
FORECAST_URL = "https://api.openweathermap.org/data/2.5/forecast"
CURRENT_URL = "https://api.openweathermap.org/data/2.5/weather"

# (connect, read) seconds.
REQUEST_TIMEOUT = (5, 10)

GEOCODE_TTL_SECONDS = 30 * 24 * 60 * 60
GEOCODE_NEGATIVE_TTL_SECONDS = 24 * 60 * 60
FORECAST_TTL_SECONDS = 60 * 60
CURRENT_TTL_SECONDS = 10 * 60
FAILURE_TTL_SECONDS = 60
STALE_MAX_AGE_SECONDS = 24 * 60 * 60

GEOCODE_LIMIT = 5
# Results closer than this to the first match are treated as the same place.
SAME_PLACE_KM = 50.0
# A trailing forecast day needs this many 3-hour slots (12 hours) to be
# shown; fewer would report a misleading min/max.
MIN_SLOTS_FOR_LAST_DAY = 4
MAX_DESTINATION_LENGTH = 255

# ============================================================
# ERRORS / RESULTS
# ============================================================


class WeatherProviderError(Exception):
    """OpenWeather could not answer. ``kind`` is one of: not_configured,
    unauthorized, rate_limited, timeout, network, http_error, malformed."""

    def __init__(self, kind: str):
        super().__init__(kind)
        self.kind = kind


@dataclass(frozen=True)
class GeoResult:
    """Outcome of resolving a destination.

    ``status``: ok | invalid | not_found | ambiguous | country_only.
    ``location`` is set only for ok; ``candidates`` lists the competing
    places for ambiguous."""

    status: str
    location: dict | None = None
    candidates: tuple = field(default_factory=tuple)


@dataclass(frozen=True)
class ForecastResult:
    days: list
    stale: bool = False


# ============================================================
# CACHE (in-process, TTL, single-flight)
# ============================================================


def _now() -> float:
    return time.monotonic()


class _Failure:
    def __init__(self, kind):
        self.kind = kind


class _Cache:
    def __init__(self):
        self._entries = {}
        self._lock = threading.Lock()
        self._key_locks = {}

    def get(self, key, max_age=None):
        """Return the value when fresh (or, with ``max_age``, when stored no
        more than ``max_age`` seconds ago even if expired); else ``None``."""
        with self._lock:
            entry = self._entries.get(key)
        if entry is None:
            return None
        value, expires_at, stored_at = entry
        now = _now()
        if max_age is None:
            return value if now < expires_at else None
        return value if now - stored_at <= max_age else None

    def set(self, key, value, ttl):
        now = _now()
        with self._lock:
            self._entries[key] = (value, now + ttl, now)

    def key_lock(self, key):
        with self._lock:
            lock = self._key_locks.get(key)
            if lock is None:
                lock = threading.Lock()
                self._key_locks[key] = lock
            return lock

    def clear(self):
        with self._lock:
            self._entries.clear()
            self._key_locks.clear()


_cache = _Cache()


def reset_caches():
    """Drop every cached answer (tests, and nothing else)."""
    _cache.clear()


def _cached(key, ttl, fetch):
    """Serve ``key`` from cache, or run ``fetch`` once for all concurrent
    callers. A provider failure is remembered for FAILURE_TTL_SECONDS under
    a separate key, so the last good value stays available as stale data."""
    fail_key = key + "#failure"

    def lookup():
        value = _cache.get(key)
        if value is not None:
            return value
        failure = _cache.get(fail_key)
        if failure is not None:
            raise WeatherProviderError(failure.kind)
        return None

    value = lookup()
    if value is not None:
        return value
    # Concurrent callers for the same key queue here; only the first one
    # fetches, the rest find its answer (or its failure) on the re-check.
    with _cache.key_lock(key):
        value = lookup()
        if value is not None:
            return value
        try:
            value = fetch()
        except WeatherProviderError as exc:
            if exc.kind != "not_configured":
                _cache.set(fail_key, _Failure(exc.kind), FAILURE_TTL_SECONDS)
            raise
        _cache.set(key, value, ttl(value) if callable(ttl) else ttl)
        return value


# ============================================================
# HTTP
# ============================================================


def api_key():
    return (os.getenv("OPENWEATHER_API_KEY", "") or "").strip() or None


_APPID_RE = re.compile(r"appid=[^&\s\"']+", re.IGNORECASE)


def _redact(text: str) -> str:
    text = _APPID_RE.sub("appid=***", text or "")
    key = api_key()
    if key:
        text = text.replace(key, "***")
    return text[:300]


def _get_json(url: str, params: dict, what: str):
    key = api_key()
    if not key:
        logger.error("OpenWeather %s skipped: OPENWEATHER_API_KEY is not set", what)
        raise WeatherProviderError("not_configured")
    try:
        resp = requests.get(
            url,
            params={**params, "appid": key},
            timeout=REQUEST_TIMEOUT,
        )
    except requests.Timeout:
        logger.error("OpenWeather %s timed out", what)
        raise WeatherProviderError("timeout") from None
    except requests.RequestException as exc:
        # Never log str(exc): it can contain the request URL with the key.
        logger.error("OpenWeather %s request failed (%s)", what, type(exc).__name__)
        raise WeatherProviderError("network") from None

    status = resp.status_code
    if status != 200:
        kind = {
            401: "unauthorized",
            429: "rate_limited",
        }.get(status, "http_error")
        logger.error(
            "OpenWeather %s HTTP %s (body=%s)",
            what,
            status,
            _redact(getattr(resp, "text", "")),
        )
        raise WeatherProviderError(kind)
    try:
        return resp.json()
    except ValueError:
        logger.error("OpenWeather %s returned invalid JSON", what)
        raise WeatherProviderError("malformed") from None


# ============================================================
# VALIDATION
# ============================================================


def normalize_destination(destination):
    """Canonical cache key for a destination, or ``None`` when invalid."""
    if not isinstance(destination, str):
        return None
    text = unicodedata.normalize("NFKC", destination).strip()
    if not text or len(text) > MAX_DESTINATION_LENGTH:
        return None
    if any(unicodedata.category(c) == "Cc" for c in text):
        return None
    parts = [" ".join(p.split()) for p in text.split(",")]
    parts = [p for p in parts if p]
    if not parts:
        return None
    return ",".join(parts).casefold()


def valid_coordinates(lat, lon) -> bool:
    return (
        isinstance(lat, (int, float))
        and isinstance(lon, (int, float))
        and not isinstance(lat, bool)
        and not isinstance(lon, bool)
        and math.isfinite(lat)
        and math.isfinite(lon)
        and -90 <= lat <= 90
        and -180 <= lon <= 180
    )


# ============================================================
# GEOCODING
# ============================================================


def _distance_km(a, b) -> float:
    lat1, lon1 = math.radians(a["latitude"]), math.radians(a["longitude"])
    lat2, lon2 = math.radians(b["latitude"]), math.radians(b["longitude"])
    h = (
        math.sin((lat2 - lat1) / 2) ** 2
        + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    )
    return 6371.0 * 2 * math.asin(min(1.0, math.sqrt(h)))


def _parse_place(entry):
    if not isinstance(entry, dict):
        return None
    lat, lon = entry.get("lat"), entry.get("lon")
    name = entry.get("name")
    if not isinstance(name, str) or not valid_coordinates(lat, lon):
        return None
    local_names = entry.get("local_names")
    names = {fold(name)}
    if isinstance(local_names, dict):
        names.update(fold(v) for v in local_names.values() if isinstance(v, str))
    return {
        "name": name,
        "country": entry.get("country") if isinstance(entry.get("country"), str) else "",
        "state": entry.get("state") if isinstance(entry.get("state"), str) else "",
        "latitude": float(lat),
        "longitude": float(lon),
        "_names": names,
    }


def _public(place):
    return {k: v for k, v in place.items() if not k.startswith("_")}


def _geocode(destination: str) -> GeoResult:
    parts = [" ".join(p.split()) for p in destination.split(",")]
    parts = [p for p in parts if p]
    primary, qualifiers = parts[0], parts[1:]

    country = country_code_for(qualifiers[-1]) if qualifiers else None
    other_qualifiers = qualifiers[:-1] if country else qualifiers
    # Only city-states reach here without a qualifier but with a country
    # name ("Singapore"): they must resolve inside that country, never to a
    # same-named town elsewhere.
    country_only = None if qualifiers else country_code_for(primary)

    query = f"{primary},{country}" if country else primary
    data = _get_json(
        GEOCODING_URL,
        {"q": query, "limit": GEOCODE_LIMIT},
        "geocoding",
    )
    if not isinstance(data, list):
        logger.error("OpenWeather geocoding returned a non-list body")
        raise WeatherProviderError("malformed")

    places = [p for p in (_parse_place(e) for e in data) if p is not None]
    if data and not places:
        logger.error("OpenWeather geocoding returned no usable entries")
        raise WeatherProviderError("malformed")

    wanted_country = country or country_only
    if wanted_country:
        places = [p for p in places if p["country"] == wanted_country]

    named = [p for p in places if fold(primary) in p["_names"]]
    if named:
        places = named

    for qualifier in other_qualifiers:
        matching = [
            p for p in places
            if fold(qualifier) in (fold(p["state"]), fold(p["country"]))
        ]
        # A qualifier nobody matches does not narrow the search.
        if matching:
            places = matching

    if not places:
        return GeoResult("not_found")

    first = places[0]
    others = [p for p in places[1:] if _distance_km(first, p) > SAME_PLACE_KM]
    if others:
        candidates = tuple(
            _public(p) for p in [first, *others]
        )
        logger.info(
            "OpenWeather geocoding: %d distinct places match the destination",
            len(candidates),
        )
        return GeoResult("ambiguous", candidates=candidates)
    return GeoResult("ok", location=_public(first))


def _geo_ttl(result: GeoResult) -> int:
    return (
        GEOCODE_TTL_SECONDS
        if result.status == "ok"
        else GEOCODE_NEGATIVE_TTL_SECONDS
    )


def resolve_destination(destination) -> GeoResult:
    """Resolve a destination to one place. Raises WeatherProviderError when
    OpenWeather cannot answer."""
    key = normalize_destination(destination)
    if key is None:
        return GeoResult("invalid")
    if is_country_only(destination):
        # A whole country has no single forecast: ask for a city instead of
        # picking arbitrary coordinates. No OpenWeather request is made.
        return GeoResult("country_only")
    return _cached(
        "geo:" + key,
        _geo_ttl,
        lambda: _geocode(destination.strip()),
    )


def is_country_only(destination) -> bool:
    """True when the destination names only a country or territory
    ("Japan", "Allemagne"), except city-states such as Singapore."""
    if normalize_destination(destination) is None:
        return False
    parts = [p.strip() for p in destination.split(",") if p.strip()]
    codes = {country_code_for(p) for p in parts}
    if None in codes or len(codes) != 1:
        return False
    return codes.pop() not in CITY_STATES


def remember_location(destination, location: dict) -> bool:
    """Seed the geocoding cache with coordinates already known for this
    destination (e.g. from a stored trip forecast), so a restarted worker
    does not geocode it again. Returns True when the cache was seeded."""
    key = normalize_destination(destination)
    if key is None or not isinstance(location, dict):
        return False
    if not valid_coordinates(location.get("latitude"), location.get("longitude")):
        return False
    if _cache.get("geo:" + key) is not None:
        return False
    clean = {
        "name": str(location.get("name") or ""),
        "country": str(location.get("country") or ""),
        "state": str(location.get("state") or ""),
        "latitude": float(location["latitude"]),
        "longitude": float(location["longitude"]),
    }
    _cache.set("geo:" + key, GeoResult("ok", location=clean), GEOCODE_TTL_SECONDS)
    return True


# ============================================================
# CONDITIONS
# ============================================================

# Tripora icon codes (the Flutter app localizes labels from these), ordered
# by severity: a day takes the most severe condition among its slots.
_SEVERITY = [
    "clear",
    "mostly_clear",
    "partly_cloudy",
    "cloudy",
    "fog",
    "drizzle",
    "rain",
    "freezing_rain",
    "snow",
    "thunderstorm",
]


def icon_for(code) -> str:
    """Map an OpenWeather condition id to a Tripora icon code."""
    if not isinstance(code, int) or isinstance(code, bool):
        return "unknown"
    if 200 <= code < 300:
        return "thunderstorm"
    if 300 <= code < 400:
        return "drizzle"
    if code == 511:
        return "freezing_rain"
    if 500 <= code < 600:
        return "rain"
    if 611 <= code <= 616:
        return "freezing_rain"
    if 600 <= code < 700:
        return "snow"
    if code == 781:
        return "thunderstorm"
    if 700 <= code < 800:
        return "fog"
    return {
        800: "clear",
        801: "mostly_clear",
        802: "partly_cloudy",
        803: "cloudy",
        804: "cloudy",
    }.get(code, "unknown")


def _severity(icon: str) -> int:
    return _SEVERITY.index(icon) if icon in _SEVERITY else -1


def _num(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    return float(value) if math.isfinite(value) else None


def _condition(slot):
    weather = slot.get("weather")
    if isinstance(weather, list) and weather and isinstance(weather[0], dict):
        code = weather[0].get("id")
        desc = weather[0].get("description")
        label = desc[:1].upper() + desc[1:] if isinstance(desc, str) and desc else ""
        return code if isinstance(code, int) else None, label
    return None, ""


# ============================================================
# FORECAST
# ============================================================


def _timezone_offset(city) -> int:
    offset = city.get("timezone") if isinstance(city, dict) else None
    if isinstance(offset, bool) or not isinstance(offset, int):
        raise WeatherProviderError("malformed")
    if abs(offset) > 14 * 3600:
        raise WeatherProviderError("malformed")
    return offset


def daily_from_forecast(data) -> list:
    """Group OpenWeather 3-hour slots into calendar days in the destination's
    local time. Raises WeatherProviderError("malformed") on a bad body."""
    if not isinstance(data, dict):
        raise WeatherProviderError("malformed")
    slots = data.get("list")
    if not isinstance(slots, list):
        raise WeatherProviderError("malformed")
    offset = _timezone_offset(data.get("city"))

    days = {}
    for slot in slots:
        if not isinstance(slot, dict):
            continue
        dt = slot.get("dt")
        main = slot.get("main")
        if isinstance(dt, bool) or not isinstance(dt, int) or not isinstance(main, dict):
            continue
        t_max = _num(main.get("temp_max"))
        t_min = _num(main.get("temp_min"))
        if t_max is None or t_min is None:
            continue
        local_day = datetime.fromtimestamp(dt + offset, tz=timezone.utc).date()
        code, label = _condition(slot)
        pop = _num(slot.get("pop"))
        wind = slot.get("wind")
        speed = _num(wind.get("speed")) if isinstance(wind, dict) else None
        days.setdefault(local_day, []).append(
            (t_max, t_min, code, label, pop, speed)
        )

    if not days:
        raise WeatherProviderError("malformed")

    ordered = sorted(days)
    result = []
    for index, day in enumerate(ordered):
        entries = days[day]
        if (
            index == len(ordered) - 1
            and index > 0
            and len(entries) < MIN_SLOTS_FOR_LAST_DAY
        ):
            continue
        worst = max(entries, key=lambda e: _severity(icon_for(e[2])))
        icon = icon_for(worst[2])
        pops = [e[4] for e in entries if e[4] is not None]
        winds = [e[5] for e in entries if e[5] is not None]
        result.append({
            "date": day.isoformat(),
            "weatherCode": worst[2],
            "label": worst[3] or "Unknown",
            "icon": icon,
            "tempMax": round(max(e[0] for e in entries), 1),
            "tempMin": round(min(e[1] for e in entries), 1),
            "precipitationProbability": (
                round(max(pops) * 100) if pops else None
            ),
            # m/s -> km/h, the unit Tripora has always reported.
            "windSpeedMax": round(max(winds) * 3.6, 1) if winds else None,
        })
    return result


def _coord_key(prefix, lat, lon) -> str:
    return f"{prefix}:{lat:.2f},{lon:.2f}"


def get_daily_forecast(lat, lon) -> ForecastResult:
    """Daily forecast (about 5 days) for a coordinate pair.

    Raises WeatherProviderError when OpenWeather cannot answer and no
    forecast from the last 24 hours is cached."""
    if not valid_coordinates(lat, lon):
        raise ValueError("invalid coordinates")
    key = _coord_key("forecast", lat, lon)

    def fetch():
        data = _get_json(
            FORECAST_URL,
            {"lat": lat, "lon": lon, "units": "metric", "lang": "en"},
            "forecast",
        )
        return daily_from_forecast(data)

    try:
        return ForecastResult(_cached(key, FORECAST_TTL_SECONDS, fetch))
    except WeatherProviderError as exc:
        stale = _cache.get(key, max_age=STALE_MAX_AGE_SECONDS)
        if stale is not None and exc.kind != "not_configured":
            logger.warning(
                "OpenWeather forecast unavailable (%s); serving cached forecast",
                exc.kind,
            )
            return ForecastResult(stale, stale=True)
        raise


# ============================================================
# CURRENT WEATHER (implemented; no screen calls it yet)
# ============================================================


def current_from_response(data) -> dict:
    if not isinstance(data, dict) or not isinstance(data.get("main"), dict):
        raise WeatherProviderError("malformed")
    main = data["main"]
    temp = _num(main.get("temp"))
    dt = data.get("dt")
    offset = data.get("timezone")
    if (
        temp is None
        or isinstance(dt, bool) or not isinstance(dt, int)
        or isinstance(offset, bool) or not isinstance(offset, int)
        or abs(offset) > 14 * 3600
    ):
        raise WeatherProviderError("malformed")
    code, label = _condition(data)
    wind = data.get("wind")
    speed = _num(wind.get("speed")) if isinstance(wind, dict) else None
    local = datetime.fromtimestamp(dt + offset, tz=timezone.utc).replace(tzinfo=None)
    return {
        "observedAt": local.isoformat(timespec="minutes"),
        "utcOffsetSeconds": offset,
        "weatherCode": code,
        "label": label or "Unknown",
        "icon": icon_for(code),
        "temp": round(temp, 1),
        "feelsLike": (
            round(_num(main.get("feels_like")), 1)
            if _num(main.get("feels_like")) is not None else None
        ),
        "humidity": _num(main.get("humidity")),
        "windSpeed": round(speed * 3.6, 1) if speed is not None else None,
    }


def get_current_weather(lat, lon) -> dict:
    if not valid_coordinates(lat, lon):
        raise ValueError("invalid coordinates")

    def fetch():
        data = _get_json(
            CURRENT_URL,
            {"lat": lat, "lon": lon, "units": "metric", "lang": "en"},
            "current weather",
        )
        return current_from_response(data)

    return _cached(_coord_key("current", lat, lon), CURRENT_TTL_SECONDS, fetch)
