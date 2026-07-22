#!/bin/sh
set -e

DOMAIN=${DOMAIN:?DOMAIN env var is required}
EMAIL=${CERTBOT_EMAIL:?CERTBOT_EMAIL env var is required}
WEBROOT=/var/www/certbot

# Обратите внимание: наличие /etc/letsencrypt/live/${DOMAIN}/fullchain.pem
# ничего не говорит о том, получен ли уже настоящий сертификат — cert-init
# кладёт туда self-signed placeholder ДО старта этого контейнера (иначе nginx
# не поднимется). Признак настоящего, выпущенного certbot'ом сертификата —
# файл renewal-конфига, который certbot certonly создаёт только сам.
if [ ! -f "/etc/letsencrypt/renewal/${DOMAIN}.conf" ]; then
    echo "[certbot] Obtaining initial certificate for ${DOMAIN}..."
    # убираем self-signed placeholder: иначе certbot решит, что путь занят
    # чужим сертификатом, и выпустит настоящий в live/${DOMAIN}-0001 вместо
    # ожидаемого nginx'ом live/${DOMAIN}
    rm -rf "/etc/letsencrypt/live/${DOMAIN}" "/etc/letsencrypt/archive/${DOMAIN}"
    until certbot certonly \
        --webroot \
        --webroot-path "${WEBROOT}" \
        -d "${DOMAIN}" \
        --email "${EMAIL}" \
        --agree-tos \
        --no-eff-email \
        --non-interactive; do
        echo "[certbot] Failed, retrying in 30s..."
        sleep 30
    done
    echo "[certbot] Certificate obtained."
fi

# Renewal loop — certbot only renews when <30 days remain
while :; do
    sleep 12h
    certbot renew --webroot --webroot-path "${WEBROOT}" --quiet
done
