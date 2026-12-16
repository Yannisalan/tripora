"""Early-warning alerts for the Tripora backend.

What it does
------------
Request handlers and hooks call ``record(signal)`` when something bad (or
unusual) happens. Events are counted in a sliding window, shared across
workers/instances through Redis when ``REDIS_URL`` works (per-process memory
otherwise). When a signal crosses its threshold an incident is OPENED and one
alert is sent to ``ALERT_WEBHOOK_URL``. While the incident is open no further
alert is sent for that signal (no alert storms). When the window count drops
below the rule's ``clear_below`` the incident is CLOSED and one recovery
message is sent. A background thread re-evaluates open incidents every
``ALERT_CHECK_SECONDS`` so recovery is noticed without new traffic.

Signals (see RULES for thresholds; each can be overridden with
``ALERT_THRESHOLD_<NAME>``):

* ``http_5xx``        repeated server errors
* ``http_429``        sudden rise in rate-limited responses (abuse / bad limits)
* ``db_error``        database connection / query failures
* ``redis_error``     rate-limit store failures (limits degrade per process)
* ``signup_failure``  registration requests failing with a server error
* ``signup_spike``    abnormal number of new accounts
* ``ai_failure``      AI provider busy / failing
* ``email_failure``   account e-mail delivery failing

What it does NOT do
-------------------
It cannot report that the backend itself is down, crashed or unreachable: a
dead process sends nothing. Pair it with an external uptime monitor polling
``/api/health`` (see docs/ALERTING.md).

Privacy
-------
Messages carry the service, environment, severity, signal, counts, threshold,
UTC time and at most a short *class name* detail (e.g. ``OperationalError``,
``503``). Never request data, e-mails, tokens, codes or exception messages:
``record()`` sanitises ``detail`` to ``[A-Za-z0-9_.:-]`` and 60 characters.

Configuration (all optional; unset ``ALERT_WEBHOOK_URL`` = fully disabled)
--------------------------------------------------------------------------
``ALERT_WEBHOOK_URL``       Discord / Slack incoming webhook or ntfy topic URL
``ALERT_WEBHOOK_FORMAT``    discord | slack | ntfy | json (default: guessed)
``ALERT_SERVICE_NAME``      default ``tripora-backend``
``ALERT_ENVIRONMENT``       default ``production`` on Render, else ``local``
``ALERT_CHECK_SECONDS``     background re-check interval (default 30)
"""

import logging
import os
import re
import threading
import time
from collections import defaultdict, deque
from dataclasses import dataclass
from datetime import datetime, timezone

logger = logging.getLogger(__name__)

HTTP_5XX = "http_5xx"
HTTP_429 = "http_429"
DB_ERROR = "db_error"
REDIS_ERROR = "redis_error"
SIGNUP_FAILURE = "signup_failure"
SIGNUP = "signup_spike"
AI_FAILURE = "ai_failure"
EMAIL_FAILURE = "email_failure"


@dataclass(frozen=True)
class Rule:
    threshold: int      # events in `window` that open an incident
    window: int         # seconds
    clear_below: int    # incident closes when the window count is below this
    severity: str
    summary: str


RULES = {
    HTTP_5XX: Rule(10, 300, 3, "critical",
                   "Repeated server errors (HTTP 5xx)"),
    HTTP_429: Rule(300, 300, 100, "warning",
                   "Sudden increase in rate-limited responses (HTTP 429)"),
    DB_ERROR: Rule(3, 120, 1, "critical",
                   "Database connection or query failures"),
    # The limiter reports a store failure at most once per REDIS_RETRY_SECONDS
    # (30 s) per process, so 2 events = an outage of ~30 s or more.
    REDIS_ERROR: Rule(2, 300, 1, "warning",
                      "Redis rate-limit store failing; limits fall back "
                      "to per-process counting"),
    SIGNUP_FAILURE: Rule(5, 600, 1, "critical",
                         "Signups failing with server errors"),
    SIGNUP: Rule(60, 600, 20, "warning",
                 "Abnormal spike in new signups"),
    AI_FAILURE: Rule(5, 600, 1, "warning",
                     "AI provider failing or busy"),
    EMAIL_FAILURE: Rule(3, 900, 1, "critical",
                        "Account e-mail delivery failing"),
}

