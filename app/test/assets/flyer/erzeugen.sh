#!/bin/sh
# Zeichnet die Bildschirmfotos neu, braucht ImageMagick 7 (magick). Laden und Preise sind erfunden.
set -e
cd "$(dirname "$0")"
FETT=../../../assets/fonts/Figtree-ExtraBold.ttf
NORMAL=../../../assets/fonts/Figtree-Medium.ttf

karte() {
    printf '%s\n' "-fill white -draw 'roundrectangle $1,$2 $(($1 + 324)),$(($2 + 390)) 12,12' \
        -fill '$5' -draw 'roundrectangle $(($1 + 62)),$(($2 + 30)) $(($1 + 262)),$(($2 + 210)) 24,24' \
        -font $NORMAL -fill '#222' -pointsize 30 -annotate +$(($1 + 20))+$(($2 + 262)) '$3' \
        -font $FETT -fill '#1F6B3A' -pointsize 72 -annotate +$(($1 + 20))+$(($2 + 352)) '$4'"
}

seite() {
    y=220
    karten=
    while [ $((y + 1220)) -le "$1" ]; do
        karten="$karten $(karte 24 $y Butter 1,49 '#E8C96A') $(karte 372 $y 'Gouda jung' 1,29 '#E0A93C')"
        karten="$karten $(karte 24 $((y + 410)) Tomaten 1,99 '#C8442F') $(karte 372 $((y + 410)) Haferflocken 0,89 '#C9A67A')"
        karten="$karten $(karte 24 $((y + 820)) Joghurt 0,59 '#DCE4EC') $(karte 372 $((y + 820)) Kaffee 4,79 '#6B4A35')"
        y=$((y + 1230))
    done
    eval "magick -size 720x$1 'xc:#F4F1E6' -fill '#1F6B3A' -draw 'rectangle 0,56 720,190' \
        -font $FETT -fill white -pointsize 58 -annotate +32+145 Marktkorb \
        -font $NORMAL -pointsize 28 -annotate +400+140 '28.12. bis 02.01.' -fill '#222' -annotate +20+40 09:41 \
        $karten -strip -quality 80 $2"
}

seite 1560 seite.jpg
seite 4320 lang.jpg
# 1:7, länger nimmt die App nicht
magick -size 200x1400 'xc:#F4F1E6' -strip -quality 60 zu-lang.jpg
