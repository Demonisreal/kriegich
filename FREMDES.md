# Fremdes Material

Diese Dinge stammen nicht vom Urheber des Codes oder beruhen auf fremden Daten. Für sie gelten die hier genannten Bedingungen. Ein Vorbehalt „alle Rechte vorbehalten“ für den eigenen Code erfasst sie nicht.

Stand: 27.12.2026

## Fotos

| Was | Wo | Von wem | Lizenz |
|---|---|---|---|
| Fotos in den Seitenköpfen (ohne `32.webp`) | `app/assets/heads/` | je Foto in [HERKUNFT.md](app/assets/heads/HERKUNFT.md) | [Unsplash-Lizenz](https://unsplash.com/license) |
| `32.webp` | `app/assets/heads/` | Jeffrey Workman, [Wikimedia Commons](https://commons.wikimedia.org/wiki/File:Peaceful_waterfall_(Unsplash).jpg) | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) |
| Wetterfotos | `app/assets/weather/` | je Foto in [HERKUNFT.md](app/assets/weather/HERKUNFT.md) | [Unsplash-Lizenz](https://unsplash.com/license) |
| Bergfotos, zugeschnitten und verkleinert | `app/assets/peaks/*.webp` | Wikimedia Commons; Urheber, Titel und Quelle je Foto in [HERKUNFT.md](app/assets/peaks/HERKUNFT.md) | je Foto CC0, CC BY oder CC BY-SA, Link in [HERKUNFT.md](app/assets/peaks/HERKUNFT.md) |

Jedes bearbeitete Bergfoto steht unter derselben Lizenz wie sein Original.

Die Unsplash-Fotos sind nicht frei von Bedingungen. Die [Nutzungsbedingungen von Unsplash](https://unsplash.com/terms) erlauben Herunterladen, Kopieren, Ändern und Weitergeben, aber:

> this license does not include the right to compile images from Unsplash to replicate a similar or competing service.

Unverändert verkauft werden dürfen die Fotos ebenfalls nicht.

## Schrift

| Was | Wo | Von wem | Lizenz |
|---|---|---|---|
| Figtree | `app/assets/fonts/` | Copyright 2022 The Figtree Project Authors (https://github.com/erikdkennedy/figtree) | [SIL Open Font License 1.1](app/assets/fonts/OFL.txt) |

Die Schrift darf nicht für sich allein verkauft werden und bleibt vollständig unter der OFL.

## Karten- und Geländedaten

| Was | Wo | Von wem | Lizenz |
|---|---|---|---|
| Ausflugsziele, abgeleitete Datenbank | `app/assets/outing/ziele.txt` | © [OpenStreetMap-Mitwirkende](https://www.openstreetmap.org/copyright), Auszüge von Geofabrik | [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) |
| Q-Nummern und Artikeltitel darin | `app/assets/outing/ziele.txt` | Datenbankauszüge der deutschen Wikipedia, siehe [HERKUNFT.md](app/assets/outing/HERKUNFT.md) | kein Artikeltext, keine Bilder übernommen |
| Wege in den Reliefs | `app/assets/peaks/relief-*.json` | © [OpenStreetMap-Mitwirkende](https://www.openstreetmap.org/copyright) | [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) |
| Gelände in den Reliefs | `app/assets/peaks/relief-*.json` | Copernicus WorldDEM-30 | [Lizenz für Copernicus WorldDEM-30](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Data/DEM/resources/license/License-COPDEM-30.pdf) |
| Zeiten der Finsternisse | `crates/domain/src/sky.rs` | Eclipse Predictions by Fred Espenak, NASA's GSFC | frei nutzbar mit Namensnennung |
| Höhenangaben | `app/assets/peaks/peaks.json` | Wikidata, Abweichungen in [HERKUNFT.md](app/assets/peaks/HERKUNFT.md) | [CC0](https://www.wikidata.org/wiki/Wikidata:Licensing) |

`ziele.txt` und die Wege bleiben unter der ODbL. Wer sie weitergibt oder daraus eine geänderte Datenbank öffentlich nutzt, muss die ODbL einhalten.

Pflichtsätze zum Gelände:

> produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved

> The organisations in charge of the Copernicus programme by law or by delegation do not incur any liability for any use of the Copernicus WorldDEM-30.

Wer die Reliefs weitergibt, ist an dieselben Pflichten gebunden.

## Lebensmittel und Filme

| Was | Wo | Von wem | Lizenz |
|---|---|---|---|
| Nährwerte, gekürzt und in Text umgewandelt | `crates/domain/data/bls.tsv` | Max Rubner-Institut | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| Nummern und deutsche Namen der Genres | `crates/domain/data/tmdb_genres.tsv` | [TMDB](https://www.themoviedb.org/) | [Bedingungen der TMDB-API](https://www.themoviedb.org/api-terms-of-use) |

Namensnennung zum Bundeslebensmittelschlüssel:

> Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0 — Deutsche Nährstoffdatenbank. Karlsruhe. DOI: 10.25826/Data20251217-134202-0. Lizenz CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). Gekürzt auf Schlüssel, Name, Kilokalorien, Eiweiß, Fett und Kohlenhydrate.

Änderungen im Einzelnen: [HERKUNFT.md](crates/domain/data/HERKUNFT.md).

Das Logo von TMDB liegt nicht bei, `app/assets/tmdb/logo.png` ist ein Platzhalter. Wer die App mit TMDB betreibt, braucht das echte von [themoviedb.org](https://www.themoviedb.org/about/logos-attribution).

Hinweis zu TMDB:

> This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB.

## Modell und fremder Code

| Was | Wo | Von wem | Lizenz |
|---|---|---|---|
| MobileNetV2, unverändert | `app/assets/models/mnv2-1.onnx` | [ONNX Model Zoo](https://github.com/onnx/models), Angaben in [crates/vision/README.md](crates/vision/README.md) | [Apache 2.0](app/assets/models/mnv2-1.LICENSE) |
| Cargokit | `app/rust_builder/cargokit/` | Copyright 2022 Matej Knopp | [MIT und Apache 2.0](app/rust_builder/cargokit/LICENSE) |
| Gerüst und erzeugte Bindungen von flutter_rust_bridge | `app/rust_builder/`, Dateien `frb_generated*` | [fzyzcjy](https://github.com/fzyzcjy/flutter_rust_bridge) | MIT, Text unten |

MIT-Lizenz zu flutter_rust_bridge:

```
Copyright (c) 2021 fzyzcjy

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Bildschirmfotos

Die Bilder in `docs/bilder/` zeigen die App und darin Material von oben. Für dieses Material gelten dieselben Bedingungen.

| Bild | Darin |
|---|---|
| `bergfotos.webp` | [`watzmann-1930.webp`, `watzmann-1300.webp`, `watzmann-670.webp`](app/assets/peaks/HERKUNFT.md): Gernerillo ([CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)), Bbb ([CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/)), Elisabeth Schittenhelm ([CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)); zugeschnitten |
| `bergtour.webp` | Relief: © OpenStreetMap-Mitwirkende, ODbL; Gelände mit den Copernicus-Sätzen oben. Kopfbild von Unsplash |
| `ausflug.webp` | Ziele: © OpenStreetMap-Mitwirkende, ODbL |
| `filmregal.webp` | Kopfbild von Unsplash |
| `heute.webp`, `heute-dunkel.webp` | Foto auf der Tageskarte von Unsplash |

Die Schrift in allen Bildern ist Figtree.

## Nachgeschlagene Angaben

Quellen zu einzelnen Angaben, die die App nennt:

- Pflanzen: [app/assets/plants/HERKUNFT.md](app/assets/plants/HERKUNFT.md)
- Medikamente: [app/assets/meds/HERKUNFT.md](app/assets/meds/HERKUNFT.md)
- Giftnotruf: [app/assets/help/HERKUNFT.md](app/assets/help/HERKUNFT.md)
- Wissensstücke: [app/assets/learn/HERKUNFT.md](app/assets/learn/HERKUNFT.md)

Pakete, die beim Bauen über Cargo, pub und Gradle geladen werden, liegen nicht in diesem Repo.
