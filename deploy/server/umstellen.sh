#!/usr/bin/env bash
# Läuft auf dem Server: stellt api auf das übergebene Image um und geht bei Misserfolg zurück
#   ./umstellen.sh schritt-server:<stand>
set -euo pipefail
# bricht die ssh-Verbindung ab, läuft die Umstellung trotzdem zu Ende
trap '' HUP
cd "$(dirname "$0")"
umask 077

ende() { echo "umstellen: $*" >&2; exit 1; }
zufall() { od -An -tx1 -N32 /dev/urandom | tr -d ' \n'; }
lesen() { sed -n "s/^$1=//p" .env; }
setzen() {
    { grep -v "^$1=" .env || true; printf '%s=%s\n' "$1" "$2"; } >.env.neu
    mv .env.neu .env
}
starten() { docker compose up -d --wait --wait-timeout 90 --force-recreate --no-deps api; }
schema() {
    local sql="select count(*) from _sqlx_migrations"
    docker compose exec -T db psql -U postgres -d schritt -qtAc "$sql" 2>/dev/null || echo 0
}

neu=${1:?Image fehlt}
docker image inspect "$neu" >/dev/null 2>&1 || ende "$neu ist nicht geladen"
[[ ! -e new-epoch-offen ]] || ende "ein Zurückspielen ist nicht fertig, erst ./zurueckspielen.sh zu Ende bringen"

volume=${COMPOSE_PROJECT_NAME:-schritt-server}_dbdaten
if [[ ! -f .env ]]; then
    if docker volume inspect "$volume" >/dev/null 2>&1; then
        ende "die Datenbank gibt es schon, aber .env fehlt. .env zurückholen, neue Passwörter passen nicht"
    fi
    app_pw=$(zufall)
    cat >.env <<ENV
COMPOSE_FILE=compose.yml
SCHRITT_IMAGE=
POSTGRES_PASSWORD=$(zufall)
SCHRITT_APP_DB_PASSWORD=$app_pw
DATABASE_URL=postgres://schritt_app:$app_pw@db:5432/schritt
SCHRITT_SECRET_KEY=$(zufall)
SCHRITT_IP_HEADER=x-real-ip
SCHRITT_CLAUDE_MODEL=
SCHRITT_PASSKEY_DOMAIN=
SCHRITT_APP_CERT=
RUST_LOG=info
ENV
fi

alt=$(lesen SCHRITT_IMAGE)
if docker volume inspect "$volume" >/dev/null 2>&1; then
    docker compose exec -T db pg_isready -q ||
        ende "die Datenbank läuft nicht, nichts geändert. Erst 'docker compose start db', sonst nachsehen: docker compose logs db"
else
    [[ -n $alt ]] || setzen SCHRITT_IMAGE "$neu"
    docker compose up -d --wait --wait-timeout 90 db
fi

lief=$(docker compose ps -q api)
docker compose stop api
if ! dump=$(./sichern.sh vor-update); then
    [[ -z $lief ]] || docker compose start api || ende "Sicherung fehlgeschlagen, nichts umgestellt, api startet nicht wieder"
    ende "Sicherung fehlgeschlagen, nichts umgestellt"
fi
vorher=$(schema)

if [[ -f secrets/claude_key ]]; then
    setzen COMPOSE_FILE compose.yml:compose.ki.yml
else
    setzen COMPOSE_FILE compose.yml
fi
# erst jetzt, eine geänderte compose.yml startet die Datenbank neu
docker compose up -d --wait --wait-timeout 90 db || ende "die Datenbank startet nicht, api steht. Gesichert ist $dump"
setzen SCHRITT_IMAGE "$neu"

if ! starten; then
    docker compose logs --no-log-prefix --tail 20 api >&2 || true
    docker compose stop api
    [[ -n $alt && $alt != "$neu" ]] || ende "$neu startet nicht, es gibt kein früheres Image, api steht"
    setzen SCHRITT_IMAGE "$alt"
    # das alte Image startet nicht, wenn die Datenbank schon Migrationen des neuen hat
    if [[ $(schema) != "$vorher" ]]; then
        ./zurueckspielen.sh --ja "$dump" || ende "Zurückspielen von $dump fehlgeschlagen, api steht"
    else
        starten || ende "auch $alt startet nicht, api steht"
    fi
    ende "$neu startet nicht, $alt läuft wieder"
fi

docker images --format '{{.Repository}}:{{.Tag}}' schritt-server | grep -vxF -e "$neu" -e "${alt:-$neu}" |
    xargs -r docker rmi >/dev/null || true

eintrag="15 3 * * * $PWD/sichern.sh >>$PWD/sicherung.log 2>&1"
if bisher=$(LC_ALL=C crontab -l 2>&1) || { [[ $bisher == *"no crontab"* ]] && bisher=; }; then
    grep -qF "$PWD/sichern.sh" <<<"$bisher" || printf '%s\n' ${bisher:+"$bisher"} "$eintrag" | crontab -
else
    echo "umstellen: crontab nicht nutzbar, die nächtliche Sicherung fehlt: $eintrag" >&2
fi
echo "läuft: $neu"
