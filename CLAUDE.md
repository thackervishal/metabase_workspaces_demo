# CLAUDE.md

Notes for anyone (human or agent) modifying this repo. This demo exercises Metabase's **Workspaces / Remote Sync** feature, which as of this writing is unreleased/alpha — expect its behavior to shift under newer Metabase builds. Verify assumptions below against current source before trusting them, especially anything marked "confirmed via source."

## What this repo is

One `docker-compose.yml`, no version pinning (`metabase-enterprise:latest`, `forgejo:15` floating tag) — deliberately not multi-version like sibling repos. 7 services: `dwh` (shared warehouse), `prod-app-db` + `prod-metabase`, `dev-app-db` + `dev-metabase`, `forgejo-db` + `forgejo`.

**Why one shared DWH, not one per instance:** Workspaces isolation works by creating a new *schema* (Postgres) inside the *same* physical database, not a copy of the data. So prod and dev's database connections both point at the same `dwh` service — same host, same credentials — not two separate warehouses. This mirrors how a real adoption would work: one production warehouse, dev/workspace instances layering new schemas onto it.

**Why Forgejo, not GitHub or a bare `file://` repo:** Remote sync is *server-side* — the Metabase container itself talks to the git remote via `/api/ee/remote-sync/*`, not the CLI on your host. A `file://` bare repo works (JGit accepts it) but has no PR review UI, which is the whole point of the branch → push → PR → merge → pull flow this demo exercises. Forgejo gives real PR review while staying fully local/offline (no GitHub account, no data leaving the machine). Gitea would work identically; Forgejo was picked for its nonprofit (vs. for-profit) governance — purely a values choice, not a technical one.

**Why plain duplication in docker-compose.yml instead of YAML anchors:** tried anchors once, explicitly reverted at user request. This repo prefers "dumb but simple" — readable duplication over clever indirection. Keep it that way; don't reintroduce anchors/merge keys.

## Setup flow (`make start`)

1. `docker compose up -d` — everything starts in parallel, no `depends_on` ordering needed between Forgejo and Metabase (only Postgres `depends_on` health-gates matter).
2. `scripts/init-forgejo.sh` — waits for Forgejo, creates the admin user + repo + a PAT via Forgejo's REST API (not the web wizard — `INSTALL_LOCK=true` skips it). Saves the repo URL + token to `.forgejo-sync.env` (gitignored — Forgejo never re-shows a token value after creation, so this file is the *only* record of it).
3. `scripts/configure-metabase-sync.sh` — waits for both Metabase instances, builds the Sales/Marketing/HR folder structure on dev via `mb collection create`, flags the 3 top-level folders for sync (subfolders inherit automatically — see below), pushes via `mb git-sync export`, pulls into prod via `mb git-sync import`.
4. `scripts/print-info.sh` — always runs, prints URLs/logins for both Metabase instances and Forgejo. Deliberately a separate script from steps 2–3 so it prints even when those skip via seed markers.

Both seed scripts are idempotent: they check `.state/<name>-seeded` at the top and exit immediately if present, and check-before-create for every resource (Forgejo user/repo/token, Metabase collections) so they're also safe to run without the marker. `make nuke` clears `.state/` and `.forgejo-sync.env` along with the Docker volumes — if you add a new seed step, make sure `nuke` still leaves things consistent (no stale marker claiming work is done against now-empty containers).

## Remote sync API reference (verified against source, not docs)

There's no public documentation for this feature yet. Everything below was confirmed by reading `enterprise/backend/src/metabase_enterprise/remote_sync/` and `enterprise/frontend/src/metabase-enterprise/remote_sync/` in the main `metabase` repo checkout (sibling directory on this machine) — re-check against current source if the CLI/UI starts behaving differently.

