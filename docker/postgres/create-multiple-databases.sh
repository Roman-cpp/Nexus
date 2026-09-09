#!/bin/sh
# Официальный образ postgres создаёт из коробки только один POSTGRES_DB —
# для нескольких баз в одном контейнере нужен свой init-скрипт. Выполняется
# один раз, при первой инициализации пустого volume'а (docker-entrypoint.sh
# сам решает, когда это делать).
set -e

if [ -z "$POSTGRES_MULTIPLE_DATABASES" ]; then
	exit 0
fi

echo "create-multiple-databases: $POSTGRES_MULTIPLE_DATABASES"

OLD_IFS=$IFS
IFS=','
for db in $POSTGRES_MULTIPLE_DATABASES; do
	echo "  -> $db"
	createdb --username "$POSTGRES_USER" --owner "$POSTGRES_USER" "$db"
done
IFS=$OLD_IFS
