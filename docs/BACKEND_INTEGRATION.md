# Tripora — Frontend ↔ Backend Integration

How the Flutter app talks to the Flask API and the external services behind
it. It describes the code as it is now. Step-by-step deployment, database
roles, admin provisioning and Turnstile rollout are in
[`DEPLOYMENT.md`](DEPLOYMENT.md); Google sign-in setup is in
[`GOOGLE_SIGN_IN.md`](GOOGLE_SIGN_IN.md). This document does not repeat them.

---

## 1. Architecture

```
Flutter app (web on Vercel; Android/iOS builds)
   │  HTTPS + JSON, Authorization: Bearer <access token>
   ▼
Flask API (Render web service, gunicorn, wsgi:app)
   ├─ PostgreSQL (Neon) via SQLAlchemy + psycopg v3, Row-Level Security
   ├─ Redis (optional, rate limits)
   ├─ Groq            → itinerary generation and activity swaps
   ├─ Travelpayouts   → flight prices and city/airport lookup
   ├─ OpenWeather     → geocoding and 5-day forecasts (only weather provider)
   ├─ Frankfurter     → currency exchange rates
   ├─ Duffel          → stays/cars search (backend only; see §5)
   └─ SMTP or Resend  → verification and password-reset e-mail
```

- The app never calls a third-party provider directly. Every provider key
  lives on the backend only.
- The backend builds its database URI from `DB_*` parts
  (`backend/config/settings.py`); there is no `DATABASE_URL`.

## 2. Authentication

**Tokens** (`backend/routes/auth.py`, `backend/config/settings.py`):

| | Lifetime | Notes |
|---|---|---|
| Access token (JWT) | `JWT_ACCESS_TOKEN_MINUTES`, default 15 | Sent as `Authorization: Bearer …` |
| Refresh token | `REFRESH_TOKEN_DAYS`, default 30 | Rotated on every use; replaying an old one revokes its whole family |

**Endpoints** (prefix `/api/auth`): `register`, `login`, `social`, `google`,
`refresh`, `logout`, `forgot-password`, `forgot-password/verify`,
`reset-password`, `me` (GET/PATCH), `account` (DELETE), `verify-email`,
`verify-email/resend`.

**Email verification gate.** Every request to the `trips`, `expenses`,
`travel` and `weather` blueprints is checked against the database: an
unverified account gets **403** with `"error": "email_unverified"`
(`backend/app.py`, `require_verified_email`). The app routes such a response
to the verification screen.

**Client side** (`frontend/lib`):
- `core/auth/token_store.dart` keeps both tokens in platform secure storage
  (`flutter_secure_storage`). Where that is unavailable they stay in memory
  only; there is no plaintext fallback.
- `core/network/api_client.dart` adds the auth header to every call
  (`AuthService.getAuthHeaders()` renews an access token that is about to
  expire first). On a **401** it refreshes **once**:
  - GET/HEAD-style idempotent requests are replayed with the new token;
  - POST/PATCH/DELETE are **not** replayed; the caller gets the 401 and shows
    a retryable message, so a write is never sent twice;
  - a rejected refresh clears the session (`AuthGuard.handleUnauthorized`)
    and sends the user to Login.
- `POST /api/auth/refresh` has a 15 s client timeout; the logout revoke call
  has 5 s and never blocks sign-out.
- Logout, forced logout and account deletion all call
  `TripService.clearOfflineCache()`, which also invalidates in-flight trip
  reads and cancels pending local trip reminders (see §8).

**Guest access.** Planner, My Trips, Profile, Itinerary, Flights
(`/travel/flights`, the Flights tab) and `/check-flights` require sign-in
(`core/auth/login_gate.dart`, `core/auth/signed_in_gate.dart`). A guest who
signs in is returned to the same route with its arguments.

## 3. Trips, editing, expenses, weather

All endpoints below require a valid JWT and a verified email.

