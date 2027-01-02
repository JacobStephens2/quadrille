# Quadrille account, sync and workout service

A FastAPI service backing **accounts, per-user sync and the workout API**, mounted behind
Apache at `https://quadrille.app/api/` (same-origin as the web app — no CORS).

Modules: `db.py` (pool + schema), `security.py` (Argon2id + opaque tokens),
`mailer.py` (SMTP, provider-agnostic), `auth.py` (auth router), `sync_user.py`
(per-user sync + account), `shared_logs.py` (opt-in log sharing), `sync_app.py` (entrypoint; also keeps the legacy
`/v1/*` shared-token sync + push during transition).

## Workout API rollout

Deploy the **server first**, including `AGENT_GUIDE.md` alongside the Python
modules. Use Python 3.11+ with FastAPI, Pydantic 2 with email support,
uvicorn, psycopg2, argon2-cffi, requests and pywebpush. On startup
`db.init_db()` adds `api_tokens` and `workout_requests` to the existing
Postgres schema. No rewriting of existing workout snapshots is required.
Before releasing the app, check both public documentation routes through
the deployed Apache prefix.

- `GET /api/workouts/v1/guide` serves the [agent guide](AGENT_GUIDE.md).
- `GET /api/workouts/v1/openapi.json` describes only the workout operations.
- `/api/workouts/v1/*` workout operations require an API token as a Bearer
  credential. Writes use `X-Quadrille-Revision` and a UUID `Idempotency-Key`.
  The server checks access, compares revisions and saves the result in the
  same transaction as the edit. An identical retry with a live token gets
  the saved reply, even if the account revision has since advanced.
- The owner's app uses `GET` and `POST /api/account/api-tokens` and
  `DELETE /api/account/api-tokens/{id}` with a verified account session
  and the required `X-Quadrille-Expected-Account` header. Only creation
  returns the secret. Ordinary sign-out preserves delegated access.
  Signing out everywhere or resetting the password revokes all tokens.

All paths below omit the external `/api` prefix.

## Auth model

- Email + password (Argon2id). Opaque server-side sessions stored hashed;
  web gets an httpOnly `__Host-quadrille_session` cookie, mobile a Bearer
  token. Sliding 30-day idle + 180-day absolute expiry; revocation on
  logout/logout-all/password-reset. Cookie mutations require a matching
  `Origin` (CSRF). Cloud sync requires a verified email.
- Endpoints: `/auth/{register,login,logout,logout-all,me,sessions,
  email/verify,email/resend-verification,password/forgot,password/reset}`,
  `/sync` (GET/PUT, server-side row-merge LWW + tombstones), `/account/export`,
  `DELETE /account`, `/research/log` (GET/PUT/DELETE), `/v1/version`.

## Email (Resend)

Verification + reset email goes out over **Resend** via the provider-agnostic
SMTP mailer: `SMTP_HOST=smtp.resend.com`, `SMTP_USER=resend`,
`SMTP_PASS=<resend key>`, `SMTP_FROM_EMAIL=quadrille@stephens.page` (reuses the
stephens.page Resend key shared with other apps; stephens.page is a verified
sending domain). Switch providers by changing env only — no code change.

## TestFlight requests

