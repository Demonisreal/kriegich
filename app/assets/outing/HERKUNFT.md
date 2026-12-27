# Ausflugsziele

`ziele.txt` entsteht am PC mit `tools/ziele`. Von Hand wird darin nichts geändert, Fehlgriffe kommen in `tools/ziele/weglassen.txt`.

| Quelle | Stand | Was davon in der Datei steht |
|---|---|---|
| OpenStreetMap, Auszüge von https://download.geofabrik.de | 24.12.2026 | Name, Art, Ort, Eintritt, Zeiten, Webseite, Rundwege |
| `dewiki-latest-page.sql.gz` und `dewiki-latest-page_props.sql.gz` von https://dumps.wikimedia.org/dewiki/latest/ | 02.12.2026 | Q-Nummer und Titel des Artikels. Länge und „hat ein Bild“ bestimmen die Güte. Kein Text, kein Bild |

© OpenStreetMap-Mitwirkende. Die Datei ist eine abgeleitete Datenbank und steht unter der [ODbL 1.0](https://opendatacommons.org/licenses/odbl/). Wer die App bekommt, darf die Datei verlangen und unter derselben Lizenz weitergeben.

4150 Ziele, 612 kB: 3618 in Deutschland, 532 bis etwa 50 km dahinter (CH 226, AT 142, FR 56, CZ 41, NL 25, PL 15, LU 11, BE 10, DK 6).

## Neu bauen

Die beiden Listen lädt man im Browser. Die Namen der 38 Länder und Regionen stehen in `tools/ziele/src/region.rs` und heißen wie bei Geofabrik.

```
ziele artikel dewiki-latest-page.sql.gz dewiki-latest-page_props.sql.gz artikel.tsv
ziele land hessen hessen-latest.osm.pbf artikel.tsv laender/     # je Region, danach den Auszug löschen
ziele datei laender/ app/assets/outing/ziele.txt
```
