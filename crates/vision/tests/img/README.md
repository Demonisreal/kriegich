# Testbilder

Alle Bilder sind synthetisch, gezeichnet mit ImageMagick 7.1.1-43 durch `erzeugen.sh` (`./erzeugen.sh` erzeugt sie neu, gleiche Bytes bei gleicher ImageMagick-Version). Keine Fotos, keine fremden Bilder.

| Datei | Inhalt |
|---|---|
| `maschine_1.jpg` | gezeichnete Kaffeemaschine mit Tasse, 640×480, leichtes Rauschen |
| `maschine_2.jpg` | dieselbe, um 5° gedreht |
| `maschine_3.jpg` | dieselbe, 12 % größer und verschoben |
| `maschine_4.jpg` | dieselbe, heller (`-modulate 135`) |
| `maschine_test.jpg` | das „Morgenfoto“: kleiner, −3° gedreht, verschoben, dunkler (`-modulate 80`) |
| `pflanze.jpg` | anderer Gegenstand: Topfpflanze vor blauer Wand |
| `regal.jpg` | anderer Gegenstand: Bücherreihe |
| `fremd.jpg` | Plasma-Textur grün/gelb, als fremdes Foto unter den Referenzen |
| `dunkel.jpg` | `maschine_1` fast schwarz (`-modulate 12`), mittlerer Grauwert etwa 18 |
| `exif_6.jpg` | Hochkantbild 480×640 mit rotem Balken oben, quer gespeichert (90° gegen den Uhrzeigersinn) mit EXIF-Orientierung 6; das APP1-Segment schreibt das Skript per `printf` |
