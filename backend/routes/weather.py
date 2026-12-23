import logging
from datetime import date, datetime, timedelta, timezone

from flask import Blueprint, jsonify
from flask_jwt_extended import (
    get_jwt_identity,
    jwt_required,
)

from sqlalchemy.orm import load_only

from config.database import db
from models.trip import Trip
from models.weather_cache import WeatherCache
from services import openweather_service as openweather
from services.openweather_service import WeatherProviderError

logger = logging.getLogger(__name__)

weather_bp = Blueprint(
    "weather",
    __name__,
    url_prefix="/api",
)

# ============================================================
# OPENWEATHER (the only weather provider; see services/openweather_service)
# ============================================================

# OpenWeather's free 5-day / 3-hour forecast reaches about 5 days past today
# (today + 5 in the destination's local time at most). A trip that starts
# later than this cannot have any forecast yet, so the route answers without
# calling OpenWeather at all. Trips of any length stay fully supported: the
# days inside the window get a forecast, later days are reported as
# "not available yet" (dates.unavailableFrom / unavailableTo).
_FORECAST_HORIZON_DAYS = 6
_FORECAST_LEAD_DAYS = 5

_NOT_YET_MESSAGE = (
    "Forecast not available yet. Forecasts appear about "
    f"{_FORECAST_LEAD_DAYS} days before your travel dates."
)
_COUNTRY_ONLY_MESSAGE = (
    "Add a city to this destination to see the weather (for example "
    "\"Tokyo, Japan\" instead of \"Japan\")."
)
_AMBIGUOUS_MESSAGE = (
    "Several places match this destination. Add the country to the "
    "destination (for example \"Paris, France\") to see the weather."
)

# ============================================================
# PERSISTENT CACHE (weather_cache table, survives Render restarts)
# ============================================================

_CACHE_TTL_SECONDS = 60 * 60  # 60 minutes, same as the forecast cache
_STALE_MAX_AGE_SECONDS = 24 * 60 * 60
_LOCATION_REUSE_MAX_AGE = timedelta(days=30)


def _cache_row(trip_id: int):
    return WeatherCache.query.filter_by(trip_id=trip_id).first()


def _cache_matches(row, destination: str, start_date, end_date) -> bool:
    return (
        row is not None
        and (row.destination or "") == destination
        and row.start_date == start_date
        and row.end_date == end_date
    )


def _row_age_seconds(row) -> float:
    return (datetime.utcnow() - row.fetched_at).total_seconds()


def _cache_get_fresh(trip_id: int, destination: str, start_date, end_date):
    """Return the stored payload when a row exists for exactly this trip /
    destination / date window AND it is within the TTL. ``None`` otherwise,
    so callers behave exactly like a cache miss."""
    row = _cache_row(trip_id)
    if not _cache_matches(row, destination, start_date, end_date):
        return None
    if _row_age_seconds(row) > _CACHE_TTL_SECONDS:
        return None
    return row.data if isinstance(row.data, dict) else None


def _cache_get_stale(trip_id: int, destination: str, start_date, end_date):
    """Return the last stored payload for exactly this trip / destination /
    dates when it is at most 24 hours old, with days before ``today``
    dropped. ``None`` otherwise. Used only when OpenWeather cannot answer."""
    row = _cache_row(trip_id)
    if not _cache_matches(row, destination, start_date, end_date):
        return None
    if _row_age_seconds(row) > _STALE_MAX_AGE_SECONDS:
        return None
    data = row.data if isinstance(row.data, dict) else None
    if data is None or not isinstance(data.get("forecast"), list):
        return None
    today = _utc_today().isoformat()
    forecast = [
        d for d in data["forecast"]
        if isinstance(d, dict) and str(d.get("date") or "") >= today
    ]
    if not forecast:
        return None
    return {**data, "forecast": forecast}


def _seed_location_from_row(trip_id, destination: str):
    """Reuse the coordinates stored with this trip's last forecast, so a
    restarted worker does not geocode the same destination again."""
    if trip_id is None:
        return
    row = _cache_row(trip_id)
    if row is None or (row.destination or "") != destination:
        return
    if datetime.utcnow() - row.fetched_at > _LOCATION_REUSE_MAX_AGE:
        return
    data = row.data if isinstance(row.data, dict) else {}
    openweather.remember_location(destination, data.get("location"))


