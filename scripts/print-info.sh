#!/usr/bin/env bash
# Always-run summary — prints connection info for both Metabase instances and
# Forgejo. Deliberately separate from init-forgejo.sh / configure-metabase-sync.sh
# so it prints every time `make start` runs, including when those two scripts
# skip their work because the seed markers already exist.
set -euo pipefail
cd "$(dirname "$0")/.."
set -a
source .env
set +a

echo ""
echo "=== Workspaces Demo ==="
echo "Prod  (read-only):  http://localhost:${PROD_METABASE_PORT}"
echo "Dev   (read-write): http://localhost:${DEV_METABASE_PORT}"
echo "Metabase login (both instances): ${MB_ADMIN_EMAIL} / ${MB_ADMIN_PASSWORD}"
echo ""
echo "Forgejo (PR review): http://localhost:${FORGEJO_HTTP_PORT}"
echo "Forgejo login: ${FORGEJO_ADMIN_USER} / ${FORGEJO_ADMIN_PASSWORD}"
echo ""
echo "mb CLI profiles (if you have the CLI installed): ws-dev, ws-prod"