_SAFE_DETAIL = re.compile(r"[^A-Za-z0-9_.:\-]")
_REDIS_PREFIX = "tripora:alert:"


def _now():
    return time.time()


def _iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _webhook_url():
    return (os.getenv("ALERT_WEBHOOK_URL", "") or "").strip()


def enabled():
    return bool(_webhook_url())


def _rule(signal):
    base = RULES[signal]
    raw = os.getenv("ALERT_THRESHOLD_" + signal.upper(), "")
    try:
        threshold = max(1, int(raw)) if raw.strip() else base.threshold
    except ValueError:
        threshold = base.threshold
    if threshold == base.threshold:
        return base
    clear = max(1, min(base.clear_below, threshold))
    return Rule(threshold, base.window, clear, base.severity, base.summary)


def _format():
    fmt = (os.getenv("ALERT_WEBHOOK_FORMAT", "") or "").strip().lower()
    if fmt in ("discord", "slack", "ntfy", "json"):
        return fmt
    url = _webhook_url().lower()
    if "discord.com/api/webhooks" in url or "discordapp.com/api/webhooks" in url:
        return "discord"
    if "hooks.slack.com" in url:
        return "slack"
    if "ntfy" in url:
        return "ntfy"
    return "json"


def _service():
    return (os.getenv("ALERT_SERVICE_NAME", "") or "tripora-backend").strip()


def _environment():
    env = (os.getenv("ALERT_ENVIRONMENT", "") or "").strip()
    if env:
        return env
    return "production" if os.getenv("RENDER", "").lower() == "true" else "local"


# ----------------------------------------------------------------------
# Delivery
# ----------------------------------------------------------------------

def _default_send(payload):
    """POST one notification. Runs in a background thread; never raises."""
    import httpx

    url = _webhook_url()
    if not url:
        return
    fmt = _format()
    text = payload["text"]
    try:
        if fmt == "discord":
            resp = httpx.post(url, json={"content": text[:1900]}, timeout=5)
        elif fmt == "slack":
            resp = httpx.post(url, json={"text": text}, timeout=5)
        elif fmt == "ntfy":
            resp = httpx.post(url, content=text.encode("utf-8"), timeout=5,
                              headers={"Title": payload["title"][:200],
                                       "Priority": "high" if payload["severity"] == "critical" else "default",
                                       "Tags": "rotating_light" if payload["kind"] == "alert" else "white_check_mark"})
        else:
            resp = httpx.post(url, json=payload, timeout=5)
        if resp.status_code >= 300:
            logger.warning("Alert delivery rejected (HTTP %s).", resp.status_code)
    except Exception as error:  # noqa: BLE001 - alerts must never break the app
        # The URL is a secret: log the error class only.
        logger.warning("Alert delivery failed (%s).", type(error).__name__)


_sender = _default_send


def set_sender(func):
    """Replace the delivery function (tests). Returns the previous one."""
    global _sender
    previous, _sender = _sender, func
    return previous


def _dispatch(payload):
    sender = _sender
    if sender is _default_send:
        threading.Thread(target=sender, args=(payload,), daemon=True,
                         name="tripora-alert").start()
    else:
        sender(payload)