- **Settings**: `PUT /api/ee/remote-sync/settings` (superuser only) takes `remote-sync-url`, `remote-sync-token`, `remote-sync-type` (`"read-only"` / `"read-write"`), `remote-sync-branch`, `collections` (map of `"<id>": true/false`). Setting `remote-sync-url` non-null is what "enables" remote sync — there's no separate enable flag.
- **`remote-sync-type: "read-only"` reads back as `null`** via `GET /api/setting/remote-sync-type` — this is cosmetic, not a bug. It happens to equal the setting's compiled-in default, and Metabase's settings framework doesn't store an explicit override when the value matches the default. Functionally it's still enforced (verified: a push attempt against a "null-but-effectively-read-only" instance gets rejected with the same 400 as an explicit read-only). Don't "fix" this by treating it as broken.
- **Sync-flag cascading**: flagging a top-level collection's id in the `collections` map automatically cascades to all descendants (`core.clj` matches `location LIKE '<parent-path>%'`). You don't need to enumerate subfolder ids.
- **Push/pull/dirty-check are all superuser-gated**, with no per-collection scoping (`api/check-superuser` on every endpoint in `api.clj`, doc-string on `/export`: "Requires superuser permissions"). A regular dev can edit content they have collection permissions for, but can't push/pull themselves — someone with full admin has to do that, and it pushes *everything* dirty across *every* synced collection at once, not just one person's changes. This is a real limitation worth knowing if you extend this demo to multiple simulated teams.
- **Admins bypass both connection impersonation and row/column sandboxing** (`impersonation/driver.clj`: `(when (and database-or-id (not api/*is-superuser?*)) ...)`; sandbox code comment: "Non-sandboxed tables and superusers receive fields unchanged"). If you want to demo per-team data restriction, it has to be a restricted DB-level credential (a Postgres user with limited grants) used for the *base* database connection — not a Metabase-level permission, since a dev who's admin of their own local instance bypasses those entirely.
- **No native PR creation** anywhere in Metabase's UI — confirmed via full-directory grep, zero matches for "pull request". Metabase only knows branch/push/pull; PR review is entirely Forgejo's job.
- **Transforms aren't part of the `collections` map** — they're a separate boolean, `remote-sync-transforms`, synced as a single all-or-nothing unit (all transforms/transform tags/transform jobs together, not individually). It only needs to be set explicitly on the *read-write* side: the exporting instance treats its `transforms/` directory as disabled and skips it entirely unless this is `true` (`impl.clj`, the `disabled-directories` check). The importing side doesn't need it set — `load-snapshot!` auto-detects transforms in an incoming snapshot and auto-toggles this setting for itself on that instance. Setting it on both sides isn't wrong, just redundant on the read-only one.

## Windows-specific gotchas hit while building this

- **`curl -o /dev/null` fails on Windows** with exit 23 ("failed writing received data") when using Git for Windows' bundled `/mingw64/bin/curl` (a native win32 build with no POSIX `/dev/null`). Fix used throughout: skip `-o` entirely, append `-w '%{http_code}'` to stdout and peel the trailing 3 characters off with `${VAR: -3}` instead of discarding the body to a file.
- **`.env` values with spaces must be quoted** (`MB_SITE_NAME_PROD="Workspaces Demo - Prod"`, not unquoted) — these files get `source`d by bash, and an unquoted space splits into a second "command."
- **`.gitattributes` forces LF** (`* text=auto eol=lf`) — added proactively before the first commit, since a sibling repo on this same machine already got bitten by CRLF corrupting a shell script's shebang on Windows checkout.
- **`docker compose exec` defaults to root**, but Forgejo's own CLI refuses to run as root — use `-u 1000:1000` (matches `USER_UID`/`USER_GID` set on the `forgejo` service).
- **`admin` is a reserved Forgejo username** — collides with the `/admin` route. The bootstrap admin account is `ws-admin`, not `admin`.
- **Forgejo has no `latest` tag** — floating major-version tags like `15` exist instead; pull failed outright with `latest` before this was caught.
- **The Makefile invokes scripts as `bash scripts/foo.sh`, not `./scripts/foo.sh`.** This repo is authored on a Windows machine with `core.filemode=false` (global git config), so the executable bit never gets recorded when this is committed — a Mac/Linux clone would get non-executable scripts and `./scripts/foo.sh` would fail with "Permission denied" no matter what `chmod` was run locally before committing. Calling `bash <path>` sidesteps the executable bit entirely. Don't revert to `./scripts/...` invocation.
- **`make start` runs `docker desktop start` first on Windows** (detected via `uname -s` matching `MINGW*`/`MSYS*`/`CYGWIN*`) before `docker compose up -d`, since Docker Desktop isn't always already running when this repo is picked up cold. No-op on Linux/macOS where Docker is typically already running or managed differently.

## Secrets

`.env` is gitignored and contains a real Enterprise license token, admin credentials, and (optionally) an Anthropic API key — never commit it. `.env.example` is the public template with placeholders; keep it in sync when adding new required variables. `.forgejo-sync.env` is also gitignored (holds the Forgejo PAT, which can't be re-fetched once created).
