#!/usr/bin/env bash
# Builds the Flutter web release and serves it at https://quadrille.app.
#
# The Apache vhost (quadrille.app-le-ssl.conf) points its DocumentRoot directly
# at build/web, so the release build is served in place. The vhost
# sets COOP/COEP so Drift's web backend gets durable OPFS storage.
set -euo pipefail

cd "$(dirname "$0")/.."

# Web DB binaries are gitignored; ensure they're present before building.
if [[ ! -f web/sqlite3.wasm || ! -f web/drift_worker.js ]]; then
  ./tool/fetch_web_db_assets.sh
fi

# Generated Drift code is gitignored; refresh it for the current schema.
dart run build_runner build --delete-conflicting-outputs

flutter build web --release

# Incremental Flutter builds can emit about/index.html without its static assets.
mkdir -p build/web/about
cp -R web/about/. build/web/about/

echo "Built build/web — live at https://quadrille.app"
