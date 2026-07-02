# Metabase Workspaces Demo

A local, self-contained demo of git-backed dev → prod content promotion in Metabase: a **dev** instance (read-write) and a **prod** instance (read-only), both connected to the same warehouse, syncing through a real git server ([Forgejo](https://forgejo.org)) with actual pull-request review — not just a bare repo.

## Prerequisites

- Docker + Docker Compose
- [`make`](https://www.gnu.org/software/make/)
- [`jq`](https://jqlang.org)
- [Metabase CLI](https://www.npmjs.com/package/@metabase/cli): `npm install -g @metabase/cli`
- A Metabase Enterprise license token — a [free trial token](https://www.metabase.com/pricing) works

## Setup

```sh
cp .env.example .env
```

Edit `.env` and fill in `MB_PREMIUM_EMBEDDING_TOKEN` (required). Everything else has a working default.

```sh
make start
```

This brings up 7 containers (prod Metabase, dev Metabase, their app databases, a shared warehouse, and Forgejo + its database), then wires everything together: creates a Forgejo repo and access token, creates a `Sales` / `Marketing` / `HR` folder structure (with a couple of subfolders each) on dev, pushes it to git, and pulls it into prod. Takes a minute or two on first run; re-running is near-instant since it skips work that's already done.

At the end it prints the URLs and logins for both Metabase instances and Forgejo (also listed here — these are the defaults from `.env.example`; if you changed any passwords in your `.env`, use those instead):

| Service                   | URL                     | Username          | Password |
| ------------------------- | ----------------------- | ----------------- | -------- |
| Prod Metabase (read-only) | <http://localhost:4000> | admin@example.com | metabot1 |
| Dev Metabase (read-write) | <http://localhost:4001> | admin@example.com | metabot1 |
| Forgejo (PR review)       | <http://localhost:4002> | ws-admin          | metabot1 |

## Try it

1. **Open dev** and create a branch (top-left branch dropdown in Metabase → *Switch branch* → type a new name → *Create branch*).
2. **Build a report** in one of the folders (e.g. `Sales`).
3. **Push** (same branch dropdown → *Push changes* → write a commit message).
4. **Open Forgejo**, find your branch, open a pull request into `main`, review the diff, merge it.
5. **Pull in prod** (Admin → Settings → Remote sync → *Pull changes now*, or wait for auto-sync if you enabled it).
6. Your report now exists in prod, in the same folder, with zero manual reorganizing — because it was built in a folder that already had the same name and location in both instances.

Note: only a Metabase admin can push/pull; regular users can edit content in the folders they have access to, but someone with admin rights has to do the actual sync.

## Resetting

- `make stop` — stops containers, **keeps all data**. `make start` resumes fast.
- `make nuke` — removes containers and volumes, **all data is gone**. `make start` afterward rebuilds from scratch.
