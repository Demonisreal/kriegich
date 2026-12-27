# Herkunft von `bls.tsv`

## Quelle

- Bundeslebensmittelschlüssel (BLS), Version 4.0 – Deutsche Nährstoffdatenbank
- Herausgeber: Max Rubner-Institut, Karlsruhe, 2025
- DOI: https://doi.org/10.25826/Data20251217-134202-0
- Download: https://www.blsdb.de/download (ZIP `BLS_4_0_2025_DE.zip`, Stand laut Server 2026-09-07)
- Datei darin: `BLS_4_0_Daten_2025_DE.xlsx`, SHA-256 `524bbefe25b691f5cb3de7a9f3e27fa2967aebfeabf217d99414ba7806e78c60`
- Abgerufen am 2026-12-22, für die Nährwerte noch einmal am 2026-12-23 (dieselbe Prüfsumme)

## Lizenz

CC BY 4.0, Lizenztext: https://creativecommons.org/licenses/by/4.0/legalcode.de

Wortlaut auf https://www.blsdb.de/download:

> Die Daten des Bundeslebensmittelschlüssels (BLS) stehen als Open Data zur freien Verfügung. Die Nutzung ist unter der Lizenz CC BY 4.0 (Creative Commons Namensnennung 4.0 International) gestattet. Bei Verwendung ist das Max Rubner-Institut als Herausgeber zu nennen.

Wortlaut in `BLS_4_0_Dokumentation_DE.pdf` aus demselben ZIP, Abschnitt 9.3:

> Der BLS 4.0 wird kostenfrei und ohne Lizenzbarrieren bereitgestellt. Die Daten können frei genutzt werden, unter anderem für: Wissenschaftliche Forschung und Lehre, Ernährungsberatung und -planung, App- und Softwareentwicklung, Lebensmittelindustrie und Nährwertkennzeichnung

Der DataCite-Eintrag (https://api.datacite.org/dois/10.25826/Data20251217-134202-0) führt unter `rightsList` "Creative Commons Attribution 4.0 International" (`cc-by-4.0`).

## Namensnennung

Diese Angabe gehört dorthin, wo die App ihre Quellen nennt:

> Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0 — Deutsche Nährstoffdatenbank. Karlsruhe. DOI: 10.25826/Data20251217-134202-0. Lizenz CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). Gekürzt auf Schlüssel, Name, Kilokalorien, Eiweiß, Fett und Kohlenhydrate.

## Änderungen gegenüber dem Original

- Nur die Spalten `BLS Code`, `Lebensmittelbezeichnung`, `ENERCC Energie (Kilokalorien) [kcal/100g]`, `PROT625 Protein (Nx6,25) [g/100g]`, `FAT Fett [g/100g]` und `CHO Kohlenhydrate, verfügbar [g/100g]`, in dieser Reihenfolge
- xlsx in UTF-8-Text mit Tabs umgewandelt, ohne Kopfzeile, nach Schlüssel sortiert
- Doppelte Leerzeichen in zwei Namen zusammengezogen
- Alle 7.140 Lebensmittel übernommen, keines hatte einen leeren kcal-Wert
- `TR` (Spuren) steht auch dort, wo im Original `<LOD`, `<LOQ` oder `<LOD or <LOQ` steht, also zu wenig zum Messen: Eiweiß 23, Fett 25, Kohlenhydrate 0 Zeilen
- `-` heißt wie im Original „kein Wert“ und ist nicht 0: Fett in 3 Zeilen (R172000, R411000, R421300), sonst nirgends

Die Werte gelten je 100 g essbaren Anteil.

## Neu erzeugen

    python3 -I tools/bls_erzeugen.py <Pfad>/BLS_4_0_Daten_2025_DE.xlsx

## `alltag.tsv`

Von Hand zusammengestellt: Alltagswörter und die Schlüssel aus `bls.tsv`, die dafür zuerst erscheinen. Nicht Teil des BLS.

## `tv_genres.tsv`

Von Hand eingetragen: je Zeile eine Laune (`light`, `funny`, `tense`, dazu `not_light` für „nie Leicht“) und ein Genre, deutsch und englisch. Die Schreibweisen sollen denen von TMDb entsprechen, wie Jellyfin sie meist übernimmt. Gegen TMDb oder ein laufendes Jellyfin sind sie nicht geprüft.

## `tmdb_genres.tsv`

Von Hand geschrieben: je Zeile die Nummer eines Genres bei TMDB, der deutsche und der englische Name, nach Nummer sortiert.

Alle 27 Nummern und die deutschen Namen stimmen mit der amtlichen Doku von TMDB überein, gelesen am 2026-12-25: https://developer.themoviedb.org/reference/genre-movie-list und https://developer.themoviedb.org/reference/genre-tv-list. Die englischen Namen sind nur über einen Forumseintrag belegt.
