# Threat model

This states what Quadrille protects, who can reach it, and which risks are accepted, so a security review rates findings against a stated scope instead of assuming the worst. Read it before rating a finding.

## What this protects

- **Workout data on each device.** The app is local-first: templates, sessions, sets and settings live in a Drift SQLite database on the device (`lib/core/database/`), in OPFS or IndexedDB on web. Nothing leaves the device unless the user signs in and syncs, or signs in and chooses to share their log.
- **The production site at `https://quadrille.app`.** Apache on stephens.page serves the Flutter web build from `build/web` (`tool/deploy_web.sh`) and proxies `/api/` to the FastAPI service in `server/sync_app.py` on `127.0.0.1:3475`, run by `quadrille-sync.service` (`server/README.md`).
- **Account data in the `quadrille_sync` Postgres database** (`server/db.py`, `server/sync_app.py`): emails, Argon2id password hashes and SHA-256 hashes of session tokens (`server/security.py`), API token hashes and metadata, saved write replies for retries, each account's synced workout rows and tombstones, the workout logs people have chosen to share (`server/shared_logs.py`), Web Push subscriptions, and rate-limit events keyed by IP and email.
- **Server secrets** in the gitignored `server/.env`: `QUADRILLE_SYNC_DB`, `QUADRILLE_SYNC_TOKEN`, `SMTP_USER`, `SMTP_PASS` (a Resend key shared with other stephens.page apps), `VAPID_PRIVATE_PEM`.
- **The deploy path.** `.github/workflows/deploy.yml` runs on every push to `master` and SSHes to `jacob@stephens.page` with the `DEPLOY_KEY` secret, pinned to the host key in the workflow, and asks the host to deploy that commit SHA.
- **The Android release.** `.github/workflows/release.yml` runs on a `v*` tag, rejects any tag that is not a dotted version or not based on current `master`, signs the APK with `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD` and `ANDROID_KEY_ALIAS`, checks the signer against `ANDROID_UPLOAD_CERT_SHA256` (`tool/verify_upload_signer.sh`), and publishes it as a GitHub release.

## Who can supply input, and how far each is trusted

| Principal | Trust | Reaches the code through |
|---|---|---|
| Jacob Stephens (sole maintainer) | Full. The only account with write access, the only release approver and the only deployer. | Commits, tags, workflow dispatch, repository settings |
| thirdshift agents running as Jacob's account | Full, the same as the maintainer (unattended Harness sessions are trusted by design). | Pull requests reviewed by CI and the Security review |
| Anonymous visitors | Untrusted | `/auth/register`, `/auth/login`, `/auth/email/verify`, `/auth/password/forgot`, `/auth/password/reset` (`server/auth.py`); `/v1/health`, `/v1/version` (`server/sync_app.py`) |
| Signed-in users | Untrusted toward every other account | `/auth/*` session routes, `/sync`, `/account/export`, `DELETE /account` (`server/sync_user.py`), `/research/log` (`server/shared_logs.py`), `/push/*` (`server/push.py`), with the session cookie or a Bearer token |
| Agents authorized by a verified owner | Limited to one account's synced workout data and the selected token permissions | Bearer API token on `/workouts/v1/*` (`server/workout_store.py`) |
| Backup files a user imports | Untrusted data, affecting only that device | `importJson` in `lib/features/backup/data/backup_service.dart` |
| Upstream GitHub-owned actions (`actions/*`, `github/*`) and the pub.dev and PyPI registries | Trusted platform. A compromise of these is out of scope except as defence in depth. | CI and release workflows |
| Third-party actions and dependencies | Partly trusted. Pinning and lockfile integrity are expected. | CI, release workflows, `pubspec.lock` |

## Boundaries this project enforces

- **Authentication.** `current_user` (`server/auth.py`) resolves an opaque session token from the `Authorization: Bearer` header (mobile, kept in `flutter_secure_storage`) or the httpOnly, `Secure`, `SameSite=Lax` session cookie (web), and rejects revoked, expired and disabled sessions. Sessions have a 30-day idle and 180-day absolute expiry.
- **Delegated access.** A verified owner session and matching account header are required to manage named tokens. Cookie writes also require the configured origin. Only creation returns the random `quad_` secret. The service stores its SHA-256 hash. Workout routes check expiry, revocation, account status and the required access level for each operation, including retries. Only the guide and workout schema are public. Session credentials and API tokens have separate lookups. API tokens have no account, raw sync or push privileges.
- **Write retries.** Saved replies can contain workout details. They are keyed by token and request UUID and require matching inputs. Revoking a token removes its replies. Password reset, sign-out everywhere and account deletion remove all delegated access and replies for the owner. Creating a token clears expired tokens' cached replies for that owner.
- **Account isolation.** Every `/sync`, `/account`, `/research` and `/push` query is scoped to the authenticated user id. The optional `X-Quadrille-Expected-Account` header makes `/sync`, `/research/log` and `POST /push/schedule` return 409 if the session's account differs from the one the client captured.
- **Cross-site writes.** `current_user_mutating` requires a matching `Origin` or `Referer` for cookie-authenticated `PUT /sync`, `PUT` and `DELETE /research/log`, and `DELETE /account`. The API is same-origin and sends no CORS headers.
- **Consent to share.** A row in `shared_workout_logs` is created only by a request carrying the user's agreement. A later refresh can only update an existing row, so one still in flight cannot undo a stop. The API refuses fields outside the agreed list, and collects nothing until the owner sets `QUADRILLE_LOG_SHARING=on`. `server/score_shared_logs.py` prints totals only.
- **Verified email.** Cloud sync refuses accounts without a verified email (`server/sync_user.py`).
- **Abuse limits.** `_rate_limit` in `server/auth.py` caps register at 10 an hour per IP, login at 10 per 15 minutes and forgot-password at 5 an hour per IP and email, and resend-verification at 5 an hour per user.
- **Outbound push.** `server/push_endpoint.py` stores or sends to a subscription endpoint only over https to a known browser push-service host, with no address literal, and bounds each push to 10 seconds.
- **Release.** `release.yml` pins third-party actions to commit SHAs and validates the tag before the keystore is written.

## Accepted risks (rate low or informational)

- **Single-maintainer release path.** A finding that requires a second account with write access who is not the release approver has no crossed boundary while Jacob is the only writer. Rate it low and note that it becomes relevant if a collaborator is added.
- **Upstream platform compromise.** A finding whose only path is a compromised or re-pointed GitHub-owned action tag, or a compromised pub or pip client release, is defence in depth. Rate it low. Third-party actions pinned by mutable tag remain worth fixing at low.
- **Open registration.** Anyone can create an account. Account creation alone is a feature, not a finding.
- **Legacy shared-token routes.** `/v1/state` and `/v1/push/*` in `server/sync_app.py` serve Jacob's pre-accounts sync and accept only `QUADRILLE_SYNC_TOKEN`, which only Jacob holds. A finding that needs the token's value is out of scope; a path that leaks it is not.
- **Shared workout data.** Even a read-only token exposes synced history and notes to the holder until expiry or revocation. An agent can retain data it has already read. Ordinary sign-out leaves these tokens active.
- **Device-local data.** Workout data, settings and backups on a device are readable by anyone with that unlocked device or browser profile. Importing a backup replaces that device's local data by design.

## Out of scope

- Vendored and third-party code, including the fetched `web/sqlite3.wasm` and `web/drift_worker.js`.
- Denial of service by volume against shared hosting.
- Attacks that need access to Jacob's own devices or GitHub account.
- The host's Apache, TLS and systemd configuration, and the host-side deploy command, which live outside this repo.