def _cache_put(trip_id: int, destination: str, start_date, end_date, data: dict):
    """Upsert a successful forecast payload for a trip."""
    row = _cache_row(trip_id)
    if row is None:
        row = WeatherCache(trip_id=trip_id, destination=destination)
        db.session.add(row)
    row.destination = destination
    row.start_date = start_date
    row.end_date = end_date
    row.data = data
    row.fetched_at = datetime.utcnow()
    db.session.commit()


def invalidate_trip_weather(trip_id: int):
    """Drop a trip's stored forecast. Called when its destination or dates
    change; the caller's transaction commits (or rolls back) the delete."""
    WeatherCache.query.filter_by(trip_id=trip_id).delete(
        synchronize_session=False
    )


def _utc_today() -> date:
    """Return today's UTC calendar date.

    Trips store date-only values with no timezone, so a deterministic server
    "today" is what the weather window should be measured against.
    """
    return datetime.now(timezone.utc).date()


def _starts_beyond_horizon(start_date: date, today: date) -> bool:
    return start_date > today + timedelta(days=_FORECAST_HORIZON_DAYS - 1)


def _days_in_trip(days, start_date: date, end_date: date):
    start, end = start_date.isoformat(), end_date.isoformat()
    return [d for d in days if start <= d["date"] <= end]


# ============================================================
# HELPERS
# ============================================================

def _get_owned_trip(trip_id: int, user_id: int):
    # Only what the forecast needs, not the itinerary JSON.
    return Trip.query.options(
        load_only(Trip.id, Trip.destination, Trip.start_date, Trip.end_date)
    ).filter_by(id=trip_id, user_id=user_id).first()


def get_forecast_for_generation(
    destination: str,
    start_date: date,
    end_date: date,
    trip_id: int | None = None,
):
    """Return the per-day forecast list for itinerary generation.

    Only days OpenWeather actually forecasts are returned (at most about the
    first 5 days of a trip); later days are simply absent, and the itinerary
    prompt makes no weather assumption for them. Uses the trip's stored
    forecast when fresh, and the shared location caches otherwise. Returns
    an empty list instead of raising, so an unavailable forecast never
    blocks generation.
    """
    try:
        destination = (destination or "").strip()
        if trip_id is not None:
            cached = _cache_get_fresh(
                trip_id, destination, start_date, end_date
            )
            if cached is not None:
                forecast = cached.get("forecast")
                if isinstance(forecast, list):
                    return forecast

        if end_date < _utc_today() or _starts_beyond_horizon(
            start_date, _utc_today()
        ):
            return []

        _seed_location_from_row(trip_id, destination)
        geo = openweather.resolve_destination(destination)
        if geo.status != "ok":
            return []

        result = openweather.get_daily_forecast(
            geo.location["latitude"], geo.location["longitude"]
        )
        return _days_in_trip(result.days, start_date, end_date)
    except WeatherProviderError:
        pass
    except Exception:
        logger.exception("Failed to build weather context for generation")
        return []

    # OpenWeather could not answer: reuse this trip's recent forecast if any.
    try:
        if trip_id is not None:
            stale = _cache_get_stale(trip_id, destination, start_date, end_date)
            if stale is not None:
                return stale["forecast"]
        return []
    except Exception:
        logger.exception("Failed to build weather context for generation")
        return []


# ============================================================
# ENDPOINT
# GET /api/trips/<trip_id>/weather
# ============================================================

