#!/bin/sh
# Erzeugt die Testbilder neu, braucht ImageMagick 7 (magick).
set -e
cd "$(dirname "$0")"

maschine() {
    magick -size 640x480 gradient:'#d8cfc0'-'#a08c74' \
        -fill '#6b4a2b' -draw 'rectangle 0,400 639,479' \
        -fill '#2b2b2b' -draw 'roundrectangle 220,110 420,400 14,14' \
        -fill '#b8bcc0' -draw 'rectangle 250,140 390,200' \
        -fill '#e03020' -draw 'circle 280,170 291,170' \
        -fill '#30a040' -draw 'circle 320,170 331,170' \
        -fill '#101010' -draw 'rectangle 290,230 350,260' \
        -fill '#f4f4f0' -draw 'roundrectangle 285,310 355,385 8,8' \
        -fill '#f4f4f0' -draw 'ellipse 362,345 16,20 0,360' \
        -fill '#3a2414' -draw 'ellipse 320,316 30,6 0,360' \
        -virtual-pixel edge "$@" -seed 7 -attenuate 0.4 +noise Gaussian -quality 92 "$OUT"
}

OUT=maschine_1.jpg maschine
OUT=maschine_2.jpg maschine -distort SRT 5
OUT=maschine_3.jpg maschine -distort SRT '320,240 1.12 0 345,255'
OUT=maschine_4.jpg maschine -modulate 135
OUT=maschine_test.jpg maschine -distort SRT '320,240 0.94 -3 300,232' -modulate 80

magick -size 640x480 gradient:'#7fa6c8'-'#4a6f92' \
    -fill '#8a4b2a' -draw 'polygon 250,330 390,330 370,460 270,460' \
    -fill '#2f8a3a' -draw 'ellipse 320,240 40,110 0,360' \
    -fill '#3fa24a' -draw 'ellipse 260,250 30,90 0,360' -draw 'ellipse 380,250 30,90 0,360' \
    -fill '#246b2d' -draw 'ellipse 220,290 22,60 0,360' -draw 'ellipse 420,290 22,60 0,360' \
    -seed 7 -attenuate 0.4 +noise Gaussian -quality 92 pflanze.jpg

magick -size 640x480 xc:'#f2f0ea' \
    -fill '#c0392b' -draw 'rectangle 60,60 110,420' \
    -fill '#2471a3' -draw 'rectangle 115,100 150,420' \
    -fill '#f1c40f' -draw 'rectangle 155,40 215,420' \
    -fill '#7d3c98' -draw 'rectangle 220,90 260,420' \
    -fill '#17a589' -draw 'rectangle 265,70 330,420' \
    -fill '#ba4a00' -draw 'rectangle 335,120 370,420' \
    -fill '#1b2631' -draw 'rectangle 375,50 440,420' \
    -fill '#d35400' -draw 'rectangle 445,80 500,420' \
    -fill '#5d4037' -draw 'rectangle 40,420 600,450' \
    -seed 7 -attenuate 0.4 +noise Gaussian -quality 92 regal.jpg

OUT=dunkel.jpg maschine -modulate 12

magick -seed 3 -size 640x480 plasma:green-yellow -quality 92 fremd.jpg

# Hochkant mit rotem Balken oben, gespeichert quer mit EXIF-Orientierung 6 (90° im Uhrzeigersinn drehen)
magick -size 480x640 xc:'#e8e8e8' -fill '#e01010' -draw 'rectangle 0,0 479,90' \
    -fill '#202020' -draw 'circle 240,380 240,300' -rotate -90 -quality 92 quer.jpg
{
    head -c 2 quer.jpg
    printf '\377\341\000\042Exif\000\000MM\000\052\000\000\000\010\000\001\001\022\000\003\000\000\000\001\000\006\000\000\000\000\000\000'
    tail -c +3 quer.jpg
} > exif_6.jpg
rm quer.jpg
