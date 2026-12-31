# Quadrille account + sync service

A FastAPI service backing **accounts + per-user cloud sync**, mounted behind
Apache at `https://quadrille.app/api/` (same-origin as the web app — no CORS).

Modules: `db.py` (pool + schema), `security.py` (Argon2id + opaque tokens),
`mailer.py` (SMTP, provider-agnostic), `auth.py` (auth router), `sync_user.py`
(per-user sync + account), `shared_logs.py` (opt-in log sharing), `sync_app.py` (entrypoint; also keeps the legacy
`/v1/*` shared-token sync + push during transition).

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
No database migration is required.

Account sync captures one verified account, matching Local profile, credential,
database, and generation before waiting. Commands run in invocation order
within that generation; sign-in's pull-merge-push is one command. Auth
transitions, profile/database replacement, and disposal invalidate old work.
A replacement generation can proceed independently of an old stalled request.
Already-started local transactions may finish on their original database;
obsolete responses cannot authorize a following merge, upload, or status write.

In Settings, sign in and verify your email to enable Account sync. **Upload**
pushes this Local profile's workout rows; **Download** merges newer cloud rows
and tombstones, preserving unsynced local edits. Manual actions ignore
Auto-sync. Launch pull and workout-finish push respect Auto-sync; verified
sign-in reconciles even when it is off, including upload to an empty cloud.
Automatic actions are best effort. Superseded manual actions show no success,
empty-cloud, or stale error message. Full backup/restore remains a separate
local operation that includes device settings.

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

The harness suppresses the import-time connection pool, supplies authenticated
test users, and substitutes a cursor. It needs no live database or credentials.

The Web Push subscription ownership rule lives in the `PUT /push/subscription`
upsert, and removal of one browser lives in `DELETE /push/subscription`, so
`test_push_subscription_owner.py` runs those routes against a
throwaway Postgres cluster instead of a substituted cursor, and so does
`test_shared_logs.py`. Each starts one in a
temporary directory, listening on a socket only, from `initdb` and `pg_ctl` on
`PATH` or under `/usr/lib/postgresql/*/bin` (Debian and Ubuntu), and skips
when neither is installed.
