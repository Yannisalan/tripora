"""Fire N registration requests at local Tripora instances at the same moment.

Never point this at production: every URL must be a loopback address.

    python security/load/signup_burst.py --urls http://127.0.0.1:5101 \
        --count 100 --scenario distinct --distinct-ips

Scenarios
---------
distinct      N different e-mail addresses.
same-email    N requests for ONE address (duplicate race).
mixed         half distinct; the rest spread over 5 addresses with
              conflicting names/passwords; 5 requests reuse a Turnstile
              token and 5 carry an invalid one.

``--distinct-ips`` gives every request its own ``X-Forwarded-For`` address
(the instance must run with ``TRUSTED_PROXY_HOPS=1``, emulating Render's
proxy). Without it all requests share one client address.

If ``LOAD_DB_URL`` is set (a SQLAlchemy URL for the LOCAL test database,
read-only use), the run is followed by integrity checks on the rows it
created. The URL is never printed.
"""

import argparse
import json
import os
import secrets
import statistics
import sys
import threading
import time
import uuid
from collections import Counter
from urllib.parse import urlparse

import httpx

LOOPBACK = {"127.0.0.1", "localhost", "::1"}


def _check_urls(urls):
    for url in urls:
        if urlparse(url).hostname not in LOOPBACK:
            sys.exit("Refusing: {} is not a loopback URL.".format(url))


def _payloads(count, scenario, prefix):
    password = "Burst-{}-pass1".format(secrets.token_hex(4))
    items = []
    for i in range(count):
        token = "ok-{}".format(uuid.uuid4().hex)
        if scenario == "distinct":
            email = "{}-{}@example.com".format(prefix, i)
            body = {"name": "Load {}".format(i), "email": email,
                    "password": password}
        elif scenario == "same-email":
            body = {"name": "Same {}".format(i),
                    "email": "{}-same@example.com".format(prefix),
                    "password": "{}-{}".format(password, i)}
        else:  # mixed
            if i < count // 2:
                email = "{}-{}@example.com".format(prefix, i)
            else:
                email = "{}-shared{}@Example.com".format(prefix, i % 5)
            body = {"name": "Mix {}".format(i), "email": email,
                    "password": "{}-{}".format(password, i)}
        body["turnstileToken"] = token
        body["website"] = ""
        items.append(body)
    if scenario == "mixed":
        for i in range(5):                      # reused Turnstile tokens
            items[-1 - i]["turnstileToken"] = items[0]["turnstileToken"]
        for i in range(5, 10):                  # invalid Turnstile tokens
            items[-1 - i]["turnstileToken"] = "bad-token"
    return items


def run(urls, count, scenario, distinct_ips, timeout, prefix):
    bodies = _payloads(count, scenario, prefix)
    barrier = threading.Barrier(count)
    results = [None] * count

    def worker(i):
        url = urls[i % len(urls)].rstrip("/") + "/api/auth/register"
        headers = {"Content-Type": "application/json"}
        if distinct_ips:
            headers["X-Forwarded-For"] = "10.{}.{}.{}".format(
                (i >> 16) & 255, (i >> 8) & 255, i & 255 or 1)
        with httpx.Client(timeout=timeout) as client:
            barrier.wait()
            started = time.perf_counter()
            try:
                resp = client.post(url, json=bodies[i], headers=headers)
                elapsed = time.perf_counter() - started
                try:
                    data = resp.json()
                except ValueError:
                    data = {}
                results[i] = {
                    "status": resp.status_code,
                    "latency": elapsed,
                    "code": data.get("code") or data.get("error"),
                    "retry_after": resp.headers.get("Retry-After"),
                }
            except Exception as error:  # noqa: BLE001 - report, never raise
                results[i] = {
                    "status": "EXC:" + type(error).__name__,
                    "latency": time.perf_counter() - started,
                    "code": None, "retry_after": None,
                }

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    wall = time.perf_counter()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    wall = time.perf_counter() - wall
    return bodies, results, wall


def _pct(values, q):
    if not values:
        return None
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(round(q * (len(ordered) - 1)))))
    return round(ordered[idx], 3)


def summarize(results, wall):
    statuses = Counter(str(r["status"]) for r in results)
    lat = [r["latency"] for r in results]
    rate_limited = [r for r in results if r["status"] == 429]
    return {
        "requests": len(results),
        "wall_seconds": round(wall, 3),
        "by_status": dict(sorted(statuses.items())),
        "created_201": statuses.get("201", 0),
        "rate_limited_429": len(rate_limited),
        "rate_limited_with_retry_after": sum(
            1 for r in rate_limited if r["retry_after"]),
        "turnstile_rejected_400": sum(
            1 for r in results
            if r["status"] == 400 and r["code"] == "turnstile_failed"),
        "server_errors_5xx": sum(
            1 for r in results
            if isinstance(r["status"], int) and r["status"] >= 500),
        "transport_failures": sum(
            1 for r in results if not isinstance(r["status"], int)),
        "latency_s": {
            "median": round(statistics.median(lat), 3) if lat else None,
            "p95": _pct(lat, 0.95),
            "max": round(max(lat), 3) if lat else None,
        },
    }


def integrity(prefix):
    url = os.getenv("LOAD_DB_URL", "")
    if not url:
        return None
    from sqlalchemy import create_engine, text

    host = urlparse(url.replace("+psycopg", "")).hostname
    if host not in LOOPBACK:
        sys.exit("Refusing: LOAD_DB_URL is not a loopback database.")
    eng = create_engine(url)
    like = prefix.lower() + "-%"
    with eng.connect() as conn:
        q = lambda sql: conn.execute(text(sql), {"p": like}).scalar()  # noqa: E731
        report = {
            "user_rows": q("SELECT count(*) FROM users WHERE lower(email) LIKE :p"),
            "distinct_emails": q(
                "SELECT count(DISTINCT lower(email)) FROM users "
                "WHERE lower(email) LIKE :p"),
            "duplicate_emails": q(
                "SELECT count(*) FROM (SELECT lower(email) FROM users "
                "WHERE lower(email) LIKE :p GROUP BY 1 HAVING count(*) > 1) d"),
            "unverified_without_code": q(
                "SELECT count(*) FROM users WHERE lower(email) LIKE :p "
                "AND email_verified = false "
                "AND email_verification_code_hash IS NULL"),
            "verified_rows": q(
                "SELECT count(*) FROM users WHERE lower(email) LIKE :p "
                "AND email_verified = true"),
            "mixed_case_emails": q(
                "SELECT count(*) FROM users WHERE lower(email) LIKE :p "
                "AND email <> lower(email)"),
        }
    eng.dispose()
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--urls", required=True)
    parser.add_argument("--count", type=int, default=100)
    parser.add_argument("--scenario", default="distinct",
                        choices=("distinct", "same-email", "mixed"))
    parser.add_argument("--distinct-ips", action="store_true")
    parser.add_argument("--timeout", type=float, default=120.0)
    parser.add_argument("--prefix", default=None)
    parser.add_argument("--label", default="")
    args = parser.parse_args()

    urls = [u.strip() for u in args.urls.split(",") if u.strip()]
    _check_urls(urls)
    prefix = args.prefix or "burst{}".format(uuid.uuid4().hex[:8])

    _, results, wall = run(urls, args.count, args.scenario,
                           args.distinct_ips, args.timeout, prefix)
    out = {"label": args.label, "scenario": args.scenario,
           "instances": len(urls), "distinct_ips": args.distinct_ips,
           "prefix": prefix, "summary": summarize(results, wall),
           "integrity": integrity(prefix)}
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
