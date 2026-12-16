"""Run ONE Tripora backend instance for local load tests (never production).

Local-only by construction:

* refuses to start unless ``TRIPORA_LOCAL_ONLY=1`` and ``FLASK_SKIP_DOTENV=1``
  are set, so ``backend/.env`` (production settings) is never read and a
  non-loopback ``DB_HOST`` (e.g. Neon) is rejected before any connection;
* Cloudflare Turnstile is replaced by a fake: tokens starting with ``ok-`` pass
  once (a reused token fails, like the real service), anything else fails;
* e-mail delivery is replaced by a fake that only sleeps (simulated provider
  latency) and counts sends. Nothing leaves the machine.

Database, Redis and limits come from the process environment (see
``security/load/README.md``). Run several instances on different ports against
the same PostgreSQL and Redis to emulate multiple backend workers/instances.

    python security/load/local_server.py --port 5101 [--threaded]
"""

import argparse
import logging
import os
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def _require_local_only():
    if os.getenv("TRIPORA_LOCAL_ONLY", "").strip() != "1":
        sys.exit("Refusing to start: set TRIPORA_LOCAL_ONLY=1.")
    if os.getenv("FLASK_SKIP_DOTENV", "").strip() != "1":
        sys.exit("Refusing to start: set FLASK_SKIP_DOTENV=1.")
    if os.getenv("DB_HOST", "") not in ("127.0.0.1", "localhost", "::1"):
        sys.exit("Refusing to start: DB_HOST must be a loopback address.")


def _install_fakes(turnstile_latency, email_latency):
    from services import turnstile
    import routes.auth as auth_routes

    used = set()
    lock = threading.Lock()
    stats = {"emails": 0}

    def fake_verify(token, expected_action, remote_ip=None):
        time.sleep(turnstile_latency)
        if not isinstance(token, str) or not token.startswith("ok-"):
            return turnstile.TurnstileResult(False, turnstile.INVALID)
        with lock:
            if token in used:
                return turnstile.TurnstileResult(
                    False, turnstile.EXPIRED_OR_REUSED)
            used.add(token)
        return turnstile.TurnstileResult(True, turnstile.OK)

    def fake_send(*_args, **_kwargs):
        time.sleep(email_latency)
        with lock:
            stats["emails"] += 1
        return True

    turnstile.verify = fake_verify
    for name in ("send_verification_code", "send_password_reset_code",
                 "send_existing_account_notice"):
        setattr(auth_routes, name, fake_send)
    return stats


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--threaded", action="store_true",
                        help="many concurrent requests per instance "
                             "(stress mode); default is one at a time, "
                             "like a gunicorn sync worker")
    parser.add_argument("--turnstile-latency", type=float, default=0.15)
    parser.add_argument("--email-latency", type=float, default=0.30)
    args = parser.parse_args()

    _require_local_only()
    sys.path.insert(0, str(ROOT / "backend"))
    os.chdir(ROOT / "backend")

    from app import app  # noqa: E402  (after env checks)

    stats = _install_fakes(args.turnstile_latency, args.email_latency)

    @app.route("/__load/stats")
    def _load_stats():  # local diagnostic only; never registered in prod
        return {"emails_sent": stats["emails"]}

    logging.getLogger("werkzeug").setLevel(logging.WARNING)
    from werkzeug.serving import run_simple

    run_simple("127.0.0.1", args.port, app, threaded=args.threaded,
               use_reloader=False, use_debugger=False)


if __name__ == "__main__":
    main()
