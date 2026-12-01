# Корень CA почтового сервера

Нужен, только если mail-service запущен с `MAIL_TLS_MODE=internal` (сервер без
домена). Каталог монтируется в `auth-service` как `/etc/mail-ca`.

На почтовом сервере, из `services/mail-service/deploy`:

```bash
docker compose exec caddy cat /data/caddy/pki/authorities/local/root.crt > root.crt
```

Файл скопировать сюда как `root.crt`, в `.env.prod` задать
`MAIL_CA_FILE=/etc/mail-ca/root.crt` и перезапустить `auth-service`.

Это публичная часть сертификата, не секрет. Меняется, только если на почтовом
сервере удалён volume `caddy_data`.
