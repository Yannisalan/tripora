"""Client-IP proxy-chain OBSERVATION (Phase 1). Changes nothing.

Purpose
-------
Production rate limits currently key anonymous traffic on a private Render
address, and it is not yet known what the forwarded headers look like when
they reach the app (see docs/RATE_LIMITS.md). This module records, from
normal traffic, the *shape* of the proxy chain so a later change can be
based on evidence:

* the original WSGI connection peer (before ProxyFix): private/public IPv4/6,
  invalid or missing;
* ``X-Forwarded-For``: entry count and the class of each entry counted from
  the RIGHT — ``P`` private/internal, ``C`` Cloudflare range, ``G`` other
  public, ``X`` invalid — plus missing / too-long / ``ip:port`` counts;
* ``CF-Connecting-IP``: absent / invalid / valid, and the right-counted
  position of the parsed ``X-Forwarded-For`` entry it equals (``R1`` = last);
* ``X-Forwarded-Proto``: entry count, rightmost is https, all are https.

Guarantees
----------
* It never changes the request, ``client_ip()``, rate-limit keys, ProxyFix,
  logging of activity/audit, Turnstile or any response.
* It never stores or logs an IP address, a raw header, a token, a cookie or
  any personal data: only class letters and counts.
* Counters live in process memory and are emitted as ONE compact log line
  per interval (default 10 min) per worker, not per request.
* Distinct shapes are bounded (``MAX_SHAPES``); extra shapes are counted in
  ``other``. Headers are length/entry capped before parsing; any error is
  swallowed and counted, never raised.
* Disabled unless ``CLIENT_IP_OBSERVATION`` is true; then it is not even
  registered as a request hook. No API endpoint exposes it.
"""

import ipaddress
import json
import logging
import os
import threading
import time

from services.cloudflare_ips import is_cloudflare

logger = logging.getLogger("tripora.client_ip_observation")

MAX_SHAPES = 200            # distinct shape keys kept per interval
MAX_HEADER_CHARS = 2048     # longer headers are only counted as "too_long"
MAX_ENTRIES = 16            # entries classified per header
SHOWN_POSITIONS = 6         # positions spelled out in a shape key (from right)

_TRUE = {"1", "true", "yes", "on"}


def enabled():
    return (os.getenv("CLIENT_IP_OBSERVATION", "") or "").strip().lower() in _TRUE


def _interval():
    try:
        value = int(os.getenv("CLIENT_IP_OBSERVATION_INTERVAL", "600") or 600)
    except ValueError:
        value = 600
    return max(60, min(86400, value))


# ----------------------------------------------------------------------
# Classification (no address ever leaves these functions)
# ----------------------------------------------------------------------

def _parse(value):
    """ipaddress object for a bare IP (IPv4-mapped IPv6 -> IPv4), else None."""
    try:
        address = ipaddress.ip_address(str(value).strip())
    except ValueError:
        return None
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
        address = address.ipv4_mapped
    return address


def _looks_like_ip_port(value):
    """``1.2.3.4:80`` or ``[2001:db8::1]:80`` — counted, never accepted."""
    text = str(value).strip()
    if text.startswith("[") and "]:" in text:
        return _parse(text[1:text.index("]")]) is not None
    host, sep, port = text.rpartition(":")
    return bool(sep) and port.isdigit() and "." in host and _parse(host) is not None


def _letter(address):
    if address is None:
        return "X"
    if is_cloudflare(address):
        return "C"
    if not address.is_global:
        return "P"
    return "G"


def classify_peer(value):
    if not value:
        return "missing"
    address = _parse(value)
    if address is None:
        return "invalid"
    family = "v4" if address.version == 4 else "v6"
    return ("private_" if not address.is_global else "public_") + family


def classify_xff(raw):
    """Return (shape, details dict, parsed addresses right-to-left)."""
    details = {"port_form": 0}
    if raw is None:
        return "missing", details, []
    if len(raw) > MAX_HEADER_CHARS:
        return "too_long", details, []
    parts = [p for p in raw.split(",")]
    if not any(p.strip() for p in parts):
        return "empty", details, []
    entries = list(reversed(parts))[:MAX_ENTRIES]
    letters, parsed = [], []
    for entry in entries:
        address = _parse(entry)
        if address is None and _looks_like_ip_port(entry):
            details["port_form"] += 1
        letters.append(_letter(address))
        parsed.append(address)
    shown = ",".join(letters[:SHOWN_POSITIONS])
    extra = len(parts) - SHOWN_POSITIONS
    shape = "n{}:{}".format(len(parts), shown + ("+{}".format(extra) if extra > 0 else ""))
    return shape, details, parsed