def _message(kind, signal, rule, count, opened_at, detail, now):
    service, env = _service(), _environment()
    if kind == "alert":
        title = "[{}] {} ({}): {}".format(rule.severity.upper(), service, env,
                                          rule.summary)
        lines = [
            title,
            "Signal: {} - {} event(s) in the last {}s (threshold {}).".format(
                signal, count, rule.window, rule.threshold),
            "Detected: {}".format(_iso(now)),
        ]
        if detail:
            lines.append("Last error type: {}".format(detail))
    else:
        title = "[RESOLVED] {} ({}): {}".format(service, env, rule.summary)
        lines = [
            title,
            "Signal: {} - {} event(s) in the last {}s (clears below {}).".format(
                signal, count, rule.window, rule.clear_below),
            "Opened: {}  Resolved: {}  Duration: {}s".format(
                _iso(opened_at) if opened_at else "unknown", _iso(now),
                int(now - opened_at) if opened_at else 0),
        ]
    return {
        "kind": kind, "service": service, "environment": env,
        "severity": rule.severity if kind == "alert" else "info",
        "signal": signal, "count": count, "threshold": rule.threshold,
        "window_seconds": rule.window, "time": _iso(now),
        "detail": detail if kind == "alert" else None,
        "title": title, "text": "\n".join(lines),
    }


# ----------------------------------------------------------------------
# Counting + incident state
# ----------------------------------------------------------------------

class _MemoryStore:
    def __init__(self):
        self.lock = threading.Lock()
        self.events = defaultdict(deque)
        self.open = {}

    def add(self, signal, now, window):
        with self.lock:
            q = self.events[signal]
            q.append(now)
            self._prune(q, now, window)
            return len(q)

    def count(self, signal, now, window):
        with self.lock:
            q = self.events[signal]
            self._prune(q, now, window)
            return len(q)

    @staticmethod
    def _prune(q, now, window):
        while q and q[0] <= now - window:
            q.popleft()

    def try_open(self, signal, now):
        with self.lock:
            if signal in self.open:
                return False
            self.open[signal] = now
            return True

    def open_signals(self):
        with self.lock:
            return dict(self.open)

    def try_close(self, signal):
        with self.lock:
            return self.open.pop(signal, None)