| Area | Method + path | Frontend caller |
|---|---|---|
| Generate trip (AI) | `POST /api/trips/generate` | `TripService.generateTrip` |
| List trips | `GET /api/trips` | `TripService.getTrips` |
| One trip | `GET /api/trips/<id>` | `TripService.getTrip` |
| Edit trip | `PATCH /api/trips/<id>` | `TripService.updateTrip` |
| Regenerate itinerary (AI) | `POST /api/trips/<id>/regenerate` | `TripService.regenerateItinerary` |
| Swap one activity (AI) | `POST /api/trips/<id>/swap-activity` | `TripService.swapActivity` |
| Delete trip | `DELETE /api/trips/<id>` | `TripService.deleteTrip` |
| Expenses | `GET`/`POST /api/trips/<id>/expenses`, `GET`/`PATCH`/`DELETE /api/expenses/<id>` | `ExpenseService` |
| Weather | `GET /api/trips/<id>/weather` | `WeatherService.fetchWeather` |
| Exchange rates | `GET /api/rates/base/<currency>`, `GET /api/rates/bridge` | `RatesService` (uses `base/USD`) |

**Editing.** `PATCH` with **changed dates rebuilds the itinerary with the AI**
(`dates_changed` in `routes/trips.py`); other edits do not call the AI. The
app treats a date edit as an AI operation (consent, 60 s timeout, AI
loading copy).

**Trip list synchronization** (`services/trip_service.dart`):
- `tripsRevision` is bumped after every *confirmed* generate, update,
  regenerate, swap or delete; `tripsResync` after a write whose outcome is
  unknown (timeout, network failure, 502/504). Home and My Trips listen and
  reload quietly. Nothing is retried automatically.
- Concurrent `getTrips()` calls share one request within the same change
  window and the same session.
- The last trip list and each trip are cached in `SharedPreferences` for
  offline viewing; the cache is used only when the backend cannot be reached,
  and is cleared on logout.

**Weather.**
- Provider: OpenWeather only, free plan, called only by the backend with
  `OPENWEATHER_API_KEY` (`services/openweather_service.py`). Endpoints:
  Geocoding `/geo/1.0/direct`, 5-day / 3-hour forecast `/data/2.5/forecast`
  (`units=metric`), and current weather `/data/2.5/weather` (implemented, not
  called by any screen). One Call 3.0 is not used.
- Geocoding: up to 5 results. A country qualifier ("Paris, France",
  "Roma, Italia", "Munich, Allemagne", "Bora Bora, Polynésie française") is
  sent as an ISO code. Country and territory names are recognised in English,
  French, German, Spanish, Italian and Portuguese, ignoring case and accents
  (`services/country_codes.py`, `services/country_names_i18n.py`). A state
  qualifier narrows the results. When the matches are distinct places more
  than 50 km apart, the answer is `reason: ambiguous_destination` and the
  app asks for the country; no city is guessed.
- A destination that is only a country or territory ("Japan", "Allemagne")
  answers `reason: country_only_destination`, and the app asks for a city.
  No OpenWeather request is made, and no country or capital coordinates are
  substituted. City-states named like their country (Singapore, Monaco,
  Vatican City, San Marino, Luxembourg, Djibouti, Hong Kong, Macau,
  Gibraltar) are geocoded as cities.
- Forecast: the 3-hour slots are grouped into days in the destination's
  local time (`city.timezone`). Each day reports max/min temperature, the
  most severe condition as `icon`, max `pop` as a percentage and max wind in
  km/h. A trailing day with fewer than 4 slots is dropped.
- Window: about 5 days ahead. A trip that starts later than today + 5
  answers `reason: forecast_not_yet_available` without any OpenWeather
  request. A longer trip gets the forecast days plus `dates.unavailableFrom`
  / `unavailableTo`, and the app labels those days "Forecast not available
  yet". No weather is ever invented. Itinerary generation receives only the
  forecast days, and the prompt makes no weather assumption for the others.