def classify_cf(raw, xff_parsed_rtl):
    if raw is None:
        return "absent"
    if len(raw) > 128:
        return "invalid"
    address = _parse(raw)
    if address is None:
        return "invalid"
    for index, candidate in enumerate(xff_parsed_rtl, start=1):
        if candidate is not None and candidate == address:
            return "valid:R{}".format(index)
    return "valid:nomatch"


def classify_xfp(raw):
    if raw is None:
        return "missing"
    if len(raw) > 256:
        return "too_long"
    values = [v.strip().lower() for v in raw.split(",")]
    return "n{}:last_https={}:all_https={}".format(
        len(values),
        int(bool(values) and values[-1] == "https"),
        int(bool(values) and all(v == "https" for v in values)),
    )


# ----------------------------------------------------------------------
# Aggregation
# ----------------------------------------------------------------------

class _Aggregator:
    def __init__(self):
        self.lock = threading.Lock()
        self._reset(time.time())

    def _reset(self, now):
        self.started = now
        self.total = 0
        self.errors = 0
        self.other = 0
        self.port_form_requests = 0
        self.shapes = {}
        self.peer = {}
        self.xff = {}
        self.cf = {}
        self.xfp = {}

    @staticmethod
    def _bump(table, key, limit=None):
        if key in table or limit is None or len(table) < limit:
            table[key] = table.get(key, 0) + 1
            return True
        return False

    def add(self, peer, xff, cf, xfp, port_form):
        with self.lock:
            self.total += 1
            if port_form:
                self.port_form_requests += 1
            self._bump(self.peer, peer, MAX_SHAPES)
            if not self._bump(self.xff, xff, MAX_SHAPES):
                self.other += 1
            self._bump(self.cf, cf, MAX_SHAPES)
            self._bump(self.xfp, xfp, MAX_SHAPES)
            key = "peer={}|xff={}|cf={}|xfp={}".format(peer, xff, cf, xfp)
            if not self._bump(self.shapes, key, MAX_SHAPES):
                self.other += 1

    def error(self):
        with self.lock:
            self.total += 1
            self.errors += 1

    def snapshot(self):
        with self.lock:
            return {
                "seconds": int(time.time() - self.started),
                "total": self.total,
                "errors": self.errors,
                "other_overflow": self.other,
                "port_form_requests": self.port_form_requests,
                "peer": dict(self.peer),
                "xff": dict(self.xff),
                "cf_connecting_ip": dict(self.cf),
                "xfp": dict(self.xfp),
                "top_shapes": dict(sorted(self.shapes.items(),
                                          key=lambda kv: -kv[1])[:20]),
                "distinct_shapes": len(self.shapes),
            }

    def take_if_due(self, now, interval):
        with self.lock:
            if now - self.started < interval or self.total == 0:
                return None
        snap = self.snapshot()
        with self.lock:
            self._reset(now)
        return snap


_agg = _Aggregator()


def observe_environ(environ):
    """Record one request's proxy-chain shape. Never raises, never mutates."""
    try:
        orig = environ.get("werkzeug.proxy_fix.orig")
        peer_raw = orig.get("REMOTE_ADDR") if isinstance(orig, dict) else environ.get("REMOTE_ADDR")
        xff_shape, details, parsed = classify_xff(environ.get("HTTP_X_FORWARDED_FOR"))
        _agg.add(
            classify_peer(peer_raw),
            xff_shape,
            classify_cf(environ.get("HTTP_CF_CONNECTING_IP"), parsed),
            classify_xfp(environ.get("HTTP_X_FORWARDED_PROTO")),
            details["port_form"] > 0,
        )
    except Exception:  # noqa: BLE001 - observation must never affect a request
        _agg.error()
    maybe_emit()


def maybe_emit(force=False):
    """Log one compact, IP-free summary when the interval has elapsed."""
    try:
        now = time.time()
        snap = _agg.snapshot() if force else _agg.take_if_due(now, _interval())
        if snap is None:
            return None
        if force:
            _agg._reset(now)
        logger.info("client-ip observation pid=%s %s", os.getpid(),
                    json.dumps(snap, sort_keys=True, separators=(",", ":")))
        return snap
    except Exception:  # noqa: BLE001
        return None


def snapshot():
    """Current counters (tests / local diagnostics only; not an endpoint)."""
    return _agg.snapshot()


def reset():
    _agg._reset(time.time())


def install(app):
    """Register the observation hook only when enabled."""
    if not enabled():
        return False

    @app.before_request
    def _observe_client_ip_chain():
        from flask import request
        observe_environ(request.environ)
        return None

    logger.info("client-ip observation enabled (interval %ss, max %s shapes).",
                _interval(), MAX_SHAPES)
    return True