@weather_bp.route(
    "/trips/<int:trip_id>/weather",
    methods=["GET"],
)
@jwt_required()
def get_trip_weather(trip_id: int):
    user_id = get_jwt_identity()
    try:
        user_id = int(user_id)
    except (TypeError, ValueError):
        return jsonify({
            "success": False,
            "message": "Invalid token.",
        }), 401

    trip = _get_owned_trip(trip_id, user_id)
    if trip is None:
        return jsonify({
            "success": False,
            "message": "Trip not found.",
        }), 404

    destination = (trip.destination or "").strip()
    if not destination:
        return jsonify({
            "success": False,
            "message": "This trip has no destination.",
            "available": False,
            "reason": "no_destination",
        }), 200

    if trip.start_date is None or trip.end_date is None:
        return jsonify({
            "success": True,
            "available": False,
            "reason": "missing_dates",
            "message": "Add travel dates to see the weather forecast.",
            "destination": destination,
        }), 200

    # Use the UTC calendar date so "today" is deterministic on the server
    # regardless of the host timezone.
    today = _utc_today()

    if trip.end_date < today:
        return jsonify({
            "success": True,
            "available": False,
            "reason": "trip_ended",
            "message": "This trip has already ended.",
            "destination": destination,
        }), 200

    trip_dates = {
        "start": trip.start_date.isoformat(),
        "end": trip.end_date.isoformat(),
    }

    def not_yet_available():
        return jsonify({
            "success": True,
            "available": False,
            "reason": "forecast_not_yet_available",
            "message": _NOT_YET_MESSAGE,
            "destination": destination,
            "dates": {
                **trip_dates,
                "unavailableFrom": trip.start_date.isoformat(),
                "unavailableTo": trip.end_date.isoformat(),
            },
        }), 200

    def provider_unavailable():
        stale = _cache_get_stale(
            trip_id, destination, trip.start_date, trip.end_date
        )
        if stale is not None:
            return jsonify({
                "success": True,
                "available": True,
                "cached": True,
                **stale,
                "stale": True,
            }), 200
        return jsonify({
            "success": True,
            "available": False,
            "reason": "forecast_unavailable",
            "message": "Weather forecast is temporarily unavailable.",
            "destination": destination,
            "dates": trip_dates,
        }), 200

    # No forecast can exist yet: answer without any OpenWeather request.
    if _starts_beyond_horizon(trip.start_date, today):
        return not_yet_available()

    # Check the persistent cache first.
    cached = _cache_get_fresh(
        trip_id, destination, trip.start_date, trip.end_date
    )
    if cached is not None:
        return jsonify({
            "success": True,
            "available": True,
            "cached": True,
            **cached,
        }), 200

    _seed_location_from_row(trip_id, destination)
    try:
        geo = openweather.resolve_destination(destination)
    except WeatherProviderError:
        return provider_unavailable()

    if geo.status == "country_only":
        return jsonify({
            "success": True,
            "available": False,
            "reason": "country_only_destination",
            "message": _COUNTRY_ONLY_MESSAGE,
            "destination": destination,
        }), 200

    if geo.status == "ambiguous":
        return jsonify({
            "success": True,
            "available": False,
            "reason": "ambiguous_destination",
            "message": _AMBIGUOUS_MESSAGE,
            "destination": destination,
        }), 200

    if geo.status != "ok":
        return jsonify({
            "success": True,
            "available": False,
            "reason": "geocoding_failed",
            "message": (
                "Weather data is not available for this destination."
            ),
            "destination": destination,
        }), 200

    location = geo.location
    try:
        result = openweather.get_daily_forecast(
            location["latitude"], location["longitude"]
        )
    except WeatherProviderError:
        return provider_unavailable()

    forecast = _days_in_trip(result.days, trip.start_date, trip.end_date)
    if not forecast:
        last_day = result.days[-1]["date"] if result.days else ""
        if trip.start_date.isoformat() > last_day:
            return not_yet_available()
        return provider_unavailable()

    forecast_start = forecast[0]["date"]
    forecast_end = forecast[-1]["date"]
    dates = {
        **trip_dates,
        "forecastStart": forecast_start,
        "forecastEnd": forecast_end,
    }
    if forecast_end < trip.end_date.isoformat():
        # Later trip days are beyond the forecast window: say so instead of
        # inventing weather for them.
        unavailable_from = date.fromisoformat(forecast_end) + timedelta(days=1)
        dates["unavailableFrom"] = unavailable_from.isoformat()
        dates["unavailableTo"] = trip.end_date.isoformat()

    payload = {
        "destination": destination,
        "location": {
            "name": location.get("name") or destination,
            "country": location.get("country") or "",
            "latitude": location["latitude"],
            "longitude": location["longitude"],
        },
        "dates": dates,
        "forecast": forecast,
    }

    if result.stale:
        # Served from the location cache after OpenWeather failed: show it,
        # flagged, but do not store it as a fresh forecast.
        return jsonify({
            "success": True,
            "available": True,
            "cached": True,
            **payload,
            "stale": True,
        }), 200

    _cache_put(
        trip_id,
        destination,
        trip.start_date,
        trip.end_date,
        payload,
    )

    return jsonify({
        "success": True,
        "available": True,
        "cached": False,
        **payload,
    }), 200
