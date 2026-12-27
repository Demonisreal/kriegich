#!/bin/bash
set -euo pipefail

run() { psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" "$@"; }

run -v db="$POSTGRES_DB" -v pw="$SCHRITT_APP_DB_PASSWORD" <<'SQL'
create role schritt_app login password :'pw';
alter database :"db" owner to schritt_app;
SQL

if [ -n "${SCHRITT_TEST_DB_PASSWORD:-}" ]; then
    run -v pw="$SCHRITT_TEST_DB_PASSWORD" <<'SQL'
create role schritt_test login superuser password :'pw';
SQL
fi
