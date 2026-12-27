#!/usr/bin/env bash
# Alles, was außer den Flutter-Tests vor einer Auslieferung grün sein muss.
#   tools/pruefen.sh app      Rust-Regeln, clippy, flutter analyze, Kotlin
#   tools/pruefen.sh server   Server-Tests gegen eine Wegwerf-Datenbank
set -euo pipefail

cd "$(dirname "$0")/.."
# mit einem „leise“ im PATH laufen die schweren Befehle gedrosselt
leise=$(command -v leise || true)

case ${1:-} in
app)
    regeln=(-p domain -p seal -p vision -p api_types -p app_bridge)
    $leise cargo test -q "${regeln[@]}"
    $leise cargo clippy -q "${regeln[@]}" --all-targets -- -D warnings
    (cd app && $leise flutter analyze)
    # in einem frischen Klon fehlt gradlew
    [[ -x app/android/gradlew ]] || (cd app && $leise flutter build apk --config-only)
    (cd app/android && $leise ./gradlew -q :app:testDebugUnitTest)
    ;;
server)
    db=schritt-pruefen-$$
    SCHRITT_TEST_DB_PASSWORD=$(openssl rand -hex 16)
    SCHRITT_APP_DB_PASSWORD=$(openssl rand -hex 16)
    POSTGRES_PASSWORD=$(openssl rand -hex 16)
    export SCHRITT_TEST_DB_PASSWORD SCHRITT_APP_DB_PASSWORD POSTGRES_PASSWORD
    trap 'docker rm -fv "$db" >/dev/null' EXIT
    docker run -d --name "$db" -e POSTGRES_DB=schritt -e POSTGRES_PASSWORD -e SCHRITT_APP_DB_PASSWORD -e SCHRITT_TEST_DB_PASSWORD \
        -v "$PWD/crates/db/init:/docker-entrypoint-initdb.d:ro" -p 127.0.0.1::5432 --memory 512m \
        "$(sed -n 's/^ *image: \(postgres:.*\)/\1/p' deploy/server/compose.yml)" >/dev/null
    # beim ersten Start läuft Postgres kurz nur am Socket, darum -h
    for _ in {1..60}; do
        docker exec "$db" pg_isready -q -h 127.0.0.1 -U schritt_test -d schritt && break
        sleep 1
    done
    export DATABASE_URL="postgres://schritt_test:$SCHRITT_TEST_DB_PASSWORD@$(docker port "$db" 5432/tcp)/schritt"
    $leise cargo test -q -p api -p db --features api/pg
    $leise cargo clippy -q -p api -p db --all-targets --features api/pg -- -D warnings
    ;;
*)
    echo "pruefen: app oder server" >&2
    exit 1
    ;;
esac
echo "$1 geprüft"
