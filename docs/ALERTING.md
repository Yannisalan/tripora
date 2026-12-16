# Early-warning alerting

Two layers. Neither is configured in production yet: both need the owner to
create an account / channel and set environment variables.

## 1. In-app alerts (`backend/services/alerting.py`)

The backend counts failure signals and posts ONE message to a webhook when a
signal crosses its threshold, then ONE recovery message when it calms down.

| Signal | Opens at | Window | Closes below | Severity | Source |
|---|---|---|---|---|---|
| `http_5xx` | 10 | 5 min | 3 | critical | every response with status >= 500 |
| `http_429` | 300 | 5 min | 100 | warning | every 429 (abuse, or limits set too tight) |
| `db_error` | 3 | 2 min | 1 | critical | SQLAlchemy `handle_error` (connect/query failures; constraint violations ignored) |
| `redis_error` | 2 | 5 min | 1 | warning | rate-limit store failures (limiter falls back per process) |
| `signup_failure` | 5 | 10 min | 1 | critical | registration answered with a server error |
| `signup_spike` | 60 | 10 min | 20 | warning | new accounts created |
| `ai_failure` | 5 | 10 min | 1 | warning | Groq busy / failing (trip routes) |
| `email_failure` | 3 | 15 min | 1 | critical | account e-mail delivery returned failure |

Thresholds: `ALERT_THRESHOLD_<SIGNAL>` (e.g. `ALERT_THRESHOLD_HTTP_5XX=20`).

**De-duplication.** Counters and the "incident open" flag live in Redis
(`tripora:alert:*`), so with several workers/instances exactly one alert and
one recovery are sent per incident. Without Redis (or while Redis itself is
down) each process counts and alerts on its own: expect one message per
worker for the same problem.

**Message contents.** Service, environment, severity, signal, count,
threshold, window, UTC time and at most an error *type* (`OperationalError`,
`503`). Never request data, e-mail addresses, tokens, OTPs, passwords or
exception messages; `detail` is stripped to `[A-Za-z0-9_.:-]`, 60 chars.

**Configuration** (Render → Environment; nothing happens while unset):

| Variable | Value |
|---|---|
| `ALERT_WEBHOOK_URL` | the channel URL (treat it as a secret) |
| `ALERT_WEBHOOK_FORMAT` | `ntfy`, `discord`, `slack` or `json` (guessed from the URL if unset) |
| `ALERT_ENVIRONMENT` | optional, defaults to `production` on Render |
| `ALERT_CHECK_SECONDS` | optional, recovery re-check interval (default 30) |

**Simplest channels (free):**

* **ntfy** (ntfy.sh): no account needed; install the ntfy app, subscribe to
  a long random topic name, set `ALERT_WEBHOOK_URL=https://ntfy.sh/<topic>`.
  Anyone who guesses the topic can read it, so use 30+ random characters.
* **Discord**: a private server → channel → Integrations → Webhooks → copy
  URL. Phone notifications through the Discord app.

### Detection delay (honest numbers)

* Alerts are *threshold* based: the first few failures never alert. A DB
  outage alerted after 25 s in the local test (3 failed requests); with low
  traffic it alerts only once 3 requests have failed. **No traffic = no
  alert.**
* Recovery is announced only after a full quiet window: 2 min (DB) up to
  15 min (e-mail), plus up to `ALERT_CHECK_SECONDS`.
* A crashed, hung or unreachable backend sends nothing. That is what layer 2
  is for.

### Verified locally (2026-12-16)

End-to-end against a local webhook receiver, 2 instances, real PostgreSQL /
Redis containers: DB stopped → `db_error`, `signup_failure`, `http_5xx`
alerts (one each across both instances); 429 flood → `http_429`; DB back →
`RESOLVED` messages; Redis stopped → `redis_error` (one per instance, see
de-duplication) and `/api/health` reported `degraded`. No e-mail address,
token or password appeared in any payload. Delivery to a real ntfy /
Discord / Slack endpoint has NOT been tested (no channel configured).

## 2. External uptime monitor (backend down / unreachable)

Needs an external service; nothing inside the backend can report its own
death. Free options at the time of writing (check current terms):

* **UptimeRobot** free plan: HTTP(S) or keyword monitor, 5-minute interval,
  e-mail/app alerts with "down" and "up" notifications.
* **Better Stack (Uptime)** free tier: similar, also with a status page.

Suggested monitor:

* URL `https://tripora-4mt3.onrender.com/api/health`, method GET.
* Alert when: status is not 200, OR (keyword monitor) the body does not
  contain `"status":"healthy"` — that also catches `degraded` (Redis down).
* Timeout 30 s (a DB outage makes `/api/health` answer 500 after up to
  ~20 s with the current `DB_CONNECT_TIMEOUT=10`).

Limits: with a 5-minute interval an outage can last up to ~5 minutes (plus
confirmation re-checks) before the first alert. On Render's free instance
type the service sleeps when idle and the first request after sleep can take
~50 s; a monitor polling every 5 minutes keeps it awake (it then uses the
monthly free instance hours continuously) and a cold start may still trip a
short timeout. Render's own health check (Settings → Health Check Path =
`/api/health`) restarts an unhealthy instance but is not a notification
channel; check the Render dashboard for the notification options of your
plan.