- Caches. In memory, per worker: geocoding 30 days per normalized
  destination (not-found / ambiguous: 24 h); forecast 60 min per 0.01°
  cell, shared by every trip and screen; current weather 10 min; failures
  60 s. A per-key lock lets one request fetch while identical concurrent
  requests wait for it. Persistent: the `weather_cache` table (per trip, 60
  min, matched against destination and dates). Its stored coordinates spare
  a restarted worker the geocoding call. The row is deleted when the trip's
  destination or dates change.
- Failures (missing key, timeout, HTTP error, malformed body): a forecast at
  most 24 h old is served with `stale: true` when one exists; otherwise
  `reason: forecast_unavailable`. The key is never returned or logged.
- Other reasons: `no_destination`, `missing_dates`, `trip_ended`,
  `geocoding_failed`.
- Privacy: the policy (Section 3) states that the trip destination and its
  coordinates are sent to OpenWeather, without name, email or account
  details.
- Frontend (`services/weather_service.dart`): in-memory cache per trip,
  30 minutes, with concurrent calls sharing one request; 25 s timeout. A
  confirmed change of a trip's destination or dates drops that trip's cached
  forecast; an older in-flight answer is never cached afterwards. When a
  refresh fails (timeout, network, 5xx, or `forecast_unavailable`), the last
  forecast up to 24 h old is shown with `stale: true`. Home hero and Trip
  Weather share this cache.
- Condition labels are translated on the client from the backend's `icon`
  code (`core/l10n/weather_strings.dart`); unknown codes show the backend's
  `label`.

**Exchange rates.** The backend fetches Frankfurter (`/latest`, 8 s timeout)
and caches the result for 6 hours; the app caches `GET /api/rates/base/USD`
for 6 hours. When rates are missing, flight prices are shown in their
original currency rather than converted.

## 4. AI integration

- **Provider:** Groq (`backend/services/itinerary_service.py`, `groq` SDK,
  `max_retries=0`). Models in priority order: `openai/gpt-oss-120b`, then
  `openai/gpt-oss-20b` as fallback. Reasoning effort `low`. Responses must
  match a strict JSON schema and are validated server-side.
- **Responsibilities:** generate a full itinerary (generate, regenerate, date
  edits) and replace one activity (swap). There is no other AI use.
- **Time budgets (backend):** `GENERATION_BUDGET_SECONDS = 50` (includes the
  weather lookup), `SWAP_BUDGET_SECONDS = 25` for the AI call. At most three
  attempts per generation (primary model twice, then the fallback).
- **Data sent to Groq:** destination, start/end dates, number of travelers,
  budget, travel style, interests, language, and the weather forecast when
  available; for a swap also the day's planned activities and existing
  activity titles. User-typed values are marked in the prompt as data, not
  instructions.
- **Consent** (client side): before any of generate, regenerate, swap or a
  date edit, `ensureAiConsent()` (`screens/planner/planner_screen.dart`)
  shows the disclosure `planner.aiDisclosureBody`, which names Groq, lists
  the data above and says it may be processed in the United States.
  Acceptance is stored locally under `ai_consent_v2`; declining sends
  nothing. The backend does **not** check consent.
- **Limits and errors:** AI endpoints have their own rate limits and a
  platform-wide AI budget (`RATE_LIMIT_AI_*`). A busy provider is returned as
  503 `ai_busy`. The app gives AI calls a **60 s** client timeout
  (`TripService.aiRequestTimeout`) and shows localized messages
  (`core/network/ai_error.dart`); a timeout does not claim the server
  failed, and only generate skips saving once its backend deadline has
  passed.

## 5. Flight integration

- **Provider:** Travelpayouts (despite the frontend class name
  `DuffelService`). Backend: `services/travelpayouts_service.py`.
