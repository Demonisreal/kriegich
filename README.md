# Kriegich

Eine Android-App für den ganzen Alltag: aufstehen, Haushalt, kochen, einkaufen, rausgehen. Sie läuft ohne Konto und ohne Netz auf dem Handy. Wer möchte, stellt sich einen eigenen Server dazu.

<p>
  <img src="docs/bilder/wecker-klingelt.webp" width="200" alt="Der Wecker klingelt und sucht die Kaffeemaschine">
  <img src="docs/bilder/heute.webp" width="200" alt="Die Seite Heute mit drei Aufgaben">
  <img src="docs/bilder/kuehlschrank.webp" width="200" alt="Was im Kühlschrank ist und zuerst weg soll">
  <img src="docs/bilder/bergtour.webp" width="200" alt="Der Mount Everest als Relief mit Weg und eigenem Punkt">
</p>

Alle Einträge auf den Bildern sind erfunden.

## Was sie kann

### Wecker, der erst nach einem Foto ausgeht

Du fotografierst einmal etwas in der Wohnung, zum Beispiel die Kaffeemaschine. Morgens klingelt es, bis du sie wieder vor der Kamera hast. Den Vergleich rechnet ein kleines Bildmodell auf dem Handy, die Fotos verlassen es nicht. Die Weckzeit steht als Alarm im System, es klingelt also auch, wenn die App zu ist oder das Handy neu gestartet hat.

### Essen und Einkaufen

<p>
  <img src="docs/bilder/angebote.webp" width="200" alt="Einkaufsliste mit Angeboten aus einem Prospekt">
</p>

- Kühlschrank öffnen, antippen oder fotografieren, was da ist, und Gerichte dazu bekommen
- Einkaufsliste nach Gängen, Kassenbons einlesen, Preise zwischen Läden vergleichen
- Prospekt als Bildschirmfoto einlesen: An der Liste steht, was im Angebot ist, wo und bis wann
- Vorkochen für mehrere Tage mit einem Ablauf, der alles gleichzeitig fertig werden lässt

### Rausgehen

<p>
  <img src="docs/bilder/bergfotos.webp" width="200" alt="Fotos vom Weg auf den Watzmann">
  <img src="docs/bilder/huette.webp" width="200" alt="Eine Holzhütte im Schnee">
  <img src="docs/bilder/ausflug.webp" width="200" alt="Zwei Ausflugsziele mit Fahrzeit">
</p>

- **Bergtour:** Die Schritte vom Tag bringen dich einen echten Berg hinauf, 44 stehen zur Wahl, jeder mit Fotos vom Weg. Das Relief ist aus Höhendaten gerechnet und lässt sich drehen.
- **Ausflug:** rund 4000 Ziele in Deutschland und kurz dahinter, gesucht nach Kraft, Geld und Fahrzeit
- **Losgehen:** rechnet rückwärts, wann du los musst, und meldet Stau auf der Autobahn
- **Himmel heute Nacht:** welche Planeten und Sterne zu sehen sind und wo du hinschaust, gerechnet für deinen Ort, dazu Wolken und Finsternisse

### Zuhause und Freizeit

<p>
  <img src="docs/bilder/zimmer.webp" width="200" alt="Ein Vorschlag, das Sofa umzustellen, mit vier Schritten">
  <img src="docs/bilder/filmregal.webp" width="200" alt="Filmregal mit Filtern und erfundenen Plakaten">
  <img src="docs/bilder/heute-dunkel.webp" width="200" alt="Die Seite Heute im dunklen Design">
</p>

- Haushalt Raum für Raum, Aufräumen in Runden, Pflanzen, Auto, Geschenke
- Kleiderschrank: fertige Outfits als Figur, passend zu Wetter und Anlass, oder selbst durchwischen, bis es passt
- Strom und Heizung: ab und zu den Zählerstand eintragen und sehen, ob der Abschlag reicht
- eine Einkaufsliste zu zweit, verschlüsselt über den eigenen Server
- Filmregal für Jellyfin mit Vorschlägen, Wünsche gehen an Seerr
- eine Hütte am Berg, die mit dem wächst, was du im Alltag schaffst

Dazu kommt auf Wunsch, was man sonst so festhält: Schlaf, Medikamente, Impfungen. Das ist anfangs aus und lässt sich unter „Bereiche“ einschalten. Was du nicht brauchst, schaltest du dort ab.

## Wie sie gebaut ist

