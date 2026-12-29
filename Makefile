SHELL := /bin/bash
.DEFAULT_GOAL := help

.PHONY: reset-access reencrypt help doctor update rollout backup upgrade ps logs

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /|/' | column -t -s '|'

doctor: ## Check .env and this host before starting, and say what's wrong (changes nothing)
	@./doctor.sh

update: ## backup.sh, then pull the latest images and recreate (brief gap while app restarts)
	./backup.sh
	docker compose pull
	docker compose up -d
	docker compose exec app rails db:migrate

rollout: ## backup.sh (SKIP_BACKUP=1 skips it), then a zero-downtime app update via rollout.sh (see README: not compatible with byo-proxy)
	@[ -n "$(SKIP_BACKUP)" ] || ./backup.sh
	./rollout.sh

backup: ## Snapshot Postgres (pg_dump) + Redis (BGSAVE+tar) into ./backup
	./backup.sh

upgrade: ## backup.sh, then zero-downtime app/sidekiq update + recreate everything else
	./upgrade.sh

reset-access: ## Locked-out admin (forgot password, lost phone): make reset-access EMAIL=admin@example.com [RESET_2FA=1]
	@test -n "$(EMAIL)" || { echo "usage: make reset-access EMAIL=admin@example.com [RESET_2FA=1]"; exit 2; }
	@read -s -p "New password: " pw; echo; printf '%s\n' "$$pw" | docker compose exec -T -e EMAIL="$(EMAIL)" -e RESET_2FA="$(RESET_2FA)" app rails codeveira:reset_access

reencrypt: ## After moving to a new ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY (old one in ..._PREVIOUS_PRIMARY_KEY): re-encrypt what's stored
	docker compose exec -T app rails codeveira:reencrypt

ps: ## Show container status
	docker compose ps

logs: ## Tail logs (SERVICE=app by default: make logs SERVICE=sidekiq)
	docker compose logs -f $(or $(SERVICE),app)