The public [iOS beta form](https://quadrille.app/about/#testflight) posts
an email address to `/testflight/requests`. Each address gets one row in
`testflight_requests`, independent of accounts. The endpoint limits requests
to five per IP address per hour and returns the same confirmation for repeats.

Set `QUADRILLE_TESTFLIGHT_INBOX` in `server/.env` and restart the service
to receive a notification for each new address. The database keeps the list
even if SMTP is unavailable. To review requests privately, run this query
in the service database.

```sql
SELECT requested_at, email FROM testflight_requests ORDER BY requested_at;
```

Addresses are unverified. Review requests before inviting external testers
through App Store Connect. The form never adds anyone to an Apple team or
sends invitations. Remove addresses when no longer needed for the beta.

## Legacy (transition)

The earlier single-account, shared-token sync (`/v1/state`) and push
(`/v1/push/*`) still run. The web client's Web Push uses the per-account,
session-authenticated `/push/{key,subscription,schedule,cancel}` routes in
`push.py`. `DELETE /push/subscription` removes only the caller's row for
that endpoint.

## Endpoints

- `GET  /v1/health` → `{ok: true}`
- `GET  /v1/state`  (Bearer token) → `{exists, revision, updatedAt?, payload?}`
- `PUT  /v1/state`  (Bearer token, body `{payload: {...}}`) → `{revision, updatedAt}`

## Deployment (this VPS)

- **Postgres**: role `quadrille`, db `quadrille_sync` (cluster on the volume).
- **Env**: `server/.env` (gitignored) holds `QUADRILLE_SYNC_DB`,
  `QUADRILLE_SYNC_TOKEN`, `QUADRILLE_SYNC_PORT=3475`.
- **venv**: `/mnt/volume_nyc3_01/jacob/quadrille-sync-venv` (fastapi, uvicorn,
  psycopg2-binary) — on the volume to spare the root disk.
- **systemd**: `quadrille-sync.service` runs
  `uvicorn sync_app:app --host 127.0.0.1 --port 3475`.
  Manage with `sudo systemctl restart quadrille-sync`.
- **Apache**: `quadrille.app-le-ssl.conf` has
  `ProxyPass /api/ http://127.0.0.1:3475/`.

## Account sync contract and rollout

Updated clients send `X-Quadrille-Expected-Account: <account id>` on both
`GET /sync` and `PUT /sync`, alongside the captured mobile Bearer token or
the web session cookie. The header is a consistency assertion, not an
authentication credential. After existing authentication, verification, and
cookie-origin checks, both routes compare it with the authenticated account
and return HTTP 409 with `Account changed. Please try again.` on mismatch,
before opening workout sync persistence. Requests without the header retain
legacy behavior for installed older clients.

`POST /push/schedule` uses that same comparison. The web client sends the
account already in hand when the Rest schedule's ownership check passes.
After the session is authenticated, a mismatch returns the same HTTP 409
before a push is armed or its sequence is consumed. A missing header remains
a legacy client.

Deploy this server guard **before** releasing updated clients. A client cannot
retract a request already submitted, and a web cookie may change while a
request body is being prepared. The server guard ensures that a captured
account's payload cannot be applied to a different authenticated account.

Updated apps use `GET /sync?since=<revision>` to skip the full snapshot
when unchanged and send `basedOn` with `PUT /sync`. A stale upload gets
HTTP 409. The device then pulls, reconciles and retries unrelated edits.
Older apps can still sync without a revision. They retain timestamp-based
merging, so update all devices before relying on conflict detection.

Account sync captures one verified account, matching Local profile, credential,
database, and generation before waiting. Commands run in invocation order
within that generation; sign-in's pull-merge-push is one command. Auth
transitions, profile/database replacement, and disposal invalidate old work.
A replacement generation can proceed independently of an old stalled request.
Already-started local transactions may finish on their original database;
obsolete responses cannot authorize a following merge, upload, or status write.

The updated app creates a per-profile Drift checkpoint in schema v10.
After the first shared snapshot, the device compares each local and incoming
row against that snapshot. The owner can choose either version of a
conflicting row in Settings while other edits keep syncing. Initial merges
without a shared snapshot still rely on row timestamps.

Auto-sync defaults on for newly created account profiles. Existing choices
are preserved. The foreground app uploads two seconds after the latest edit,
checks the revision every 15 seconds, and tries to upload immediately on
Finish or a text-only log. Pending edits survive an offline restart.
Manual sync and verified sign-in reconciliation work even with Auto-sync off.
Restoring a backup pauses sync across restarts and sign-ins until the owner
chooses **Merge with account** in Settings.

## Log sharing

People can choose to share their workout log so the coach can be measured on
real Quadrille lifters. It is off until you add `QUADRILLE_LOG_SHARING=on` to
`server/.env` and restart the service. While it is off the app shows nothing
about it, and nothing is collected.

- One row per person in `shared_workout_logs`, created only by their explicit
  agreement. Stopping, or deleting the account, deletes the row. Any database
  backup you keep still holds it until that backup expires.
- The app sends weights, reps, rest, timing and starter-list exercise names.
  Their own exercises go as "Custom 1", "Custom 2". Notes, pain ratings,
  dates and names are never sent, and the server refuses unknown fields.
- The log is stored with the account, so it is personal data. Do not publish
  or pass it on; the consent covers measuring and improving the coach only.

Score the coach on the host, with Dart on `PATH`:

```sh
set -a; . server/.env; set +a
<venv>/bin/python server/score_shared_logs.py              # tuning group
<venv>/bin/python server/score_shared_logs.py --held-back  # once per new coach
```

It prints totals only, needs at least 5 people, and leaves no files behind.
Only workouts from before the coach count, because people tend to accept a set
it has filled in.

## Route tests

With the server dependencies and `httpx` installed in a test environment:

```sh
python -m unittest discover -s server -p 'test_*.py' -v
```

The tests suppress production connections. The workout API, push
ownership and log sharing tests use disposable socket-only PostgreSQL clusters. Install
`initdb` and `pg_ctl` on `PATH` or under `/usr/lib/postgresql/*/bin` to
run them. They skip when the binaries are missing.

To check a real server snapshot against the Flutter database, run from
the repository root after Flutter code generation, with PostgreSQL available.

```sh
export QUADRILLE_TEST_FIXTURE="$(mktemp)"
python -m unittest discover -s server -p 'test_workouts.py' &&
  flutter test test/features/sync/agent_sync_test.dart
rm -f "$QUADRILLE_TEST_FIXTURE"
unset QUADRILLE_TEST_FIXTURE
```
