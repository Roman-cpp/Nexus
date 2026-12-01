# Управление dev/prod стеками nexus.
# Dev читает переменные из .env (подхватывается docker compose автоматически),
# прод — из .env.prod, поэтому для него нужен явный --env-file.

DEV_FILE  := compose-dev.yml
PROD_FILE := compose-prod.yml
PROD_ENV  := .env.prod

DC_DEV  := docker compose -f $(DEV_FILE)
DC_PROD := docker compose -f $(PROD_FILE) --env-file $(PROD_ENV)

# Имя сервиса для точечных команд: make dev-restart s=gateway
s :=

.DEFAULT_GOAL := help

# ── Git ───────────────────────────────────────────────────────────────────────

git-clone:
	scripts/git/clon.bash

# ── Dev ───────────────────────────────────────────────────────────────────────

dev-up: check-env-dev ## поднять dev-стек в фоне
	$(DC_DEV) up -d

dev-build: check-env-dev ## пересобрать образы и поднять dev-стек
	$(DC_DEV) up -d --build

dev-rebuild: check-env-dev ## остановить dev-стек, пересобрать образы без кеша и поднять (s=сервис)
	$(DC_DEV) down
	$(DC_DEV) build --no-cache $(s)
	$(DC_DEV) up -d

dev-restart: check-env-dev ## перезапустить dev-стек целиком или сервис (s=gateway)
	$(DC_DEV) restart $(s)

dev-down: ## остановить dev-стек (данные в volume'ах сохраняются)
	$(DC_DEV) down

dev-stop: ## только остановить контейнеры dev-стека или сервиса, ничего не удаляя (s=auth-service)
	$(DC_DEV) stop $(s)

dev-clean: ## остановить dev-стек и удалить volume'ы (БД, кэши сборки, логи)
	@printf 'Удалить volume\x27ы dev-стека (auth_db_data, nexus_data, кэши)? [y/N] ' && read ans && [ "$$ans" = "y" ]
	$(DC_DEV) down -v

dev-logs: ## логи dev-стека, следом за выводом (s=auth-service)
	$(DC_DEV) logs -f $(s)

dev-ps: ## статус контейнеров dev-стека
	$(DC_DEV) ps

# ── Prod ──────────────────────────────────────────────────────────────────────

prod-up: check-env-prod ## поднять прод-стек в фоне
	$(DC_PROD) up -d

prod-build: check-env-prod ## пересобрать образы и поднять прод-стек
	$(DC_PROD) up -d --build

prod-rebuild: check-env-prod ## остановить прод-стек, пересобрать образы без кеша и поднять (s=сервис)
	$(DC_PROD) down
	$(DC_PROD) build --no-cache $(s)
	$(DC_PROD) up -d

prod-restart: check-env-prod ## перезапустить прод-стек целиком или сервис (s=gateway)
	$(DC_PROD) restart $(s)

prod-down: check-env-prod ## остановить прод-стек (volume'ы с БД и сертификатами не трогаются)
	$(DC_PROD) down

prod-stop: check-env-prod ## только остановить контейнеры прод-стека или сервиса, ничего не удаляя (s=certbot)
	$(DC_PROD) stop $(s)

prod-logs: check-env-prod ## логи прод-стека, следом за выводом (s=certbot)
	$(DC_PROD) logs -f $(s)

prod-ps: check-env-prod ## статус контейнеров прод-стека
	$(DC_PROD) ps

# ── Проверки окружения ────────────────────────────────────────────────────────

check-env-dev:
	@test -f .env || { echo "Нет .env — создайте его: cp .env.example .env"; exit 1; }

check-env-prod:
	@test -f $(PROD_ENV) || { echo "Нет $(PROD_ENV) — создайте его: cp .env.prod.example $(PROD_ENV)"; exit 1; }

# ── Справка ───────────────────────────────────────────────────────────────────

help: ## показать список команд
	@echo "Использование: make <команда> [s=<сервис>]"
	@echo
	@grep -hE '^[a-z0-9-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

.PHONY: dev-up dev-build dev-rebuild dev-restart dev-down dev-stop dev-clean dev-logs dev-ps \
        prod-up prod-build prod-rebuild prod-restart prod-down prod-stop prod-logs prod-ps \
        check-env-dev check-env-prod help
