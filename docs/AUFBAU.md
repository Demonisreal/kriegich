# Wie Kriegich aufgebaut ist

Was die App kann, steht in der [README](../README.md). Hier geht es darum, wie die Teile zusammenarbeiten und wo man etwas findet.

## Überblick

```
Handy                                            eigener Server, freiwillig
┌──────────────────────────────────────┐         ┌──────────────────────────┐
│ Flutter      Seiten, Datenbank       │  HTTPS  │ crates/api   Konto,      │
│    │  app_bridge                     │◄───────►│   Abgleich, Zu zweit, KI │
│ Rust         Regeln, Bildvergleich,  │         │ crates/db    PostgreSQL  │
│    │         Verschlüsselung         │         └────────────┬─────────────┘
│ Kotlin       Wecker, Dienste         │                      │ nur mit eigenem Schlüssel
└──────────────────────────────────────┘                    Claude
```

- **Flutter** zeigt an und speichert. Eine Seite liest aus der Datenbank, gibt die Fakten an Rust und zeichnet, was zurückkommt.
- **Rust** entscheidet. `crates/domain` kennt weder Uhr noch Datenbank noch Netz, alles kommt als Argument herein. Deshalb lässt sich jede Regel mit einer JSON-Datei aus `crates/domain/fixtures` prüfen: Eingabe, erwartetes Ergebnis, ein Satz dazu.
- **Kotlin** macht, was laufen muss, wenn die App zu ist: klingeln, einen Weg aufzeichnen, Stau abfragen.

## Was beim Start passiert

`app/lib/main.dart`, der Reihe nach:

1. Rust laden. Geht das nicht, bleiben Hilfe-Seite und Update erreichbar.
2. App-Sperre, falls eingeschaltet. Vorher wird die Datenbank nicht geöffnet.
3. Schlüssel aus dem Android-Keystore holen und die Datenbank öffnen.
4. Erinnerungen, Wecker und Kochtimer neu stellen, Altes aufräumen.
5. Die Seite „Heute“ zeigen. Ist ein Server eingerichtet, läuft der Abgleich daneben.

## Bereiche

Jeder Bereich hat in den Ordnern denselben Namen. Die Seiten liegen in `app/lib/features/<name>`, die Tabellen in `app/lib/data`, die Regeln in `crates/domain/src/<name>.rs`. Fast alle lassen sich unter „Bereiche“ einzeln abschalten.

