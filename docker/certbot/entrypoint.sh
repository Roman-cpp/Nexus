#!/bin/sh
set -e

DOMAIN=${DOMAIN:?DOMAIN env var is required}
EMAIL=${CERTBOT_EMAIL:?CERTBOT_EMAIL env var is required}
WEBROOT=/var/www/certbot

# Obtain initial certificate if not yet present
if [ ! -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
    echo "[certbot] Obtaining initial certificate for ${DOMAIN}..."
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
