#!/usr/bin/env bash
# Sichert die Datenbank nach sicherung/, je Art bleiben 14 Stände
#   ./sichern.sh [nacht|vor-update|vor-zurueck]
set -euo pipefail
cd "$(dirname "$0")"
umask 077

art=${1:-nacht}
mkdir -p sicherung
ziel=sicherung/$art-$(date +%Y%m%d-%H%M%S).dump

if ! docker compose exec -T db pg_dump -U postgres -Fc schritt >"$ziel.part"; then
    rm -f "$ziel.part"
    echo "sichern: pg_dump ist abgebrochen" >&2
    exit 1
fi
# liest den ganzen Dump, so fällt auch ein abgeschnittener auf
if ! docker compose exec -T db pg_restore -f /dev/null <"$ziel.part"; then
    rm -f "$ziel.part"
    echo "sichern: der Dump ist nicht lesbar" >&2
    exit 1
fi
mv "$ziel.part" "$ziel"
find sicherung -name "$art-*.dump" | sort | head -n -14 | xargs -r rm --
echo "$ziel"