class _RedisStore:
    """Per-minute counters + incident keys shared by every worker."""

    def __init__(self, client):
        self.client = client

    def _keys(self, signal, now, window):
        minute = int(now // 60)
        span = max(1, (window + 59) // 60)
        return ["{}cnt:{}:{}".format(_REDIS_PREFIX, signal, m)
                for m in range(minute - span + 1, minute + 1)]

    def add(self, signal, now, window):
        keys = self._keys(signal, now, window)
        pipe = self.client.pipeline(transaction=False)
        pipe.incr(keys[-1])
        pipe.expire(keys[-1], window + 120)
        pipe.mget(keys)
        _, _, values = pipe.execute()
        return sum(int(v or 0) for v in values)

    def count(self, signal, now, window):
        values = self.client.mget(self._keys(signal, now, window))
        return sum(int(v or 0) for v in values)

    def try_open(self, signal, now):
        # NX: exactly one worker/instance opens (and announces) the incident.
        return bool(self.client.set(_REDIS_PREFIX + "open:" + signal,
                                    str(now), nx=True, ex=7 * 86400))

    def open_signals(self):
        out = {}
        for signal in RULES:
            value = self.client.get(_REDIS_PREFIX + "open:" + signal)
            if value is not None:
                out[signal] = float(value)
        return out

    def try_close(self, signal):
        key = _REDIS_PREFIX + "open:" + signal
        pipe = self.client.pipeline(transaction=True)
        pipe.get(key)
        pipe.delete(key)
        opened, deleted = pipe.execute()
        # Only the worker whose DELETE removed the key announces recovery.
        return float(opened) if deleted and opened is not None else None


_memory = _MemoryStore()
_redis_store = None
_redis_checked = False
_state_lock = threading.Lock()
_last_detail = {}
_ticker = None


def _store():
    """Shared Redis store when available, else per-process memory."""
    global _redis_store, _redis_checked
    if not _redis_checked:
        with _state_lock:
            if not _redis_checked:
                _redis_checked = True
                url = (os.getenv("REDIS_URL", "") or "").strip()
                if url:
                    try:
                        import redis
                        from redis.backoff import NoBackoff
                        from redis.retry import Retry
                        _redis_store = _RedisStore(redis.Redis.from_url(
                            url, socket_connect_timeout=0.5, socket_timeout=0.5,
                            retry=Retry(NoBackoff(), 0)))
                    except Exception:  # noqa: BLE001
                        _redis_store = None
    return _redis_store or _memory


def _with_fallback(op, *args):
    store = _store()
    if store is _memory:
        return getattr(_memory, op)(*args)
    try:
        return getattr(store, op)(*args)
    except Exception:  # noqa: BLE001 - Redis down: count locally
        return getattr(_memory, op)(*args)


def _sanitise(detail):
    if detail is None:
        return None
    return _SAFE_DETAIL.sub("", str(detail))[:60] or None


def record(signal, detail=None):
    """Count one event for ``signal``; open an incident when over threshold.

    Cheap no-op when alerting is disabled. Never raises.
    """
    if not enabled() or signal not in RULES:
        return
    try:
        rule = _rule(signal)
        now = _now()
        clean = _sanitise(detail)
        if clean:
            _last_detail[signal] = clean
        count = _with_fallback("add", signal, now, rule.window)
        _ensure_ticker()
        if count >= rule.threshold and _with_fallback("try_open", signal, now):
            _dispatch(_message("alert", signal, rule, count, now,
                               _last_detail.get(signal), now))
    except Exception:  # noqa: BLE001
        logger.warning("Alert bookkeeping failed for %s.", signal)


def check_recoveries():
    """Close incidents whose signal calmed down; send one recovery each.

    Both stores are checked: an incident opened while Redis was down lives in
    this process's memory and must still be closed after Redis comes back.
    """
    if not enabled():
        return
    now = _now()
    shared = _store()
    stores = [shared, _memory] if shared is not _memory else [_memory]
    for store in stores:
        try:
            opened = store.open_signals()
        except Exception:  # noqa: BLE001 - e.g. Redis down; memory still runs
            continue
        for signal, _opened_at in opened.items():
            try:
                rule = _rule(signal)
                count = store.count(signal, now, rule.window)
                if count < rule.clear_below:
                    start = store.try_close(signal)
                    if start is not None:
                        _dispatch(_message("resolved", signal, rule, count,
                                           start, None, now))
            except Exception:  # noqa: BLE001
                logger.warning("Alert recovery check failed for %s.", signal)


def _ensure_ticker():
    global _ticker
    if _ticker is not None:
        return
    with _state_lock:
        if _ticker is not None:
            return
        try:
            interval = max(5, int(os.getenv("ALERT_CHECK_SECONDS", "30") or 30))
        except ValueError:
            interval = 30

        def loop():
            while True:
                time.sleep(interval)
                check_recoveries()

        _ticker = threading.Thread(target=loop, daemon=True,
                                   name="tripora-alert-check")
        _ticker.start()


def reset_for_tests():
    """Forget all local state (tests only)."""
    global _memory, _redis_store, _redis_checked
    _memory = _MemoryStore()
    _redis_store = None
    _redis_checked = False
    _last_detail.clear()


# ----------------------------------------------------------------------
# Wiring
# ----------------------------------------------------------------------

def install(app):
    """Count HTTP 5xx / 429 responses and database failures."""
    from sqlalchemy import event
    from sqlalchemy.engine import Engine
    from sqlalchemy.exc import DBAPIError, IntegrityError

    @app.after_request
    def _alert_on_status(response):
        status = response.status_code
        if status >= 500:
            record(HTTP_5XX, str(status))
        elif status == 429:
            record(HTTP_429)
        return response

    if not getattr(install, "_db_hooked", False):
        @event.listens_for(Engine, "handle_error")
        def _alert_on_db_error(context):
            error = context.original_exception
            # Constraint violations are application outcomes, not outages.
            if isinstance(context.sqlalchemy_exception, IntegrityError):
                return
            if context.is_disconnect or isinstance(
                context.sqlalchemy_exception, DBAPIError
            ) or error is not None:
                record(DB_ERROR, type(error).__name__ if error else "DBError")

        install._db_hooked = True