- **Flow:** the app sends `POST /api/travel/flights/search` with `origin`,
  `destination`, `departDate` (plus `passengers`, `cabinClass`). The backend
  resolves city names to IATA codes with the Travelpayouts autocomplete
  endpoint (a 2–3 letter input is used as a code as-is), queries
  `v2/prices/latest` (one-way, sorted by price, up to 15 results), and adapts
  the results to `{flights: [...]}`.
- **Available data:** airline code, price + currency, departure date, origin
  and destination airport codes, number of stops. **Not available:** arrival
  time, duration, flight number, airline names/logos, layover details, a
  verified booking link. The UI degrades for every missing field.
- **Known limitations:**
  - `returnDate`, `passengers` and `cabinClass` are validated but not used;
    the app hides those controls and never sends a return date.
  - Prices are cached fares, not live availability. The provider docs do not
    say whether a price is per adult.
  - A missing stop count from the provider becomes `0` in the backend
    adapter, so "Direct" can be wrong.
  - The resolver needs the name to match (or contain) the typed term; the
    app therefore prefills only the city part of an itinerary destination.
  - Trips store no origin; the user always types it.
  - `POST /api/travel/flights/prices` backs `/check-flights`, a route the app
    does not link to.
- **Timeouts and errors:** each Travelpayouts call has a 20 s backend
  timeout; the app stops waiting after **30 s**
  (`DuffelService.flightSearchTimeout`) without retrying. Failures are
  classified in `core/network/flight_error.dart` and shown only as localized
  messages; earlier results stay visible after a failed search.
- **Stays and cars:** `POST /api/travel/stays/search` and
  `/api/travel/cars/search` use Duffel (`DUFFEL_API_TOKEN`, fail closed when
  unset). Their Flutter screens exist but are not linked from the app.

## 6. Configuration

Never commit real values. `backend/.env.example` and
`backend/.env.local.example` list the backend names; set production values in
Render's Environment tab only.

### Backend (Render environment, server-only)

| Group | Variables |
|---|---|
| Database | `DB_USER`, `DB_PASSWORD`, `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_SSLMODE`; migrations: `DB_MIGRATION_USER`, `DB_MIGRATION_PASSWORD` |
| Auth | `JWT_SECRET_KEY`, `JWT_ACCESS_TOKEN_MINUTES`, `REFRESH_TOKEN_DAYS`, `GOOGLE_CLIENT_ID_WEB`, `GOOGLE_CLIENT_ID_ANDROID`, `GOOGLE_CLIENT_ID_IOS`, `APPLE_CLIENT_ID` |
| CORS / proxy | `CORS_ORIGINS`, `TRUSTED_PROXY_HOPS` |
| AI | `GROQ_API_KEY` (required: the itinerary service refuses to start without it) |
| Travel | `TRAVELPAYOUTS_API_KEY` (also accepted: `TRAVELPAYOUTS_API_TOKEN`, `TRAVELPAYOUTS_TOKEN`, `TRAVELPAYOUTS_KEY`), `DUFFEL_API_TOKEN` |
| Weather | `OPENWEATHER_API_KEY` (optional: unset means weather shows as unavailable; itineraries still generate) |
| E-mail | SMTP: `MAIL_HOST`, `MAIL_PORT`, `MAIL_USER`, `MAIL_PASSWORD`, `MAIL_FROM`, `MAIL_FROM_NAME`, `MAIL_USE_TLS`, `MAIL_USE_SSL`; or Resend: `RESEND_API_KEY`, `RESEND_FROM_EMAIL`, `RESEND_FROM_NAME` |
| Rate limits | `RATE_LIMIT_ENABLED`, `RATE_LIMIT_FAILURE_MODE`, `REDIS_URL`, `REDIS_RETRY_SECONDS`, `RATE_LIMIT_*_LIMIT` / `_WINDOW` |
| Bot protection | `TURNSTILE_SITE_KEY`, `TURNSTILE_SECRET_KEY`, `TURNSTILE_ALLOWED_HOSTNAMES`, `TURNSTILE_ENABLED`, `TURNSTILE_TIMEOUT_SECONDS` |
| Admin | `MFA_ENCRYPTION_KEY`, `ADMIN_SESSION_IDLE_MINUTES`, `ADMIN_SESSION_MAX_HOURS`, `ADMIN_API_TOKEN`, `ADMIN_LEGACY_TOKEN_ENABLED` |
| Runtime | `TRIPORA_ENV`, `LOG_LEVEL`, `FLASK_DEBUG`, `REQUEST_LOGGING_ENABLED` |

