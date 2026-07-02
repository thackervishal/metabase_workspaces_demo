#!/usr/bin/env bash
# One-time setup: builds a small realistic folder structure (Sales, Marketing,
# HR + subfolders) on dev via the mb CLI, flags the top-level folders for
# remote sync (subfolders inherit automatically), pushes to Forgejo, then
# pulls that into prod. Ends with both instances pre-synced and empty of
# actual reports — ready for a developer to start building. Safe to re-run —
# folder creation checks first, and the settings PUT is a plain "set desired
# state" call either way.
set -euo pipefail
trap 'echo "ERROR: script failed at line $LINENO (last exit code $?)" >&2' ERR
cd "$(dirname "$0")/.."

SEED_MARKER=".state/metabase-sync-seeded"
if [ -f "$SEED_MARKER" ]; then
  echo "Metabase sync already configured (${SEED_MARKER} exists) — skipping. Run 'make nuke' to reset."
  exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: this script requires jq (https://jqlang.org) — install it and re-run." >&2
  exit 1
fi

if ! command -v mb >/dev/null 2>&1; then
  echo "ERROR: this script requires the Metabase CLI (npm install -g @metabase/cli) — install it and re-run." >&2
  exit 1
fi

set -a
source .env
if [ -f .forgejo-sync.env ]; then
  source .forgejo-sync.env
fi
set +a

if [ -z "${FORGEJO_REPO_URL:-}" ] || [ -z "${FORGEJO_SYNC_TOKEN:-}" ]; then
  echo "ERROR: .forgejo-sync.env is missing or incomplete — run ./scripts/init-forgejo.sh first." >&2
  exit 1
fi

CURL="curl -s -m 15"
PROD_BASE="http://localhost:${PROD_METABASE_PORT}"
DEV_BASE="http://localhost:${DEV_METABASE_PORT}"
AUTH_HEADER="x-api-key: ${MB_AUTOMATION_API_KEY}"
DEV_PROFILE="ws-dev"
PROD_PROFILE="ws-prod"

wait_for_metabase() {
  local base="$1" name="$2"
  echo "Waiting for ${name} to be ready..."
  until $CURL -f "${base}/api/health" >/dev/null 2>&1; do
    sleep 2
  done
}

wait_for_metabase "$PROD_BASE" "prod-metabase"
wait_for_metabase "$DEV_BASE" "dev-metabase"

echo "Registering CLI profiles..."
MB_API_KEY="$MB_AUTOMATION_API_KEY" mb auth login --profile "$DEV_PROFILE" --url "$DEV_BASE" >/dev/null
MB_API_KEY="$MB_AUTOMATION_API_KEY" mb auth login --profile "$PROD_PROFILE" --url "$PROD_BASE" >/dev/null
echo "Profiles '${DEV_PROFILE}' and '${PROD_PROFILE}' ready."

# Creates $1 (optionally under parent id $2) on dev if it doesn't already
# exist; prints the resulting id on stdout (logging goes to stderr so callers
# can safely capture just the id via command substitution).
create_collection() {
  local name="$1" parent_id="${2:-}" existing body id

  if [ -n "$parent_id" ]; then
    existing=$($CURL -H "$AUTH_HEADER" "${DEV_BASE}/api/collection/${parent_id}/items?models=collection" \
      | jq -r --arg name "$name" '.data[] | select(.name == $name) | .id' | head -1)
  else
    existing=$($CURL -H "$AUTH_HEADER" "${DEV_BASE}/api/collection/root/items?models=collection" \
      | jq -r --arg name "$name" '.data[] | select(.name == $name) | .id' | head -1)
  fi

  if [ -n "$existing" ]; then
    echo "  '${name}' already exists (id ${existing}) — skipping." >&2
    echo "$existing"
    return
  fi

  if [ -n "$parent_id" ]; then
    body=$(jq -n --arg name "$name" --argjson parent_id "$parent_id" '{name: $name, parent_id: $parent_id}')
  else
    body=$(jq -n --arg name "$name" '{name: $name}')
  fi
  id=$($CURL -f -H "$AUTH_HEADER" -X POST "${DEV_BASE}/api/collection" -H "Content-Type: application/json" -d "$body" | jq -r '.id')
  echo "  Created '${name}' (id ${id})." >&2
  echo "$id"
}

echo "Creating folder structure on dev..."
SALES_ID=$(create_collection "Sales")
create_collection "Pipeline Reports" "$SALES_ID" >/dev/null
create_collection "Regional Performance" "$SALES_ID" >/dev/null

MARKETING_ID=$(create_collection "Marketing")
create_collection "Campaign Analytics" "$MARKETING_ID" >/dev/null
create_collection "Website Traffic" "$MARKETING_ID" >/dev/null

HR_ID=$(create_collection "HR")
create_collection "Headcount & Attrition" "$HR_ID" >/dev/null
create_collection "Compensation Reports" "$HR_ID" >/dev/null

echo "Configuring remote sync on dev (read-write)..."
# Flagging the 3 top-level folders is enough — the backend cascades sync
# status to descendants by matching on location prefix (core.clj), so the
# subfolders inherit it automatically.
#
# remote-sync-transforms only needs to be set here, on the read-write side:
# dev's own export treats the transforms/ directory as disabled and skips it
# unless this is true (impl.clj). Prod doesn't need it — the importing side
# auto-detects transforms in an incoming snapshot and auto-toggles this
# setting for itself (impl.clj: load-snapshot!), so setting it there too
# would just be a harmless no-op.
$CURL -f -H "$AUTH_HEADER" \
  -X PUT "${DEV_BASE}/api/ee/remote-sync/settings" \
  -H "Content-Type: application/json" \
  -d "$(jq -n \
        --arg url "$FORGEJO_REPO_URL" \
        --arg token "$FORGEJO_SYNC_TOKEN" \
        --arg branch "main" \
        --argjson sales "$SALES_ID" \
        --argjson marketing "$MARKETING_ID" \
        --argjson hr "$HR_ID" \
        '{
          "remote-sync-url": $url,
          "remote-sync-token": $token,
          "remote-sync-type": "read-write",
          "remote-sync-branch": $branch,
          "remote-sync-transforms": true,
          "collections": {($sales | tostring): true, ($marketing | tostring): true, ($hr | tostring): true}
        }')" \
  >/dev/null
echo "Dev configured: read-write, tracking main, Sales/Marketing/HR + transforms flagged for sync."

echo "Configuring remote sync on prod (read-only)..."
$CURL -f -H "$AUTH_HEADER" \
  -X PUT "${PROD_BASE}/api/ee/remote-sync/settings" \
  -H "Content-Type: application/json" \
  -d "$(jq -n \
        --arg url "$FORGEJO_REPO_URL" \
        --arg token "$FORGEJO_SYNC_TOKEN" \
        --arg branch "main" \
        '{
          "remote-sync-url": $url,
          "remote-sync-token": $token,
          "remote-sync-type": "read-only",
          "remote-sync-branch": $branch
        }')" \
  >/dev/null
echo "Prod configured: read-only, tracking main."

echo "Pushing folder structure from dev to git..."
mb git-sync export --profile "$DEV_PROFILE" -m "Initial folder structure: Sales, Marketing, HR" --branch main --json >/dev/null
echo "Pushed."

echo "Pulling folder structure into prod..."
mb git-sync import --profile "$PROD_PROFILE" --branch main --json >/dev/null
echo "Pulled."

mkdir -p .state
touch "$SEED_MARKER"
