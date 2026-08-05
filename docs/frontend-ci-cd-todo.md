# Настройка деплоя фронтенда через GitHub Actions — что осталось сделать

Контекст: `services/nexus-service-frontend` — отдельный git-репозиторий
(`github.com/Roman-cpp/nexus-service-frontend`), не подмодуль основного `Nexus`.
Воркфлоу `services/nexus-service-frontend/.github/workflows/prod-pull.yml` уже
готов: по пушу в `main` (или вручную, `workflow_dispatch`) он по SSH заходит на
прод-сервер, обновляет `services/nexus-service-frontend` до `origin/main` и
пересобирает/перезапускает **только** сервис `nexus-service-frontend` из
`docker-compose-prod.yml` — без остановки остального стека.

Уже сделано в проекте:
- [x] `.gitignore` — добавлен `.env.prod` (раньше он не игнорировался и его
      можно было случайно закоммитить вместе с секретами).
- [x] `services/nexus-service-frontend/.github/workflows/prod-pull.yml` —
      рабочий воркфлоу вместо битой заготовки.

## На сервере

- [ ] Убедиться, что `services/nexus-service-frontend` на сервере — отдельный
      git-репозиторий на ветке `main`, с remote `origin` =
      `https://github.com/Roman-cpp/nexus-service-frontend.git`.
- [ ] Определить/создать пользователя, под которым будет заходить CI
      (можно существующего deploy-пользователя):
  - [ ] добавить в группу `docker` (чтобы `docker compose` работал без sudo);
  - [ ] права на запись в `services/nexus-service-frontend`;
  - [ ] доступ на чтение/выполнение в корень проекта (там, где лежит
        `docker-compose-prod.yml` и `.env.prod`).
- [ ] Сгенерировать отдельный SSH-ключ для деплоя (не переиспользовать личный):
      ```
      ssh-keygen -t ed25519 -f deploy_key -C "gh-actions-frontend" -N ""
      ```
- [ ] Публичный ключ (`deploy_key.pub`) — в `~/.ssh/authorized_keys` этого
      пользователя на сервере.
- [ ] Проверить, что SSH-порт доступен из интернета (у раннеров GitHub Actions
      нет фиксированных IP — фильтрация по IP не подойдёт).
- [ ] (опционально, усиление) в `authorized_keys` ограничить ключ через
      `command="...путь до деплой-скрипта...",no-port-forwarding,no-X11-forwarding,no-agent-forwarding`,
      чтобы им нельзя было выполнить произвольную команду на сервере.

## В настройках GitHub-репозитория `nexus-service-frontend`

Settings → Secrets and variables → Actions:

- [ ] Secret `SSH_HOST` — IP/домен сервера.
- [ ] Secret `SSH_USER` — deploy-пользователь.
- [ ] Secret `SSH_PRIVATE_KEY` — приватный ключ (`deploy_key`), сгенерированный
      выше.
- [ ] Secret `SSH_PORT` — опционально, если порт не `22`.
- [ ] Variable `DEPLOY_PATH` — абсолютный путь к корню `Nexus` на сервере
      (там, где `docker-compose-prod.yml`), например `/opt/nexus`.

## Проверка после настройки

- [ ] Запустить воркфлоу вручную (`workflow_dispatch`) и убедиться, что
      деплой проходит без ошибок.
- [ ] Проверить, что обновился именно фронтенд (`docker compose ps`,
      `docker compose logs nexus-service-frontend`), а остальные сервисы не
      перезапускались.
- [ ] Сделать тестовый пуш в `main` и убедиться, что автодеплой срабатывает.

## На будущее (не обязательно сейчас)

- [ ] Такой же pull-деплой для `auth-service` и `nexus-service`, если
      понадобится независимый деплой бэкендов.
- [ ] Задокументировать процесс в README (сейчас там описан только полный
      подъём стека, отдельный CI-деплой фронтенда не упомянут).
