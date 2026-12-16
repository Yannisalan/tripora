# Local burst / resilience tests

Repeatable load tests for signups and outages. **Local only**: every script
refuses non-loopback URLs and database hosts, `TRIPORA_LOCAL_ONLY=1` keeps
`backend/.env` (production settings) out of the process, Cloudflare
Turnstile and e-mail delivery are replaced by fakes, and no AI call is made.
Never point these at Render, Neon or the public site.

## Files

| File | Purpose |
|---|---|
| `local_server.py` | Runs ONE backend instance on a loopback port with fake Turnstile (tokens `ok-…`, single use, ~150 ms) and fake e-mail (~300 ms, counted). `--threaded` = many concurrent requests per instance (stress); default = one at a time, like a gunicorn sync worker. |
| `signup_burst.py` | Fires N `POST /api/auth/register` at the same instant (thread barrier), round-robin over instances. Scenarios `distinct`, `same-email`, `mixed`; `--distinct-ips` gives each request its own `X-Forwarded-For` (run instances with `TRUSTED_PROXY_HOPS=1`). Prints status counts, 429s with `Retry-After`, latency median/p95/max and, with `LOAD_DB_URL`, integrity checks (duplicate e-mails, half-created accounts). |

## Setup (Git Bash, repo root)

Throwaway containers on loopback (pick your own passwords; never reuse real ones):

```bash
podman machine start
podman run -d --name tripora-stress-pg16 -e POSTGRES_USER=tripora_owner \
  -e POSTGRES_PASSWORD=<local-owner-pw> -e POSTGRES_DB=tripora_stress_test \
  -p 127.0.0.1:55434:5432 docker.io/library/postgres:16-alpine
podman run -d --name tripora-stress-redis -p 127.0.0.1:56381:6379 docker.io/library/redis:7-alpine

cd backend
TRIPORA_LOCAL_ONLY=1 FLASK_SKIP_DOTENV=1 TRIPORA_ENV_FILE="$PWD/.no-such-env-file" \
DB_USER=tripora_owner DB_PASSWORD=<local-owner-pw> DB_HOST=127.0.0.1 DB_PORT=55434 \
DB_NAME=tripora_stress_test JWT_SECRET_KEY=<32+ chars> GROQ_API_KEY=dummy \
venv/Scripts/python -m flask --app wsgi db upgrade
podman exec tripora-stress-pg16 psql -U tripora_owner -d tripora_stress_test \
  -c "CREATE ROLE tripora_runtime LOGIN PASSWORD '<local-runtime-pw>';"
MSYS_NO_PATHCONV=1 podman cp db/roles.sql tripora-stress-pg16:/tmp/roles.sql
MSYS_NO_PATHCONV=1 podman exec tripora-stress-pg16 psql -U tripora_owner \
  -d tripora_stress_test -v migrator=tripora_owner -f /tmp/roles.sql
cd ..
```

## Run

Environment for every instance (runtime role, so RLS applies):

```bash
export TRIPORA_LOCAL_ONLY=1 FLASK_SKIP_DOTENV=1 TRIPORA_ENV_FILE="$PWD/backend/.no-such-env-file"
export DB_USER=tripora_runtime DB_PASSWORD=<local-runtime-pw> DB_HOST=127.0.0.1 \
       DB_PORT=55434 DB_NAME=tripora_stress_test JWT_SECRET_KEY=<32+ chars> \
       GROQ_API_KEY=dummy REDIS_URL=redis://127.0.0.1:56381/0 RATE_LIMIT_ENABLED=true \
       TRUSTED_PROXY_HOPS=1 TURNSTILE_ENABLED=true TURNSTILE_SECRET_KEY=fake \
       TURNSTILE_SITE_KEY=fake REQUEST_LOGGING_ENABLED=true
backend/venv/Scripts/python security/load/local_server.py --port 5101 &
backend/venv/Scripts/python security/load/local_server.py --port 5102 &

LOAD_DB_URL="postgresql+psycopg://tripora_owner:<local-owner-pw>@127.0.0.1:55434/tripora_stress_test" \
backend/venv/Scripts/python security/load/signup_burst.py \
  --urls http://127.0.0.1:5101,http://127.0.0.1:5102 --count 100 --scenario distinct --distinct-ips
```

Flush the test Redis between runs (`podman exec tripora-stress-redis redis-cli FLUSHDB`)
so earlier runs do not spend the per-IP budgets.

## What a healthy run looks like (2026-12-16, Windows host, PG 16, Redis 7)

| Scenario | Expected |
|---|---|
| 100 distinct addresses, 100 IPs, 2 sync instances | 100 × 201, 0 duplicates, 0 half-created accounts, 0 tracebacks. Latency is queueing: ~0.7–1.1 s of work per signup (Turnstile + 2 scrypt hashes + e-mail) on 2 workers. |
| 100 distinct addresses, ONE IP | 10 × 201, 90 × 429 with `Retry-After` (per-IP register budget, shared via Redis by both instances). |
| 100 requests, SAME address, threaded | 100 × 201 (generic), 1 account, 0 × 500, at most 5 e-mails to that inbox. |
| mixed (conflicts, reused/invalid Turnstile tokens) | 201s + intentional `400 turnstile_failed`, 0 × 500, 0 duplicates. |

Timings vary a lot with host load; compare before/after on the same machine
in the same session.
