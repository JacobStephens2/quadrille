# Quadrille

> The workout sheet that times your rest.

[Explore Quadrille](https://quadrille.app/about/) · [Open the web app](https://quadrille.app/) · [Get the Android APK](https://github.com/JacobStephens2/quadrille/releases/latest)

Quadrille is a local-first, cross-platform weightlifting tracker built in Flutter/Dart.
It digitizes the paper "quadrille grid" workflow: reusable Push/Pull/Legs templates,
ordered exercises (with superset groups), per-exercise rest intervals, and a
spreadsheet-style grid for logging weight × reps per set — with an integrated,
reliable rest timer that buzzes your wrist when it's time for the next set.

## Targets

| Platform | Status | How |
| --- | --- | --- |
| Web | live at [quadrille.app](https://quadrille.app) | Flutter web |
| Android | signed APKs on [GitHub Releases](https://github.com/JacobStephens2/quadrille/releases) | Flutter |
| iOS | invite-only TestFlight beta | Flutter |
| watchOS | [companion included in the iOS beta](docs/watchos-setup.md) | native SwiftUI via WatchConnectivity |

## Coach

All on the device, with no signal needed:

- **Next set.** Each set opens with a suggested weight and reps, a short reason, and
  up to two one-tap alternatives. Nothing is logged until you log it.
- **Fit to your time.** Say how long you have and see today's plan before starting: what
  moved up because you missed it, what is shortened or paired, and what is left out.
- **Fit what's left.** Running late? Say how much longer you have during the workout, see
  what stays, and undo it if you change your mind. Sets you have done are never touched.
- **Busy equipment.** Swap an exercise for this workout only, or do it after the next one.
- **Log sharing.** Optional and off by default: share your workout log to help measure and
  improve these suggestions, see exactly what is sent, and stop and delete it at any time.

## Connect an agent

Install the [Quadrille skill](skills/quadrille/SKILL.md) with the
[Skills CLI](https://skills.sh/docs/cli) and select your agent.

```sh
npx skills add JacobStephens2/quadrille --skill quadrille
```

For manual installation, [download the skill ZIP](https://github.com/JacobStephens2/quadrille/releases/download/quadrille-skill-1.0.0/quadrille.zip)
and extract the `quadrille` folder into your agent's skills directory.
The included helper uses Python 3 with no extra packages.

1. Open [Quadrille](https://quadrille.app) with a verified account and go to
   **Settings → API tokens**. Create a named token for your agent. Start
   with **Read only** for questions. Revoke access from the same screen.
2. Save the one-time secret in your agent's secret store as
   `QUADRILLE_API_TOKEN`. Keep the token out of prompts and project files.
3. Try “Use Quadrille to show my last workout and tell me which set is next.”
   To let the agent log sets, issue a token with **Edit workouts** access.

Agents that use HTTP directly can read the [agent guide](server/AGENT_GUIDE.md)
and [OpenAPI schema](https://quadrille.app/api/workouts/v1/openapi.json).

Agents see synced workouts, including notes. Turn on **Auto-sync** to upload
while logging and on completion, and receive agent edits while the app is
open. Offline changes stay on the device until sync succeeds. Review any
conflicts in Settings. After restoring a backup, choose **Merge with account**
to resume sync. See the [coverage checklist](docs/api-coverage.md) and
[server rollout instructions](server/README.md#workout-api-rollout).

## Architecture at a glance

- **Local-first, offline-always.** Drift (SQLite) is the source of truth across all
  platforms. The cloud is a sync target, not a dependency: optional accounts sync
  through a self-hosted FastAPI service (see [`server/`](server/README.md)).
- **MVVM + repository pattern.** View → ViewModel → Repository → Service, dependencies
  pointing inward.
- **Riverpod** for state + dependency injection, **go_router** for navigation.
- **Wall-clock rest timers.** Store an absolute `endsAt` timestamp; compute remaining
  time from `now`. Survives backgrounding, screen-off, and process death. An OS-level
  local notification scheduled at `endsAt` is the reliable "rest done" buzz.
- **Native edges only where the OS demands it:** exact-alarm notification scheduling and
  the watchOS surface. Flutter owns ~95% of the app.

See [`docs/quadrille-architecture.md`](docs/quadrille-architecture.md) for the full plan.

## Project layout (feature-first)

```
lib/
├── core/        # database, timer, notifications, theme, router, DI — depends on no feature
├── features/    # templates, session, timer, history, exercises, settings
│   └── <feature>/{domain,data,presentation}/
└── shared/      # reusable widgets (grid cell, set row, countdown ring)
```

## Build phases

- **v1 — Local single-device daily driver:** Drift schema → Templates → Session logging
  grid → Rest timer (ring + scheduled notification) → read-only History.
- **v2 — Multi-device:** optional accounts (email + password) with per-user row-merge
  sync via the FastAPI service in `server/`; Web Push rest alerts.
- **v3 — Wrist:** SwiftUI watchOS target + WatchConnectivity bridge.

## Development

Flutter SDK (stable). Codegen via `build_runner` for Drift and freezed.

```sh
flutter pub get
dart run build_runner build --delete-conflicting-outputs
./tool/fetch_web_db_assets.sh   # one-time: sqlite3.wasm + drift_worker.js (web only)
flutter run            # device/simulator/emulator
flutter run -d chrome  # web
```

### Web deployment

The web build is served at **https://quadrille.app** from this server. The
Apache vhost points its DocumentRoot at `build/web` and sets
`Cross-Origin-Opener-Policy`/`Cross-Origin-Embedder-Policy` so Drift's web
backend can use durable OPFS-backed SQLite. To rebuild and publish:

```sh
./tool/deploy_web.sh
```

The same build publishes the [product page and interactive demo](docs/marketing.md)
from `web/about/` at [quadrille.app/about/](https://quadrille.app/about/).

### Android releases

Start from a clean checkout, fetch and sync master, then bump `version:` in
`pubspec.yaml` (both the version and build number). For example, to release
`1.3.0+5`:

```sh
git fetch origin master
git switch master
git merge --ff-only origin/master
# Set version: 1.3.0+5 in pubspec.yaml, then:
git add pubspec.yaml
git commit -m "Bump version to 1.3.0+5"
git push origin master
git tag v1.3.0
git push origin v1.3.0
```

The release workflow fetches master again and requires the tagged commit to
contain every commit on current `origin/master`. Tags at master or descendants
of master pass; stale or divergent tags fail with `Tag is not based on current
master` before the signing keystore is decoded, so no APK or release is published.
If master advances before the check, fetch and sync again before tagging the
updated commit. The check needs full Git history, which the workflow fetches at
checkout. Manual workflow dry-runs retain their commit-SHA artifact names and
skip this tag guard.

This protection applies to commits containing the updated workflow. GitHub runs
the workflow from the tagged commit, so tags pointing to older commits that
predate the guard still use their historical, unguarded release workflow.

Successful tags publish the signed APK and its SHA-256 checksum on GitHub
Releases. Run the release guard regression tests locally with:

```sh
python3 test/release_guard_test.py
```

## License

The [skill permission](skills/quadrille/LICENSE) covers installation and use
with your agents. The rest of the repository is source-available for
reference only under the [repository license](LICENSE).
