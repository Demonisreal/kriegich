#!/usr/bin/env bash
# Spielt einen Dump zurück, setzt die neue Epoche und startet erst dann api
#   ./zurueckspielen.sh [--ja] sicherung/<datei>.dump
set -euo pipefail
trap '' HUP
umask 077

ende() { echo "zurueckspielen: $*" >&2; exit 1; }

ja=
if [[ ${1:-} == --ja ]]; then
    ja=1
    shift
fi
dump=$(realpath -e "${1:?Dump fehlt}")
cd "$(dirname "$0")"

sql() { docker compose exec -T db psql -U postgres -v ON_ERROR_STOP=1 -qtA "$@"; }

if [[ -z $ja ]]; then
    read -rp "Alles seit diesem Dump geht verloren. Mit 'zurueck' bestätigen: " antwort
    [[ $antwort == zurueck ]] || ende "nichts geändert"
fi

docker compose exec -T db pg_isready -q ||
    ende "die Datenbank läuft nicht, nichts geändert. Erst 'docker compose start db', sonst nachsehen: docker compose logs db"
docker compose exec -T db pg_restore -f /dev/null <"$dump" || ende "der Dump ist nicht lesbar, nichts geändert"
lief=$(docker compose ps -q api)
docker compose stop api
if ! ./sichern.sh vor-zurueck >/dev/null; then
    [[ -z $lief ]] || docker compose start api || ende "Sicherung fehlgeschlagen, nichts geändert, api startet nicht wieder"
    ende "Sicherung fehlgeschlagen, nichts geändert"
fi
# erst jetzt, eine geänderte compose.yml startet die Datenbank neu
docker compose up -d --wait --wait-timeout 90 db

sql -d postgres -c 'drop database if exists schritt_neu with (force)' -c 'create database schritt_neu owner schritt_app'
docker compose exec -T db pg_restore -U postgres -d schritt_neu --exit-on-error <"$dump"
# ab hier darf api ohne neue Epoche nicht starten, umstellen.sh prüft die Datei
touch new-epoch-offen
sql -d postgres -c 'drop database if exists schritt_alt with (force)' \
    -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'schritt'" \
    -c 'alter database schritt rename to schritt_alt' \
    -c 'alter database schritt_neu rename to schritt' >/dev/null

email=$(sql -d schritt -c "select to_regclass('users') is not null" | grep -qx t && sql -d schritt -c 'select email from users limit 1' || true)
if [[ -n $email ]]; then
    docker compose run --rm -T api schritt-server new-epoch "$email"
else
    echo "Im Dump ist kein Konto, new-epoch entfällt"
fi
rm new-epoch-offen
docker compose up -d --wait --wait-timeout 90 api
echo "zurückgespielt: $(basename "$dump")"
