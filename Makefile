.PHONY: start stop nuke

start:
	@case "$$(uname -s)" in MINGW*|MSYS*|CYGWIN*) docker desktop start ;; esac
	docker compose up -d
	bash scripts/init-forgejo.sh
	bash scripts/configure-metabase-sync.sh
	bash scripts/print-info.sh

# Stops containers, keeps volumes — data survives, `make start` resumes fast.
stop:
	docker compose stop

# Removes containers AND volumes — all data is gone. Also clears seed
# markers and the saved Forgejo token so the next `make start` re-seeds
# everything from scratch instead of skipping steps against empty state.
nuke:
	docker compose down -v
	rm -rf .state .forgejo-sync.env
