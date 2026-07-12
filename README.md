# Nexus

Монорепозиторий инфраструктуры: gateway (nginx), сервис аутентификации, сервис Nexus (API + фронтенд) и стек наблюдаемости (Loki/Promtail/Prometheus/Grafana).

## Состав сервисов

| Сервис                    | Путь                              | Стек                         | БД                          |
|---------------------------|------------------------------------|-------------------------------|------------------------------|
| `gateway`                 | `docker/nginx`                     | nginx                         | —                             |
| `auth-service`            | `services/auth-service`            | Go                             | Postgres (`auth-db`)         |
| `nexus-service`           | `services/nexus-service`           | Go (CGO + SQLite)             | SQLite-файл на volume `nexus_data` |
| `nexus-service-frontend`  | `services/nexus-service-frontend`  | React + Vite (bun)             | —                             |
| `loki` / `promtail`       | `docker/loki`, `docker/promtail`   | сбор и хранение логов          | —                             |
| `prometheus` / `grafana`  | `docker/prometheus`, `docker/grafana` | метрики и дашборды          | —                             |

Gateway публикует:
- `auth-service` под `/api/auth/v1/**`
- `nexus-service` под `/api/nexus/v1/**` (проксируется только после проверки авторизации через `auth-service`)
- `nexus-service-frontend` под `/`

## Требования

- Docker + Docker Compose
- Go 1.24+ (только для локального запуска сервисов без Docker)
- Bun (только для локального запуска фронтенда без Docker)

## Быстрый старт (весь стек в Docker)

1. Скопировать переменные окружения:

   ```bash
   cp .env.example .env
   ```

   Обязательно задать `JWT_SECRET` (сервис `auth-service` не запустится без него):

   ```bash
   openssl rand -hex 32
   ```

2. Поднять весь стек (dev-режим, hot-reload через `air`):

   ```bash
   docker compose -f docker-compose-dev.yml up --build
   ```

   При старте автоматически:
   - поднимается `auth-db` (Postgres);
   - выполняются миграции `auth-migrate` и `nexus-migrate` (сервисы стартуют только после их успешного завершения — `service_completed_successfully`);
   - стартуют `auth-service`, `nexus-service`, `nexus-service-frontend`, `gateway` и стек наблюдаемости.

3. Проверить:
   - Gateway: http://localhost/health
   - Grafana: http://localhost:3000
   - Prometheus: http://localhost:9090

Поднять только часть стека (например, без Grafana/Prometheus/Loki):

```bash
docker compose -f docker-compose-dev.yml up --build gateway auth-service nexus-service nexus-service-frontend
```

## Миграции отдельно для каждого микросервиса

Миграции у каждого сервиса свои: у `auth-service` — это `golang-migrate` поверх Postgres с поддержкой `up`/`down`/`version`; у `nexus-service` — свой минимальный раннер поверх SQLite, который умеет только `up`.

### auth-service (Postgres)

**Через Docker Compose** (использует тот же образ и переменные, что и compose-файл; поднимет `auth-db`, если он ещё не запущен):

```bash
docker compose -f docker-compose-dev.yml run --rm auth-migrate up
docker compose -f docker-compose-dev.yml run --rm auth-migrate down     # откатить последнюю
docker compose -f docker-compose-dev.yml run --rm auth-migrate version  # текущая версия
```

**Локально (без Docker)**, из `services/auth-service`:

```bash
cd services/auth-service
cp .env.example .env   # если ещё не создан

go run ./cmd/migrate up
go run ./cmd/migrate down
go run ./cmd/migrate version
```

DSN берётся из `.env` автоматически (`DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`). Переопределить можно флагом:

```bash
go run ./cmd/migrate -dsn "pgx5://user:pass@host:5432/db?sslmode=disable" up
```

SQL-файлы миграций лежат в `services/auth-service/cmd/migrate/migrations/`.

### nexus-service (SQLite)

Раннер (`services/nexus-service/cmd/migrate`) умеет только накатывать миграции вперёд (`m.Up()`), команды `down`/`version` не реализованы.

**Через Docker Compose** (пишет в volume `nexus_data`, тот же файл использует `nexus-service`):

```bash
docker compose -f docker-compose-dev.yml run --rm nexus-migrate
```

**Локально (без Docker)**, из `services/nexus-service`:

```bash
cd services/nexus-service
go run ./cmd/migrate -dsn ./nexus.sqlite
```

Флаг `-dsn` — путь к файлу SQLite (по умолчанию `./nexus.sqlite`). SQL-файлы миграций лежат в `services/nexus-service/cmd/migrate/migrations/`.

## Локальный запуск отдельного сервиса без Docker

### auth-service

```bash
cd services/auth-service
docker compose -f ../../docker-compose-dev.yml up auth-db -d   # только БД
go run ./cmd/migrate up                                        # миграции
go run ./cmd/auth-service                                      # сам сервис
```

### nexus-service

```bash
cd services/nexus-service
go run ./cmd/migrate -dsn ./nexus.sqlite   # миграции (создаст/обновит nexus.sqlite)
go run ./cmd/nexus-service                 # сам сервис
```

### nexus-service-frontend

```bash
cd services/nexus-service-frontend
bun install
bun run dev
```

## Переменные окружения

- `.env` в корне — переменные для `docker-compose-dev.yml` (общие для gateway/auth/nexus/observability), см. `.env.example`.
- `services/auth-service/.env` — для локального запуска `auth-service` без Docker, см. `services/auth-service/.env.example`.
- `services/nexus-service/.env` — для локального запуска `nexus-service` без Docker (использует `DSN`), см. `services/nexus-service/.env.example`.
