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
      │  Go + Postgres│   │ Go + Postgres │  │ React + Vite    │
      └──────┬───────┘   └──────┬───────┘  └─────────────────┘
             │                  │
             └────────┬─────────┘
                  ┌────▼────┐
                  │   db    │
                  │ Postgres│
                  └─────────┘
```

| Сервис | Назначение | Технологии |
|---|---|---|
| `gateway` | единая точка входа, проксирование `/api/auth/**`, `/api/nexus/**`, `/api/wiki/**`, авторизация запросов к сервисам через `auth_request`, rate-limit, JSON-логи | nginx |
| `auth-service` | регистрация с подтверждением почты, вход с необязательным вторым фактором, JWT (access + refresh в cookie), пользователи | Go, PostgreSQL |
| `mail-service` | очередь исходящих писем: клиенты (пока только `auth-service`) кладут письмо подписанным HTTP-запросом, воркер доставляет по SMTP с повторами; в проде живёт на отдельном сервере (см. [services/mail-service/README.md](services/mail-service/README.md)) | Go, PostgreSQL |
| `nexus-service` | буфер обмена (clipboards), шаринг файлов по токену (file shares), закладки с группами/тегами (bookmarks), каталоги, задачи, заметки с публичными ссылками (notes) | Go, PostgreSQL |
| `nexus-service-frontend` | UI поверх nexus-service API | React 19, Vite, TypeScript, Zustand, TanStack Query |
| `voice-rooms-service` | голосовые комнаты (2-10 участников): CRUD, вход/выход, серверный mute, вебхуки LiveKit — только dev, этап 1 ТЗ (см. [services/voice-rooms-service/docs/scope.md](services/voice-rooms-service/docs/scope.md)) | Go, PostgreSQL, `livekit-server-sdk-go` |
| `nexus-wiki-service` | приложение «Wiki» по [docs/tz-wiki.md](docs/tz-wiki.md): книги с тремя уровнями доступа (`private`/`internal`/`public`), раздельная публикация книг и страниц, участники, ревизии, поиск, выгрузка книги архивом для Obsidian (см. [services/nexus-wiki-service/docs/scope.md](services/nexus-wiki-service/docs/scope.md)) | Go, PostgreSQL |
| `wiki-frontend` | клиент приложения «Wiki»: список книг, оглавление с деревом, чтение и правка, публикация, настройки доступа, выгрузка | React, Vite |
| `livekit` | self-hosted SFU для voice-rooms-service (медиатранспорт, сигналинг) — только dev | LiveKit Server |
| `mailpit` | перехват исходящей почты — только dev: коды подтверждения видны на <http://localhost:8025> и наружу не уходят | Mailpit |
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

- **Backend:** Go 1.24/1.25/1.26, [golang-migrate](https://github.com/golang-migrate/migrate)
- **Frontend:** React 19, Vite, Bun, Biome
- **БД:** PostgreSQL 16 — один контейнер `db` на все сервисы, каждый в своей базе (auth, nexus, chat, voice-rooms)
- **Медиа:** LiveKit (self-hosted SFU для voice-rooms-service, только dev)
- **Инфраструктура:** Docker Compose, nginx (gateway), Loki/Promtail/Prometheus/Grafana
- **Dev-режим:** hot-reload через [air](https://github.com/air-verse/air) (Go) и Vite dev server (frontend)

## Быстрый старт (запуск в контейнерах)

Для разработки — `docker-compose-dev.yml` (hot-reload через air/Vite, все конфиги смонтированы volume'ами). Для продакшна — отдельный `docker-compose-prod.yml`, см. [раздел «Продакшн»](#продакшн).

### 1. Подготовить окружение

```bash
cp .env.example .env
```

Обязательно замените `JWT_SECRET` на случайную строку от 32 символов — без неё `auth-service` не запустится (`JWT_SECRET is required`).

`LIVEKIT_API_KEY`/`LIVEKIT_API_SECRET` в `.env.example` — фиксированные dev-значения (не секреты), они же прописаны в [docker/livekit/dev.yaml](docker/livekit/dev.yaml): LiveKit не подставляет переменные окружения внутрь своего YAML-конфига, поэтому при смене значений в `.env` файл `dev.yaml` нужно поправить вручную (см. комментарий в нём).

### 2. Поднять весь стек

```bash
docker compose -f docker-compose-dev.yml up -d --build
```

Что при этом происходит:

1. Стартует `db` (Postgres), ждём `service_healthy`.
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
curl http://localhost/wiki/health     # nexus-wiki-service через gateway
```

Frontend — [http://localhost](http://localhost), «Wiki» — [http://localhost/wiki/](http://localhost/wiki/) (отдельный SPA `services/wiki-frontend`, поэтому не в корне), Grafana — [http://localhost:3000](http://localhost:3000) (логин/пароль из `GRAFANA_ADMIN_USER`/`GRAFANA_ADMIN_PASSWORD`, по умолчанию `admin`/`admin`), Prometheus — [http://localhost:9090](http://localhost:9090), MinIO — консоль [http://localhost:9001](http://localhost:9001) и S3 API на `:9000` (логин/пароль из `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`, по умолчанию `minioadmin`/`minioadmin_change_me`) — это единственное файловое хранилище `nexus-service`, без него сервис не поднимется.

### 4. Логи и остановка

```bash
docker compose -f docker-compose-dev.yml logs -f auth-service nexus-service

# остановить, сохранив данные (БД, кэши):
docker compose -f docker-compose-dev.yml down

# остановить и удалить все volume (полный сброс, включая БД):
docker compose -f docker-compose-dev.yml down -v
```

### 5. Доступ с другого устройства по LAN (нужен для голосовых комнат)

`gateway` публикует порты `80`/`443` на все интерфейсы хоста, так что с другого устройства в той же wifi-сети стек открывается по `http://<LAN IP хоста>/` (узнать IP: `hostname -I` или `ip addr`). Для страниц без микрофона (`nexus`, `chat`) этого достаточно — но для голосовых комнат обычного `http://` недостаточно: браузеры (в т.ч. мобильные) считают secure context только `https://` и `localhost`, а без него `navigator.mediaDevices` недоступен и подключение к LiveKit не открывается вообще (см. `docker/nginx/dev/nginx.conf`, `docs/tz-voice-rooms.md`).

Поэтому `gateway` в dev слушает ещё и `443` с локальным TLS-сертификатом (mkcert). Один раз на хосте:

```bash
# Arch: sudo pacman -S mkcert; на других дистрибутивах — см. github.com/FiloSottile/mkcert
cd docker/nginx/certs
mkcert -cert-file dev.pem -key-file dev-key.pem localhost 127.0.0.1 ::1 <LAN IP хоста>
cp "$(mkcert -CAROOT)/rootCA.pem" .
```

Файлы `docker/nginx/certs/*.pem` не коммитятся (`.gitignore`) — генерируются заново на каждой машине. После генерации перезапустите `gateway`, а `LIVEKIT_PUBLIC_WS_URL` в `.env` укажите со схемой `wss://` и LAN IP (см. комментарий в `.env.example`), затем перезапустите `voice-rooms-service`.

С другого устройства (телефона):
1. Зайти на `http://<LAN IP хоста>/dev-root-ca.pem` и скачать/установить сертификат как доверенный корневой (Android: Настройки → Безопасность → Шифрование и учётные данные → Установить сертификат → «ЦС»).
2. Дальше открывать стек по `https://<LAN IP хоста>/` — без этого шага `https://` покажет предупреждение о недоверенном сертификате.

## Продакшн

`docker-compose-prod.yml` — отдельный оркестратор для прод-окружения. Отличия от dev-стека:

- `auth-service`, `nexus-service`, `nexus-service-frontend` собираются из `Dockerfile.prod` (статические бинарники/статическая сборка, без bind-mount исходников и без air/Vite dev server).
- `gateway` слушает `80` и `443`, сам порт `80` отдаёт только ACME-challenge и 301-редирект на `https`; вся остальная маршрутизация (auth/nexus/frontend, rate-limit, блокировка служебных путей) — как в dev, но поверх TLS.
- TLS-сертификат выпускает и продлевает `certbot` (Let's Encrypt, HTTP-01/webroot).
- `db`, `prometheus`/`grafana` публикуются только на `127.0.0.1` (заходить через SSH-туннель, например `ssh -L 5432:localhost:5432 user@host` для Postgres или `ssh -L 3000:localhost:3000 user@host` для Grafana), т.к. своей авторизации перед ними в этом стеке нет.
- `minio` — S3 API не публикуется вообще (доступ только из docker-сети — его читает лишь `nexus-service`), консоль тоже только на `127.0.0.1` через SSH-туннель.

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

### nexus-service / chat-service / voice-rooms-service / nexus-wiki-service (Postgres)

Живут в том же контейнере `db`, что и auth-service — каждый в своей базе (`NEXUS_DB_NAME`/`CHAT_DB_NAME`/`VOICE_ROOMS_DB_NAME`/`NEXUS_WIKI_DB_NAME`, по умолчанию `nexus`/`chat`/`voice_rooms`/`nexus_wiki`; сами базы создаёт init-скрипт [docker/postgres/create-multiple-databases.sh](docker/postgres/create-multiple-databases.sh) при первом старте контейнера). Изоляция между сервисами — на уровне отдельных баз, не пользователей: `POSTGRES_USER`/`POSTGRES_PASSWORD` общие для всех.

Бинарники `nexus-migrate`/`chat-migrate`/`voice-rooms-migrate` поддерживают только применение миграций (`up`); отдельных команд `down`/`version` у них нет. У `nexus-wiki-migrate` свой раннер: он умеет и откат последней миграции (`-down`).

```bash
docker compose -f docker-compose-dev.yml run --rm nexus-migrate
docker compose -f docker-compose-dev.yml run --rm chat-migrate
docker compose -f docker-compose-dev.yml run --rm voice-rooms-migrate
docker compose -f docker-compose-dev.yml run --rm nexus-wiki-migrate
```

**Важно про init-скрипт:** он отрабатывает только при первичной инициализации тома Postgres. Если контейнер `db` уже поднимался раньше, базы сервиса, добавленного позже, в нём нет, и миграция упала бы на `database "nexus_wiki" does not exist`. Поэтому у `nexus-wiki-migrate` есть два флага:

```bash
# завести базу, если её ещё нет (в dev-compose включён по умолчанию)
docker compose -f docker-compose-dev.yml run --rm nexus-wiki-migrate -create-db

# плюс демонстрационная книга docs с парой черновиков — чтобы правило видимости
# было видно сразу; срабатывает, только если книги ещё нет
docker compose -f docker-compose-dev.yml run --rm nexus-wiki-migrate -create-db -seed
```

В проде `-seed` не используется, а базу проще завести один раз руками:

```bash
docker compose -f docker-compose-prod.yml --env-file .env.prod exec db \
  createdb -U "$DB_USER" "$WIKI_DB_NAME"
```

SQL-файлы — в `services/<service>/cmd/migrate/migrations`.

Локально без Docker (нужен доступ к `db` из `.env`):

```bash
cd services/nexus-service
go run ./cmd/migrate -dsn="pgx5://postgres:postgres@localhost:5432/nexus?sslmode=disable"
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
| `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD` | подключение к общему Postgres-контейнеру `db` (`DB_PORT` — ещё и порт на хосте; в dev публикуется наружу, в проде — только на `127.0.0.1`, через SSH-туннель) |
| `AUTH_DB_NAME` | база auth-service внутри `db` |
| `NEXUS_DB_NAME`, `CHAT_DB_NAME`, `VOICE_ROOMS_DB_NAME`, `WIKI_DB_NAME` | имена баз внутри `db` для остальных сервисов (`CHAT_DB_NAME`/`VOICE_ROOMS_DB_NAME` — только dev, в проде эти сервисы не заведены) |
| `WIKI_DEFAULT_ROLE` | роль в пространстве вики для пользователя без явной записи в `memberships`: `editor` (правит любой авторизованный — значение в dev), `viewer` (все читают, правят только те, кому роль выдана явно — значение в проде) или `none` (пространства видны только участникам). Создатель пространства всегда получает `admin` |
| `JWT_SECRET` | обязателен, ≥32 символов, подпись access/refresh токенов |
| `JWT_ACCESS_TTL`, `JWT_REFRESH_TTL` | время жизни токенов |
| `JWT_MFA_TTL` | время жизни токена между вводом пароля и вводом кода второго фактора (не короче `AUTH_CODE_TTL`) |
| `AUTH_CODE_TTL`, `AUTH_CODE_RESEND_COOLDOWN`, `AUTH_CODE_MAX_ATTEMPTS` | одноразовые коды подтверждения почты и второго фактора: срок жизни, пауза между письмами, лимит неверных вводов |
| `MAIL_SERVICE_URL`, `MAIL_CLIENT_ID`, `MAIL_SECRET`, `MAIL_TIMEOUT` | `auth-service` → `mail-service`: письма с кодами уходят в очередь почтовика подписанным запросом. В dev почтовик в стеке (`http://mail-service:8080`), в проде — на отдельном сервере, `MAIL_SERVICE_URL` только `https`, `MAIL_SECRET` совпадает с секретом клиента `auth` в `MAIL_API_KEYS` почтовика |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_TRANSPORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_FROM`, `SMTP_FROM_NAME`, `SMTP_TIMEOUT` | только `mail-service` (в dev): куда он отдаёт письма. По умолчанию — контейнер `mailpit` (`SMTP_TRANSPORT=none`, без логина). В проде SMTP настраивается на почтовом сервере (`services/mail-service/deploy/.env`), у платформы этих переменных нет |
| `MAILPIT_UI_PORT` | только dev: порт веб-интерфейса mailpit на хосте (по умолчанию `8025`) |
| `COOKIE_SECURE`, `COOKIE_DOMAIN`, `COOKIE_PATH_PREFIX` | параметры cookie с токенами (для локальной разработки по http — `COOKIE_SECURE=false`; в проде всегда `true`, задаётся compose-файлом напрямую) |
| `AUTH_SERVICE_NAME`, `AUTH_SERVICE_PORT`, `NEXUS_SERVICE_NAME`, `SERVICE_ENV` | имя/порт/окружение сервисов |
| `LIVEKIT_API_KEY`, `LIVEKIT_API_SECRET` | ключи LiveKit (voice-rooms-service и сам LiveKit); в dev — фиксированные значения, см. выше |
| `LIVEKIT_PUBLIC_WS_URL` | адрес LiveKit, который получает браузер через gateway (по умолчанию `ws://localhost/livekit`) |
| `GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD` | доступ в Grafana (в dev есть дефолты `admin`/`admin`, в проде обязательны) |
| `MINIO_ROOT_USER`, `MINIO_ROOT_PASSWORD`, `MINIO_CONSOLE_PORT`, `MINIO_NEXUS_BUCKET` | учётка, порт консоли и бакет MinIO — единственного файлового хранилища `nexus-service`, обязателен (в dev есть ещё `MINIO_API_PORT` — S3 API наружу; в проде порт наружу не публикуется, а сама учётка обязательна) |
| `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT` | `nexus-service`: Web Push для напоминаний о мероприятиях. Необязательны — без ключей уведомления выключены. Пара ключей генерируется один раз (`npx web-push generate-vapid-keys`); смена ключей отключает все подписанные устройства. `VAPID_SUBJECT` — контакт для push-сервисов, email или https-адрес |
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
│   ├── chat-service/             # Dockerfile.dev / Dockerfile.prod — только dev
│   ├── voice-rooms-service/      # Dockerfile.dev / Dockerfile.prod — только dev
│   ├── nexus-wiki-service/       # Dockerfile.dev / Dockerfile.prod
│   ├── wiki-frontend/            # Dockerfile.dev / Dockerfile.prod
│   ├── livekit/                  # dev.yaml — конфиг self-hosted SFU, только dev
│   ├── loki/ prometheus/ promtail/
│   └── certbot/                  # выпуск/продление TLS-сертификата (прод)
├── services/
│   ├── auth-service/              # Go, cmd/auth-service + cmd/migrate
│   ├── nexus-service/              # Go, cmd/nexus-service + cmd/migrate
│   ├── chat-service/                # Go, cmd/chat-service + cmd/migrate — только dev
│   ├── voice-rooms-service/         # Go, cmd/voice-rooms-service + cmd/migrate — только dev
│   ├── nexus-wiki-service/          # Go, приложение «Wiki» по docs/tz-wiki.md
│   ├── wiki-frontend/               # React + Vite, клиент приложения «Wiki»
│   └── nexus-service-frontend/     # React + Vite, nginx.conf — для прод-образа (Dockerfile.prod)
└── docs/                          # форматы импорта данных
```

Документация по каждому сервису — в его собственном каталоге `docs/` (например, [services/nexus-service/docs/api.md](services/nexus-service/docs/api.md), [services/nexus-service/docs/domain.md](services/nexus-service/docs/domain.md), [services/voice-rooms-service/docs/architecture.md](services/voice-rooms-service/docs/architecture.md), [services/voice-rooms-service/docs/api.md](services/voice-rooms-service/docs/api.md), [services/voice-rooms-service/docs/scope.md](services/voice-rooms-service/docs/scope.md), [services/nexus-wiki-service/docs/architecture.md](services/nexus-wiki-service/docs/architecture.md), [services/nexus-wiki-service/docs/scope.md](services/nexus-wiki-service/docs/scope.md)); ТЗ и контракт приложения «Wiki» — [docs/tz-wiki.md](docs/tz-wiki.md) и [docs/wiki-rest-api.md](docs/wiki-rest-api.md)).