| Bereich | Was er macht | Seiten | Regeln |
|---|---|---|---|
| Heute und Aufgaben | was dran ist, Teilschritte, Tagesziel, Pausen | `today`, `tasks`, `light` | `motivation`, `repeat`, `day` |
| Erinnerungen | plant alle Hinweise voraus, lässt Ruhezeiten und Termine frei | `app/lib/notify` | `remind`, `busy`, `late` |
| Wecker | klingelt, bis das richtige Foto da ist | `wake` | `wake`, `crates/vision` |
| Nachweise, Runde | Foto, Notiz, Timer oder Ort zu einer Aufgabe, Aufräumen mit Fotos | `proof`, `round`, `work` | `proof` |
| Haushalt | Räume, Bad, Zimmer umgestalten | `household`, `bath`, `makeover` | `household`, `bath`, `makeover` |
| Pflanzen | gießen nach Gefühl statt nach festem Plan | `plants` | `plants` |
| Essen | Gerichte, Wochenplan, Vorkochen, Kalorien | `food` | `food`, `batch`, `kcal` |
| Einkaufen | Liste nach Gängen, Kassenbons, Preise, Prospekte | `food`, `purchases`, `prices` | `shop`, `receipt`, `prices`, `flyer` |
| Kühlschrank, Vorrat | was da ist, was zuerst weg soll, was dazu passt | `fridge`, `stash` | `fridge`, `stash`, `never` |
| Geld | was fest abgeht, was übrig ist, Sparziele | `money`, `savings` | `money`, `savings` |
| Strom und Heizung | Zählerstände, Verbrauch im Jahr, ob der Abschlag reicht | `energy` | `energy` |
| Auto | tanken, Verbrauch, nächste Hauptuntersuchung | `car` | `car` |
| Losgehen | wann man los muss, mit Wetter und Stau | `trips` | `trip`, `weather` |
| Ausflug, Reise, Karte | Ziele suchen, packen, gelaufene Straßen | `outing`, `journey`, `map` | `outing`, `journey`, `walks` |
| Bergtour, Hütte | Schritte werden zu Höhenmetern, Geschafftes zu einer Hütte | `climb`, `hut`, `scene` | `climb`, `hut` |
| Himmel | was nachts zu sehen ist, ohne Netz gerechnet, nur die Wolken kommen vom Wetter | `sky` | `sky` |
| Kleiderschrank | Outfits nach Wetter und Anlass als Figur, selbst kombinieren, Wäsche | `wardrobe` | `wardrobe` |
| Filmregal | was auf Jellyfin liegt, Vorschläge, Wünsche an Seerr | `tv` | `shelf`, `suggest` |
| Woche, Besuch, Geschenke | planen, was wann vor einem Tag fertig sein muss | `week_plan`, `month`, `visit`, `gifts` | `week`, `visit`, `gifts` |
| Lernen, Ideen | kurze Texte und Vorschläge für freie Zeit | `learn`, `ideas` | `learn`, `ideas` |
| Gesundheit | Schlaf, Medikamente, Vorsorge, Berichte als PDF; anfangs aus | `health`, `sleep`, `meds`, `pulse`, `signs`, `history`, `therapy` | `health`, `meds`, `sleep_plan`, `stats` |
| Hausapotheke | was da ist, wo es liegt, was abgelaufen ist; kommt nicht auf den Server | `cabinet` | `cabinet` |
| Zu zweit | gemeinsame Einkaufsliste über den eigenen Server | `pair` | `pair` |
| Wandanzeige | was auf einem Tablet im Flur stehen könnte, bisher nur als Vorschau | `wall` | `wall` |
| Nachsehen | beantwortet Fragen aus den eigenen Einträgen, auf dem Handy und ohne KI | `ask` | `ask` |

Der Rahmen steckt in `shell` (Leiste, Blätter, gemeinsame Bausteine), `more` (alle Bereiche auf einen Blick), `settings`, `start` (erster Start), `account` (Anmelden am Server), `restore` (Sicherung einspielen) und `help`.

## Datenbank

Eine SQLite-Datei, verschlüsselt mit ChaCha20. Der Schlüssel entsteht beim ersten Start und liegt im Android-Keystore. Fotos liegen als Dateien im Speicher der App, die Tabellen kennen nur den Pfad.

Die Tabellen stehen in `app/lib/data/*_tables.dart`, zusammengesetzt in `db.dart`. Ändert sich etwas daran, steigt die Fassung, und `app/drift_schemas` bekommt eine neue Datei. Eine Fassung, die schon jemand benutzt, wird nicht mehr geändert. `migrate_test.dart` hebt alte Datenbanken aus `app/test/assets/db` auf den neuesten Stand.

Eine Sicherung ist eine Kopie dieser Datei mit eigenem Passwort. Die meisten Fotos sind dabei, nur Nachweisfotos nicht, die würden sie zu groß machen.

## Wecker

Der heikelste Teil, deshalb liegt er fast ganz in Kotlin (`app/android/.../wake`).

