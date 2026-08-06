# Nexus

Платформа личных утилит с единым gateway, отдельным auth-сервисом и стеком наблюдаемости (логи + метрики). Состоит из трёх приложений и общей инфраструктуры, поднимаемых через Docker Compose.

## Содержание

- [Архитектура](#архитектура)
- [Стек](#стек)
- [Быстрый старт (dev)](#быстрый-старт-запуск-в-контейнерах)
- [Продакшн](#продакшн)
- [Миграции отдельно от сервисов](#миграции-отдельно-от-сервисов)
- [Переменные окружения](#переменные-окружения)
- [Наблюдаемость](#наблюдаемость-логи-и-метрики)
- [Структура репозитория](#структура-репозитория)

## Архитектура

```
                        ┌───────────────┐
                 :80 →  │    gateway    │  nginx: роутинг, rate-limit, auth_request
                        └───────┬───────┘
              ┌──────────────────────────────────┐
              ▼                  ▼                ▼
      ┌──────────────┐   ┌──────────────┐  ┌─────────────────┐
      │ auth-service  │   │ nexus-service │  │ nexus-frontend  │
      │  Go + Postgres│   │ Go + SQLite   │  │ React + Vite    │
      └──────┬───────┘   └──────┬───────┘  └─────────────────┘
             │                  │
        ┌────▼────┐        ┌────▼────┐
        │ auth-db │        │  SQLite  │
        │ Postgres│        │  volume  │
        └─────────┘        └─────────┘
```

| Сервис | Назначение | Технологии |
|---|---|---|
| `gateway` | единая точка входа, проксирование `/api/auth/**` и `/api/nexus/**`, авторизация запросов к nexus через `auth_request`, rate-limit, JSON-логи | nginx |
| `auth-service` | регистрация/логин, JWT (access + refresh в cookie), пользователи | Go, PostgreSQL |
| `nexus-service` | буфер обмена (clipboards), шаринг файлов по токену (file shares), закладки с группами/тегами (bookmarks), каталоги, задачи, заметки с публичными ссылками (notes) | Go, SQLite (CGO) |
| `nexus-service-frontend` | UI поверх nexus-service API | React 19, Vite, TypeScript, Zustand, TanStack Query |
| `loki` + `promtail` | сбор и хранение логов контейнеров | Grafana Loki |
| `prometheus` | сбор метрик | Prometheus |
| `grafana` | дашборды логов и метрик | Grafana |

Публично из всех бэкендов открыт только `gateway` (порт 80) — `auth-service` и `nexus-service` доступны только внутри Docker-сети (`expose`, без `ports`). Доступ к `nexus-service` через gateway требует валидной сессии: nginx делает internal-подзапрос `/_auth_validate` в `auth-service` перед проксированием.

Исключения из этого правила — ровно два, оба про шаринг по токену, и оба объявлены в `docker/nginx/includes/locations/nexus-service.conf` **выше** общего `auth_request`-блока (regex-локации матчатся в порядке объявления):

| Путь | Что отдаёт | Ограничение |
|---|---|---|
| `/api/nexus/v1/files/{dl,preview}/{token}` | файл по публичной ссылке | — |
| `/api/nexus/v1/public/notes/{token}` | заметку по публичной ссылке | `limit_req` 30r/m по IP |

Обеим локациям gateway затирает `X-User-Id` и `X-User-Roles`, чтобы клиент не подсунул свои. Ссылка на заметку, которая уходит наружу, ведёт на страницу фронта `/n/{token}` — она объявлена вне ветки роутера с `authLoader`, поэтому аккаунт получателю не нужен. Подробности — в [docs/note-sharing-plan.md](docs/note-sharing-plan.md).

## Стек

- **Backend:** Go 1.24/1.25, [golang-migrate](https://github.com/golang-migrate/migrate)
- **Frontend:** React 19, Vite, Bun, Biome
- **БД:** PostgreSQL 16 (auth), SQLite (nexus, файл на volume)
- **Инфраструктура:** Docker Compose, nginx (gateway), Loki/Promtail/Prometheus/Grafana
- **Dev-режим:** hot-reload через [air](https://github.com/air-verse/air) (Go) и Vite dev server (frontend)

## Быстрый старт (запуск в контейнерах)

Для разработки — `docker-compose-dev.yml` (hot-reload через air/Vite, все конфиги смонтированы volume'ами). Для продакшна — отдельный `docker-compose-prod.yml`, см. [раздел «Продакшн»](#продакшн).

### 1. Подготовить окружение

```bash
cp .env.example .env
```

Обязательно замените `JWT_SECRET` на случайную строку от 32 символов — без неё `auth-service` не запустится (`JWT_SECRET is required`).

### 2. Поднять весь стек

```bash
docker compose -f docker-compose-dev.yml up -d --build
```

Что при этом происходит:

1. Стартует `auth-db` (Postgres), ждём `service_healthy`.
2. `auth-migrate` и `nexus-migrate` разово применяют миграции и завершаются (`service_completed_successfully`).
3. Стартуют `auth-service` и `nexus-service` (только после успешных миграций), проходят healthcheck.
4. Стартует `nexus-service-frontend` (Vite dev server).
5. Стартует `gateway` (nginx) — публикует всё на `http://localhost`.
6. Параллельно поднимается стек наблюдаемости: `loki`, `promtail`, `prometheus`, `grafana`.

### 3. Проверить, что всё работает

```bash
curl http://localhost/health          # gateway
curl http://localhost/auth/health     # auth-service через gateway
curl http://localhost/nexus/health    # nexus-service через gateway
```

Frontend — [http://localhost](http://localhost), Grafana — [http://localhost:3000](http://localhost:3000) (логин/пароль из `GRAFANA_ADMIN_USER`/`GRAFANA_ADMIN_PASSWORD`, по умолчанию `admin`/`admin`), Prometheus — [http://localhost:9090](http://localhost:9090).

### 4. Логи и остановка

```bash
docker compose -f docker-compose-dev.yml logs -f auth-service nexus-service

# остановить, сохранив данные (БД, кэши):
docker compose -f docker-compose-dev.yml down

# остановить и удалить все volume (полный сброс, включая БД):
docker compose -f docker-compose-dev.yml down -v
```

## Продакшн

`docker-compose-prod.yml` — отдельный оркестратор для прод-окружения. Отличия от dev-стека:

- `auth-service`, `nexus-service`, `nexus-service-frontend` собираются из `Dockerfile.prod` (статические бинарники/статическая сборка, без bind-mount исходников и без air/Vite dev server).
- `gateway` слушает `80` и `443`, сам порт `80` отдаёт только ACME-challenge и 301-редирект на `https`; вся остальная маршрутизация (auth/nexus/frontend, rate-limit, блокировка служебных путей) — как в dev, но поверх TLS.
- TLS-сертификат выпускает и продлевает `certbot` (Let's Encrypt, HTTP-01/webroot).
- `auth-db` не публикует `5432` наружу — доступ только из docker-сети.
- `prometheus`/`grafana` публикуются на `127.0.0.1` (заходить через SSH-туннель, например `ssh -L 3000:localhost:3000 user@host`), т.к. своей авторизации перед ними в этом стеке нет.

### Предварительные условия

- Сервер с публичным IP, порты `80` и `443` открыты.
- DNS A/AAAA-запись домена указывает на этот сервер.

### 1. Подготовить окружение

```bash
cp .env.prod.example .env.prod
```

Заполните `.env.prod` реальными значениями — обязательны `DOMAIN`, `CERTBOT_EMAIL`, `JWT_SECRET`, `DB_PASSWORD`, `COOKIE_DOMAIN`, `GRAFANA_ADMIN_PASSWORD` (все `${VAR:?...}` в `docker-compose-prod.yml` без значения оборвут запуск с понятной ошибкой). Секреты генерируйте, например, через `openssl rand -base64 32`.

### 2. Поднять стек

```bash
docker compose -f docker-compose-prod.yml --env-file .env.prod up -d --build
```

Порядок запуска — как в dev (миграции → сервисы → gateway), плюс перед gateway разово отрабатывает `cert-init`: если в volume `certbot_conf` ещё нет сертификата для `DOMAIN`, генерируется временный самоподписанный (на 1 день) — только чтобы nginx смог поднять TLS-порт. Одновременно с gateway стартует `certbot` и в течение примерно минуты получает настоящий сертификат Let's Encrypt через `/.well-known/acme-challenge/` (gateway отдаёт этот путь на 80-м порту всегда, даже редиректя остальной трафик на https).

### 3. Подхватить настоящий сертификат

nginx читает сертификат один раз при старте и не следит за его изменением на диске, поэтому после первого успешного выпуска (проверьте `docker compose -f docker-compose-prod.yml logs certbot`) один раз перезапустите gateway:

```bash
docker compose -f docker-compose-prod.yml --env-file .env.prod restart gateway
```

### 4. Продление сертификата

Встроенный цикл в `certbot` (см. [docker/certbot/entrypoint.sh](docker/certbot/entrypoint.sh)) сам проверяет сертификат каждые 12 часов и продлевает, когда до истечения остаётся <30 дней — но, как и при первом выпуске, gateway нужно попросить перечитать файл сертификата. Проще всего добавить на хосте cron-задачу (раз в неделю более чем достаточно):

```cron
0 4 * * 1 docker compose -f /path/to/nexus/docker-compose-prod.yml exec -T gateway nginx -s reload
```

### 5. Логи и остановка

Аналогично dev, с `-f docker-compose-prod.yml --env-file .env.prod`:

```bash
docker compose -f docker-compose-prod.yml --env-file .env.prod logs -f gateway auth-service nexus-service

# обновить образы после изменения кода и перезапустить с них:
docker compose -f docker-compose-prod.yml --env-file .env.prod up -d --build

docker compose -f docker-compose-prod.yml --env-file .env.prod down
```

## Миграции отдельно от сервисов

Миграции — самостоятельные сервисы в compose (`auth-migrate`, `nexus-migrate`), а не часть entrypoint приложения. Это позволяет запускать/откатывать их независимо от `auth-service` и `nexus-service`.

### auth-service (PostgreSQL, golang-migrate)

Бинарник `auth-migrate` умеет `up`, `down` (на один шаг назад) и `version`.

```bash
# применить все миграции (то же самое, что делает `docker compose up`)
docker compose -f docker-compose-dev.yml run --rm auth-migrate up

# откатить последнюю миграцию
docker compose -f docker-compose-dev.yml run --rm auth-migrate down

# показать текущую версию схемы
docker compose -f docker-compose-dev.yml run --rm auth-migrate version
```

SQL-файлы миграций лежат в [services/auth-service/cmd/migrate/migrations](services/auth-service/cmd/migrate/migrations) (парные `*.up.sql`/`*.down.sql`, вшиты в бинарник через `go:embed`).

Локально без Docker (нужен доступ к Postgres из `.env`):

```bash
cd services/auth-service
go run ./cmd/migrate -dsn="pgx5://postgres:postgres@localhost:5432/auth-db?sslmode=disable" up
```

### nexus-service (SQLite, golang-migrate)

Бинарник `nexus-migrate` на данный момент поддерживает только применение миграций (`up`); отдельных команд `down`/`version` в CLI нет. БД — файл `nexus.sqlite` на именованном volume `nexus_data`.

```bash
docker compose -f docker-compose-dev.yml run --rm nexus-migrate
```

SQL-файлы — в [services/nexus-service/cmd/migrate/migrations](services/nexus-service/cmd/migrate/migrations).

Локально без Docker:

```bash
cd services/nexus-service
go run ./cmd/migrate -dsn=./nexus.sqlite
```

### Как это связано с автозапуском

В `docker-compose-dev.yml` у `auth-service`/`nexus-service` выставлено `depends_on: ... condition: service_completed_successfully` на соответствующий `*-migrate`. Поэтому `docker compose up` без параметров тоже прогоняет миграции — команды выше нужны, когда требуется применить/откатить их **без** параллельного (пере)запуска самих сервисов, например перед деплоем новой версии схемы.

В проде — то же самое, с `-f docker-compose-prod.yml --env-file .env.prod` вместо dev-файла:

```bash
docker compose -f docker-compose-prod.yml --env-file .env.prod run --rm auth-migrate up
docker compose -f docker-compose-prod.yml --env-file .env.prod run --rm nexus-migrate
```

## Переменные окружения

Dev — [.env.example](.env.example), прод — [.env.prod.example](.env.prod.example). Ключевые переменные:

| Переменная | Назначение |
|---|---|
| `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME` | подключение `auth-service`/`auth-migrate` к Postgres |
| `JWT_SECRET` | обязателен, ≥32 символов, подпись access/refresh токенов |
| `JWT_ACCESS_TTL`, `JWT_REFRESH_TTL` | время жизни токенов |
| `COOKIE_SECURE`, `COOKIE_DOMAIN`, `COOKIE_PATH_PREFIX` | параметры cookie с токенами (для локальной разработки по http — `COOKIE_SECURE=false`; в проде всегда `true`, задаётся compose-файлом напрямую) |
| `AUTH_SERVICE_NAME`, `AUTH_SERVICE_PORT`, `NEXUS_SERVICE_NAME`, `SERVICE_ENV` | имя/порт/окружение сервисов |
| `GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD` | доступ в Grafana (в dev есть дефолты `admin`/`admin`, в проде обязательны) |
| `DOMAIN` | только прод: домен для TLS-сертификата и `server_name` gateway |
| `CERTBOT_EMAIL` | только прод: контактный email для Let's Encrypt |

## Наблюдаемость (логи и метрики)

- `gateway` пишет access-лог в JSON (`json_combined`) со сквозным `X-Request-ID`, что позволяет связать один запрос в логах gateway и сервисов.
- `promtail` читает логи Docker-контейнеров и отправляет в `loki`.
- `prometheus` собирает метрики по конфигу [docker/prometheus/prometheus.yml](docker/prometheus/prometheus.yml).
- `grafana` — единая точка просмотра логов (Loki) и метрик (Prometheus), datasource'ы и дашборды провижинятся из [docker/grafana/provisioning](docker/grafana/provisioning).

## Структура репозитория

```
.
├── docker-compose-dev.yml       # dev-оркестратор (hot-reload)
├── docker-compose-prod.yml      # прод-оркестратор (TLS, без hot-reload)
├── .env.example / .env.prod.example
├── docker/
│   ├── nginx/
│   │   ├── dev/nginx.conf        # gateway для dev: HTTP:80, server{} внутри
│   │   ├── prod/nginx.conf       # gateway для прода: server{} — из шаблонов
│   │   ├── prod/templates/       # *.template — рендерятся envsubst'ом (${DOMAIN})
│   │   └── includes/             # общее для обоих окружений
│   │       ├── proxy_headers*.conf   # наборы заголовков для проксирования
│   │       └── locations/            # маршруты сервисов, подключаются в server{}
│   ├── auth-service/             # Dockerfile.dev / Dockerfile.prod
│   ├── nexus-service/            # Dockerfile.dev / Dockerfile.prod
│   ├── nexus-service-frontend/   # Dockerfile.dev / Dockerfile.prod
│   ├── loki/ prometheus/ promtail/
│   └── certbot/                  # выпуск/продление TLS-сертификата (прод)
├── services/
│   ├── auth-service/              # Go, cmd/auth-service + cmd/migrate
│   ├── nexus-service/              # Go, cmd/nexus-service + cmd/migrate
│   └── nexus-service-frontend/     # React + Vite, nginx.conf — для прод-образа (Dockerfile.prod)
└── docs/                          # форматы импорта данных
```

Документация по каждому сервису — в его собственном каталоге `docs/` (например, [services/nexus-service/docs/api.md](services/nexus-service/docs/api.md), [services/nexus-service/docs/domain.md](services/nexus-service/docs/domain.md)).