| Teil | Technik | Aufgabe |
|---|---|---|
| `app/` | Flutter | Oberfläche und Datenbank (SQLite, verschlüsselt) |
| `app/android/` | Kotlin | Wecker, Kamera, Wegaufnahme, Health Connect |
| `crates/domain/` | Rust | alle Regeln als reine Funktionen, geprüft an rund 3300 Beispieldateien |
| `crates/vision/` | Rust | Bildvergleich für den Wecker |
| `crates/seal/` | Rust | Verschlüsselung für den Abgleich |
| `crates/app_bridge/` | Rust | Brücke zwischen Dart und Rust |
| `crates/api/`, `crates/db/` | Rust, PostgreSQL | der Server, freiwillig |
| `tools/` | Python, Rust | erzeugt Berge, Ausflugsziele und Karten aus offenen Daten |

Wie die Teile zusammenarbeiten, wo welcher Bereich liegt und was das Handy verlässt, steht in [docs/AUFBAU.md](docs/AUFBAU.md).

Einiges, was dabei länger gedauert hat:

- **Der Wecker muss klingeln.** Android beendet Prozesse, das Handy startet neu, die Uhr wird umgestellt. Ein Test würfelt solche Abläufe und prüft, dass kein versprochenes Klingeln ausfällt.
- **Der Server kann keine Einträge lesen.** Sie werden auf dem Handy verschlüsselt, der Server sortiert nur Pakete. Offen gehen nur die KI-Funktionen über ihn an Claude: Fotos, Rezepte, die Listen für Ideen zu Gerichten und Kleidung.
- **Berge ohne Karten-Dienst.** Höhendaten und Wege werden am PC auf rund 30 Kilobyte je Berg gebracht, das Handy zeichnet sie selbst.
- **Regeln nur an einer Stelle.** Ob ein Tag zählt oder ein Gericht passt, entscheidet Rust, für App und Server gleich.

## Selbst bauen

Gebraucht werden Flutter 3.50, Rust 1.100 mit den Android-Zielen, das Android SDK 37 und JDK 17 oder neuer.

```sh
cp app/build.example.json app/build.json
cd app
flutter build apk --dart-define-from-file=build.json
```

Ohne eigenen Schlüssel wird die App mit dem Debug-Schlüssel signiert. Zum Ausprobieren reicht das, ein eigener wird in `~/.config/schritt/key.properties` gesucht.

In `app/build.json` trägst du deine eigenen Adressen ein. Leer lassen geht auch, dann fehlt nur, was einen Server braucht.

| Eintrag | Wofür |
|---|---|
| `SCHRITT_SERVER` | dein Server für Abgleich, „Zu zweit“ und das Lesen von Fotos |
| `JELLYFIN_URL`, `SEERR_URL` | werden beim Anmelden vorgeschlagen, eintippen kannst du sie auch in der App |

### Server

```sh
cp .env.example .env    # überall „ersetzen“ ausfüllen
docker compose up -d --build
docker compose exec api schritt-server create-account du@example.org
```

In `DATABASE_URL` gehört dasselbe Passwort wie in `SCHRITT_APP_DB_PASSWORD`, den `SCHRITT_SECRET_KEY` macht `openssl rand -hex 32`.

Davor gehört ein Reverse Proxy mit TLS, ein Beispiel für Caddy steht in `deploy/server/caddy-block.txt`. Läuft Caddy auf demselben Rechner ohne Docker, heißt das Ziel dort `127.0.0.1:8080` statt `schritt-api:8080`. Der Rest in `deploy/server/` ist für einen Server gedacht, der fertige Images bekommt.

Bons, Prospekte und Kühlschrankfotos liest Claude. Dafür legst du einen eigenen API-Schlüssel nach `secrets/claude_key`, lesbar auch für den Nutzer im Container, und startest mit `-f docker-compose.yml -f docker-compose.ki.yml`. Ohne Schlüssel geht alles andere trotzdem.

### Prüfen

```sh
cargo test -p domain -p seal -p vision -p api_types -p app_bridge
cargo build -p app_bridge    # die App-Tests laden die Regeln daraus
cd app && flutter analyze && flutter test
```

## Gut zu wissen

- Die App spricht nur Deutsch und läuft auf Android ab Version 9.
- Im Code heißt sie noch `schritt`, so fing sie an. In den Kommentaren heißt die Person vor dem Handy Mika.
- Sie ersetzt keinen ärztlichen Rat.

## Rechte

© 2026 Demonisreal. Alle Rechte vorbehalten.

Du kannst dir den Code hier ansehen. Eine Lizenz zum Verwenden, Ändern oder Weitergeben gibt es nicht. Fotos, Kartendaten und andere Teile von Dritten behalten ihre eigene Lizenz, siehe [FREMDES.md](FREMDES.md).
