#!/usr/bin/env bash
# One-time Forgejo bootstrap: creates the admin user (INSTALL_LOCK skips the
# web installer, so this replaces it), a private repo, and a PAT for Metabase
# remote sync to use. Safe to re-run — each step checks via the API first and
# reports whether it found an existing resource or created a new one.
set -euo pipefail
trap 'echo "ERROR: script failed at line $LINENO (last exit code $?)" >&2' ERR
cd "$(dirname "$0")/.."

SEED_MARKER=".state/forgejo-seeded"
if [ -f "$SEED_MARKER" ]; then
  echo "Forgejo already seeded (${SEED_MARKER} exists) — skipping. Run 'make nuke' to reset."
  exit 0
fi

set -a
source .env
set +a

BASE="http://localhost:${FORGEJO_HTTP_PORT}"
CURL="curl -s -m 15"

echo "Waiting for forgejo to be ready..."
until $CURL -f "${BASE}/api/healthz" >/dev/null 2>&1; do
  sleep 2
done

echo "Checking for user '${FORGEJO_ADMIN_USER}'..."
# -w '%{http_code}' appended to stdout, then peeled off with a substring —
# avoids curl's -o /dev/null, which native Windows curl (mingw64 build, no
# POSIX /dev/null) fails to open, exiting 23 "failed writing received data".
USER_RESPONSE=$($CURL -w '%{http_code}' "${BASE}/api/v1/users/${FORGEJO_ADMIN_USER}")
USER_STATUS="${USER_RESPONSE: -3}"
if [ "$USER_STATUS" = "200" ]; then
  echo "User '${FORGEJO_ADMIN_USER}' already exists — skipping creation."
else
  echo "No existing user found (status $USER_STATUS) — creating '${FORGEJO_ADMIN_USER}'..."
  # -u 1000:1000 matches USER_UID/USER_GID in docker-compose.yml — Forgejo's
  # CLI refuses to run as root, which is what `exec` defaults to otherwise.
  docker compose exec -u 1000:1000 -T forgejo forgejo admin user create \
    --username "$FORGEJO_ADMIN_USER" \
    --password "$FORGEJO_ADMIN_PASSWORD" \
    --email "$FORGEJO_ADMIN_EMAIL" \
    --admin \
    --must-change-password=false
  echo "Created user '${FORGEJO_ADMIN_USER}'."
fi

echo "Checking for repo '${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}'..."
REPO_RESPONSE=$($CURL -w '%{http_code}' -u "${FORGEJO_ADMIN_USER}:${FORGEJO_ADMIN_PASSWORD}" \
  "${BASE}/api/v1/repos/${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}")
REPO_STATUS="${REPO_RESPONSE: -3}"
if [ "$REPO_STATUS" = "200" ]; then
  echo "Repo '${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}' already exists — skipping creation."
else
  echo "No existing repo found (status $REPO_STATUS) — creating '${FORGEJO_REPO_NAME}'..."
  $CURL -f -u "${FORGEJO_ADMIN_USER}:${FORGEJO_ADMIN_PASSWORD}" \
    -X POST "${BASE}/api/v1/user/repos" \
    -H "Content-Type: application/json" \
    -d "{\"name\":\"${FORGEJO_REPO_NAME}\",\"private\":true,\"auto_init\":true,\"default_branch\":\"main\"}" \
    >/dev/null
  echo "Created repo '${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}'."
fi

echo "Checking for an existing 'metabase-remote-sync' token..."
EXISTING_TOKEN_NAME=$($CURL -f -u "${FORGEJO_ADMIN_USER}:${FORGEJO_ADMIN_PASSWORD}" "${BASE}/api/v1/users/${FORGEJO_ADMIN_USER}/tokens" \
  | grep -o '"name":"metabase-remote-sync"' || true)

TOKEN_VALUE=""
if [ -n "$EXISTING_TOKEN_NAME" ]; then
  echo "Token 'metabase-remote-sync' already exists for '${FORGEJO_ADMIN_USER}'."
  echo "Forgejo never re-shows a token's value after creation — reuse the value you saved last time,"
  echo "or delete it at ${BASE}/${FORGEJO_ADMIN_USER}/-/settings/applications and re-run this script for a fresh one."
else
  echo "No existing token found — creating 'metabase-remote-sync'..."
  TOKEN_JSON=$($CURL -f -u "${FORGEJO_ADMIN_USER}:${FORGEJO_ADMIN_PASSWORD}" \
    -X POST "${BASE}/api/v1/users/${FORGEJO_ADMIN_USER}/tokens" \
    -H "Content-Type: application/json" \
    -d '{"name":"metabase-remote-sync","scopes":["write:repository"]}')
  TOKEN_VALUE=$(echo "$TOKEN_JSON" | grep -o '"sha1":"[^"]*"' | cut -d'"' -f4)
  echo "Created token 'metabase-remote-sync'."
fi

REPO_URL="http://forgejo:3000/${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}.git"

# Persist for scripts/configure-metabase-sync.sh — Forgejo never re-shows a
# token value after creation, so this file is the only record of it.
SYNC_ENV_FILE=".forgejo-sync.env"
if [ -n "$TOKEN_VALUE" ]; then
  cat > "$SYNC_ENV_FILE" <<EOF
FORGEJO_REPO_URL=${REPO_URL}
FORGEJO_SYNC_TOKEN=${TOKEN_VALUE}
EOF
  echo "Saved repo URL + token to ${SYNC_ENV_FILE}."
elif [ -f "$SYNC_ENV_FILE" ]; then
  echo "${SYNC_ENV_FILE} already has a saved token from a previous run — reusing it."
else
  echo "ERROR: no token available and no ${SYNC_ENV_FILE} from a previous run." >&2
  echo "Delete the existing 'metabase-remote-sync' token in Forgejo's UI (Settings > Applications) and re-run this script." >&2
  exit 1
fi

echo ""
echo "=== Forgejo repo ready ==="
echo "Repository URL: ${REPO_URL}"
echo "Access token: saved to ${SYNC_ENV_FILE} (not printed here — see that file if you need the raw value)"
echo "Branch: main"
echo "Forgejo web UI (for PR review): ${BASE}/${FORGEJO_ADMIN_USER}/${FORGEJO_REPO_NAME}"

mkdir -p .state
touch "$SEED_MARKER"
