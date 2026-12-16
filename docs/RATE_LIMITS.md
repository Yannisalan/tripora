# Rate limits (backend)

All limits are enforced server-side by `services/rate_limiter.py`: an atomic
increment-then-compare per fixed window, stored in Redis when `REDIS_URL` is
set (shared by every worker and instance) and in per-process memory
otherwise. Values are the defaults; each can be changed with the environment
variable named in `config/settings.py`.

Keys: **IP** = real client address behind Render's proxy (`TRUSTED_PROXY_HOPS`,
IPv6 grouped by /64; a spoofed `X-Forwarded-For` cannot pick its own bucket).
**User** = the signed-in user id from a valid access token (falls back to IP
without one). **Account** / **Inbox** = keyed HMAC of the normalised e-mail,
applied inside the route (never the raw address).

> **Known production issue (found 2026-12-16, not fixed here).** In
> production, the address the app derives for anonymous requests is a
> private Render proxy address (about three distinct `10.x` values were
> recorded), not the client's. Every **IP**-keyed bucket below is therefore
> shared by all anonymous users routed through the same proxy node, which
> both weakens the limits and lets anyone exhaust them for everyone.
> User-, account- and inbox-keyed limits are not affected. The proxy chain is
> being measured with `CLIENT_IP_OBSERVATION` before `client_ip()` is changed.

A rejected request gets HTTP 429 with `Retry-After` (and `X-RateLimit-*`).
With `RATE_LIMIT_FAILURE_MODE=closed`, security-sensitive buckets answer 503
while Redis is unreachable (and for `REDIS_RETRY_SECONDS`, default 30 s,
after it returns) instead of falling back to per-process counting.

| Endpoint / scope | Limit | Window | Key | Why |
|---|---|---|---|---|
| `POST /api/auth/register` | 10 | 10 min | IP | + Turnstile + honeypot. Real people sign up once; bots are bounded even if they solve Turnstile. Shared IPs (campus, carrier NAT) may hit it during a launch event. |
| `POST /api/auth/login` | 20 | 10 min | IP | Looser than before (10): many users can share one address; guessing is bounded per account below. |
| login, per account (user + admin login) | 20 failed | 1 h | Account | Bounds credential stuffing across any number of IPs. Reset on success / password reset. Known risk: someone knowing an address can keep that account locked (A04). |
| `POST /api/auth/refresh`, `/logout` | 60 | 10 min | IP | Every signed-in app refreshes ~every 15 min; tokens are 512-bit and single-use, so this only limits load. Was 10, which could sign out users behind a shared IP. |
| `POST /api/auth/google`, `/social` | 10 | 10 min | IP | Provider token verification. |
| `POST /api/auth/forgot-password`, `/forgot-password/verify`, `/reset-password` | 5 | 15 min | IP | Brute-force targets; codes also lock after 5 wrong tries. |
| account e-mails per inbox (verification, reset, existing-account notice, resend) | 5 / 10 | 1 h / 24 h | Inbox (canonical: `+tags` dropped, Gmail dots ignored) | Stops inbox flooding and provider-quota exhaustion from any number of IPs. Over budget: register/forgot still answer generically (nothing sent); resend answers 429. |
| `POST /api/auth/verify-email` | 10 | 15 min | User | Code guessing (also 5 tries per code). |
| `POST /api/auth/verify-email/resend` | 5 | 1 h | User | + 60 s cooldown + inbox budget. |
| `PATCH /api/auth/me` | 30 | 10 min | User | Account edits. |
| `DELETE /api/auth/account` | 10 | 10 min | User | Re-authentication guessing (shares the auth limit value). |
| `POST /api/trips/generate` | 5 | 10 min | User | Most expensive AI call. |
| `POST /api/trips/<id>/regenerate`, `PATCH /api/trips/<id>`, `DELETE /api/trips/<id>` | 30 | 10 min | User | Writes; regenerate / date edits also hit the AI budget. |
| `POST /api/trips/<id>/swap-activity` | 20 | 10 min | User | AI call. |
| AI calls, platform-wide | 300 | 1 h | global | Groq spend cap. Charged only for an AI call that will actually run (A01). |
| travel search (`/api/travel/*`) | 10 | 10 min | User | Third-party paid API. |
| expenses create/update/delete | 30 | 10 min | User | Writes. |
| reads (`GET` trips, expenses, weather, `/me`, …) | 60 | 1 min | User / IP | Default for anything without its own bucket. |
| `GET /api/rates/*`, Turnstile config/challenge, `POST /api/admin/page-view`, `POST /api/csp-report` | 60 | 1 min | IP | Public, cheap. |
| admin API / admin sign-in | 60 / 10 | 10 min | IP | Admin token guessing; admin login also uses the per-account throttle. |
| unmatched URLs (404) | none | – | – | Not routed, no database access, not logged (A02). |
| `/`, `/api/health` | none | – | – | Monitors and Render health checks. |