1. Dart schreibt den Plan und stellt über Android einen Alarm, der auch im Ruhezustand kommt.
2. Der Plan liegt so, dass ihn das Handy schon vor dem ersten Entsperren lesen kann. Nach einem Neustart werden die Alarme daraus neu gestellt.
3. Beim Klingeln startet ein eigener Dienst mit Ton und Vollbild.
4. Das Kamerabild geht durch ein kleines neuronales Netz, das 1280 Zahlen daraus macht. Liegen sie nah genug an denen der gespeicherten Fotos, ist der Wecker aus.
5. Klappt es mit dem Foto nicht, lässt sich der Wecker nach einer Weile auch so beenden, die Uhrzeit steht auf dem Bildschirm. Für sofort gibt es zwei Notabschaltungen im Monat, dafür muss man drei Sekunden halten.

`PromiseTest.kt` würfelt Abläufe mit Neustart, Verspätung und Uhrumstellung und prüft, dass kein zugesagtes Klingeln ausfällt.

## Was das Handy verlässt

Ohne Server und ohne diese Funktionen geht nichts hinaus.

| Funktion | Wohin | Was |
|---|---|---|
| Wetter | open-meteo.com | Koordinaten, auf eine Stelle hinter dem Komma gerundet, oder der gesuchte Ortsname |
| Stau | verkehr.autobahn.de | die Nummer der Autobahn |
| Barcode | world.openfoodfacts.org | die Nummer auf der Packung |
| Rezept aus einem Link | die Seite selbst | der Aufruf der Seite |
| Filmregal | deine Jellyfin- und Seerr-Adresse | Anmeldung, Abfragen, Wünsche |
| Update | eigene Adresse, nur wenn mit `UPDATE_URL` gebaut | Nachsehen, ob es eine neue Fassung gibt |
| Abgleich, Zu zweit | dein Server | verschlüsselte Pakete |
| Fotos und Vorschläge | dein Server, von dort Claude | siehe unten |

Links zu Google Maps, OpenStreetMap oder Wikipedia öffnen sich erst nach einem Tipp.

### KI

Zwölf Wege in `crates/api/src/ai.rs`: Rezepttext, Essensfoto, Kassenbon, Kleidungsstück, Pflegeetikett, Packung, Pflanze, Outfit-Vorschlag, Outfit-Prüfung, Kühlschrankfoto, Ideen für Gerichte, Prospekt. Die Antwort hat immer eine feste Form und wird danach geprüft. Übernommen wird erst, was man bestätigt.

Der API-Schlüssel liegt nur auf dem Server, nie in der App. Am Tag sind 30 Anfragen erlaubt, dazu 40 für Kleidungsstücke. Ohne Schlüssel antwortet der Server, dass die Erkennung aus ist, und alles geht von Hand.

### Abgleich

`crates/seal` verschlüsselt jede Zeile auf dem Handy mit XChaCha20-Poly1305. Der Server sieht nur eine Nummer, eine Fassung, ein Kennzeichen für die Tabelle und einen Block Bytes. Den Hauptschlüssel gibt es nur auf dem Handy und als Wiederherstellungsschlüssel zum Aufschreiben. Gehen beide verloren, sind die Daten auf dem Server wertlos.

Manches wird gar nicht abgeglichen, zum Beispiel Wecker, gelaufene Wege, Puls und die Gesundheitsakte. Die Liste heißt `deviceTables` in `app/lib/sync/tables.dart`.

Die Einkaufsliste zu zweit hat einen eigenen Schlüssel, den die Einladung mitbringt.

## Etwas ändern

| Ich möchte | Dann |
|---|---|
| eine Regel ändern | `crates/domain/src`, dazu ein Beispiel in `fixtures`, dann `cargo test -p domain` |
| Rust in Dart neu verfügbar machen | Funktion in `crates/app_bridge/src/api`, in `app/` dann `flutter_rust_bridge_codegen generate` |
| eine Tabelle ändern | `app/lib/data`, Fassung erhöhen, `migrate_test.dart` ergänzen |
| Berge oder Ausflugsziele neu erzeugen | `tools/peaks`, `tools/ziele`, Quellen stehen in den `HERKUNFT.md` unter `app/assets` |