Free external services used without a key: Frankfurter and the
Travelpayouts autocomplete endpoint.

**Local development safety.** `backend/.env` may contain production
credentials. Run locally with `TRIPORA_LOCAL_ONLY=1`: `.env` is then never
loaded (configuration comes from the process environment plus
`TRIPORA_ENV_FILE`, default `backend/.env.local`), `DB_HOST` must be a
loopback host, and e-mail is only simulated (`backend/config/local_safety.py`).

### Frontend (build-time `--dart-define`, public values only)

The Flutter app has no secrets. Values are compiled in, so changing one needs
a rebuild.

| Name | Default in code | Notes |
|---|---|---|
| `API_BASE_URL` | `http://127.0.0.1:5000` | Vercel's build command sets it (falls back to the production API URL) |
| `GOOGLE_WEB_CLIENT_ID`, `GOOGLE_IOS_CLIENT_ID` | empty | Public OAuth client ids |
| `APPLE_CLIENT_ID`, `APPLE_REDIRECT_URI` | placeholder values | Sign in with Apple |
| `HOTEL_FEATURE_ENABLED` | `false` | Feature flag |

The backend's `CORS_ORIGINS` must include the web app's origin.

## 7. Deployment responsibilities

| | Frontend | Backend |
|---|---|---|
| Host | Vercel (static Flutter web build, `frontend/vercel.json`) | Render web service (`gunicorn … wsgi:app`, `Procfile`) |
| Build | Vercel clones Flutter stable and runs `flutter build web --release --dart-define=…` | `pip install -r requirements.txt` |
| Config | Vercel build environment variables (`API_BASE_URL`) | Render environment (§6) |
| Database | — | Neon; migrations with `flask db upgrade`, never at boot |
| Security headers | CSP in `vercel.json` (report-only, reports to `/api/csp-report`) | — |

Health check: `GET /api/health`. Full procedures: [`DEPLOYMENT.md`](DEPLOYMENT.md).

## 8. Error handling, timeouts and limitations

**Client timeouts**

| Call | Timeout | On timeout |
|---|---|---|
| AI (generate, regenerate, swap, date edit) | 60 s | localized "taking longer" message; lists re-read once |
| Flight search / flight prices | 30 s | localized timeout message; manual Retry |
| Weather | 25 s | weather error state |
| Token refresh | 15 s | treated as transient; the session is kept |
| Logout revoke | 5 s | sign-out continues locally |
| Trip list/details, expenses, rates | none | — |

**Error presentation.** Screens show localized messages from the central
classifiers (`core/network/ai_error.dart`, `core/network/flight_error.dart`),
never backend text, HTML pages or URLs. Some non-AI service messages are
still English only: the weather error detail, the trip-details load error and
the expense service's own messages.

**Session isolation.** On logout, forced logout or account deletion,
`TripService` advances a session counter before anything else, so an answer
to a request from the previous session is discarded: it is not returned,
cached, or used to schedule reminders. All pending local trip reminders are
cancelled (this assumes trip reminders are the app's only local
notifications). Notifications are a no-op on web.

**Other limitations**
- Render's free instance can cold-start; the weather timeout was chosen with
  that in mind.
- Without `REDIS_URL`, rate limits are per worker.
- With Resend's testing sender, verification and reset e-mails reach only the
  Resend account owner (see `DEPLOYMENT.md`).
- POST/PATCH/DELETE are never replayed after a token refresh; the user
  repeats the action.
