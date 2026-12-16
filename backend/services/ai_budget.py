"""Platform-wide AI (Groq) budget: the ``AI_GLOBAL`` rate-limit bucket.

One shared counter (key ``"global"``) caps AI calls across ALL users, so many
accounts together cannot run up unbounded provider spend.

Security finding A01: the counter used to be charged in
``app.enforce_rate_limits`` (a ``before_request`` hook) for every non-GET
request to an AI endpoint, BEFORE authentication, email verification and the
per-user bucket were checked. Anonymous requests, invalid tokens, unverified
accounts and requests the per-user limit had already rejected all consumed the
shared budget, so anyone could switch off AI planning (and trip edits) for
every user.

The budget is now charged only by ``charge_ai_global()``, which a route calls
immediately before it invokes the AI provider. By then:

* ``@jwt_required()`` has accepted a valid, unrevoked access token,
* ``app.require_verified_email`` has confirmed the account's email,
* ``app.enforce_rate_limits`` has admitted the request under the endpoint's
  per-user / per-IP bucket,
* the route has validated the input and confirmed the user owns the trip.

Rejected requests therefore never reach the charge. A trip edit that does not
rebuild the itinerary never calls it.
"""

import logging
import time

from flask import g, jsonify

from services.rate_limiter import (
    RateLimitExceeded,
    RateLimitUnavailable,
    limiter,
)

logger = logging.getLogger(__name__)

AI_GLOBAL_BUCKET = "AI_GLOBAL"
AI_GLOBAL_KEY = "global"


def charge_ai_global():
    """Count one AI call against the platform-wide budget.

    Returns ``None`` when the call may proceed. Otherwise returns the
    ``(response, status)`` to send back unchanged. The bodies and headers
    match what ``app.enforce_rate_limits`` returned for this bucket before
    A01, so clients see the same 429 / 503 as before.
    """
    try:
        limiter.check(AI_GLOBAL_BUCKET, AI_GLOBAL_KEY)
    except RateLimitUnavailable:
        logger.warning("AI global budget unavailable (closed mode)")
        resp = jsonify({
            "success": False,
            "message": "Service temporarily unavailable. Please try again.",
        })
        resp.headers["Retry-After"] = "30"
        return resp, 503
    except RateLimitExceeded as exc:
        logger.warning("AI global budget exhausted")
        # app.attach_rate_limit_headers would otherwise overwrite these
        # headers with the per-user bucket's figures. Before A01 a global
        # rejection carried the global bucket's figures; keep it that way.
        g.pop("rate_limit_headers", None)
        resp = jsonify({
            "success": False,
            "message": "Rate limit exceeded. Please try again later.",
        })
        resp.headers["Retry-After"] = str(max(0, exc.reset_at - int(time.time())))
        resp.headers["X-RateLimit-Limit"] = str(exc.limit)
        resp.headers["X-RateLimit-Remaining"] = "0"
        resp.headers["X-RateLimit-Reset"] = str(exc.reset_at)
        return resp, 429
    return None
