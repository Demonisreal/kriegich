import json, pathlib, shutil, subprocess, sys, tempfile

# Aufruf: peaks.py [Ordner mit den gespeicherten Fotos und fotos.json]; ohne Ordner entsteht nur HERKUNFT.md neu
ASSETS = pathlib.Path(__file__).resolve().parents[2] / "app/assets/peaks"
WIDE, HIGH, QUALITY = 900, 675, 60
LONG_STRETCH = 800
FIRST_TWELVE = 4_500_000
NEEDED = ("file", "peak", "height", "title", "author", "license", "page", "proof")
KEPT = ("title", "author", "notice", "license", "license_url", "page", "proof")

# nur was Bearbeiten und Weitergeben erlaubt; Schreibweise wie auf der Dateiseite von Commons
CC = "https://creativecommons.org/"
LICENSES = {
    "CC0 1.0": f"{CC}publicdomain/zero/1.0/",
    "Public domain": f"{CC}publicdomain/mark/1.0/",
    **{f"CC {kind.upper()} {version}": f"{CC}licenses/{kind}/{version}/"
       for kind in ("by", "by-sa") for version in ("1.0", "2.0", "2.5", "3.0", "4.0")},
    **{f"CC {kind.upper()} {version} de": f"{CC}licenses/{kind}/{version}/de/"
       for kind in ("by", "by-sa") for version in ("2.0", "3.0")},
}


def places(peak):
    stops = peak["stops"]
    found = {stop["height"]: (stop, "photo") for stop in stops}
    for low, high in zip(stops, stops[1:]):
        if high["height"] - low["height"] > LONG_STRETCH:
            found[(low["height"] + high["height"]) // 2] = (high, "halfway")
    return found


def wrong(shot, peaks, folder):
    if missing := [key for key in NEEDED if not shot.get(key)]:
        return f"es fehlt {', '.join(missing)}"
    if not (folder / shot["file"]).is_file():
        return "Datei nicht da"
    if shot["peak"] not in peaks:
        return f"Berg {shot['peak']} gibt es nicht"
    if shot["height"] not in places(peaks[shot["peak"]]):
        return f"auf {shot['height']} m liegt kein Bild"
    if shot["license"] not in LICENSES:
        return f"Lizenz {shot['license']} steht nicht in der Tabelle"
    if shot.get("license_url", LICENSES[shot["license"]]) != LICENSES[shot["license"]]:
        return f"der Link gehört nicht zu {shot['license']}"
    if not shot["page"].startswith("https://"):
        return "Link ohne https"


def cut(source, target, gravity):
    # nur kleiner, nie größer; das Farbprofil bleibt, Ort und Kamera nicht
    subprocess.run(
        ["magick", source, "-auto-orient", "-gravity", gravity, "-crop", "4:3", "+repage",
         "-resize", f"{WIDE}x{HIGH}>", "+profile", "!icc,*", "-quality", str(QUALITY), target],
        check=True)


def cell(text):
    return text.replace("|", "\\|")


def origin(peaks):
    lines = [
        "# Herkunft der Bergdaten",
        "",
        "Erzeugt von `tools/peaks/peaks.py` aus `peaks.json`, nicht von Hand ändern.",
        "",
        "Höhen aus Wikidata, [CC0](https://www.wikidata.org/wiki/Wikidata:Licensing), am 25. und 26.12.2026 gegen "
        "Wikipedia und OpenStreetMap gehalten. Der Feldberg weicht ab, 1493 m nach "
        "hochschwarzwald.de. Bei den Bergen 37 bis 44 fehlen einige Orte in Wikidata, die Quelle steht dort dabei. "
        "Tal- und Gipfelhöhe ändern sich nach dem Ausliefern nie mehr.",
        "",
        "Wege: © [OpenStreetMap-Mitwirkende](https://www.openstreetmap.org/copyright), "
        "[ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). In `relief-*.json` steht je Berg ein Weg, "
        "berechnet mit `tools/peaks/relief.py`. Am Eiger, am Tödi, am Piz Bernina und am K2 ist ein Stück ohne Weg "
        "verbunden (`gaps`).",
        "",
        "Gelände in `relief-*.json`, umgerechnet und verkleinert: produced using Copernicus WorldDEM-30 © DLR e.V. "
        "2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and "
        "ESA; all rights reserved",
        "",
        "The organisations in charge of the Copernicus programme by law or by delegation do not incur any liability "
        "for any use of the Copernicus WorldDEM-30.",
        "",
    ]
    shots = [
        (peak, height, stop[key])
        for peak in peaks for height, (stop, key) in sorted(places(peak).items()) if key in stop
    ]
    if not shots:
        return "\n".join([*lines, "Fotos gibt es noch keine.", ""])
    lines += [
        f"Alle Fotos sind zugeschnitten und verkleinert, höchstens {WIDE} × {HIGH}, und stehen unter derselben Lizenz "
        "wie das Original.",
        "",
        "| Datei | Ort | Titel | Urheber | Lizenz | Belegt durch |",
        "|---|---|---|---|---|---|",
    ]
    for peak, height, photo in shots:
        author = ", ".join(filter(None, (photo["author"], photo.get("notice"))))
        lines.append(
            f"| {photo['file']} | {peak['name']}, {height} m | [{cell(photo['title'])}]({photo['page']}) "
            f"| {cell(author)} | [{photo['license']}]({photo['license_url']}) | {cell(photo['proof'])} |")
    return "\n".join([*lines, ""])


def run(folder, assets=ASSETS):
    peaks_file = assets / "peaks.json"
    peaks = json.loads(peaks_file.read_text(encoding="utf-8"))
    if folder:
        by_id = {peak["id"]: peak for peak in peaks}
        shots = [
            {key: text.strip() if isinstance(text, str) else text for key, text in shot.items()}
            for shot in json.loads((folder / "fotos.json").read_text(encoding="utf-8"))
        ]
        if faults := [f"{shot.get('file')}: {why}" for shot in shots if (why := wrong(shot, by_id, folder))]:
            sys.exit("\n".join(faults))
        names = [f"{shot['peak']}-{shot['height']}.webp" for shot in shots]
        if twice := sorted({name for name in names if names.count(name) > 1}):
            sys.exit(f"doppelt: {', '.join(twice)}")
        # erst alle schneiden, sonst lägen nach einem kaputten Bild Fotos ohne Eintrag da
        with tempfile.TemporaryDirectory() as ready:
            for shot, name in zip(shots, names):
                cut(folder / shot["file"], pathlib.Path(ready, name), shot.get("gravity", "center"))
            for name in names:
                shutil.copyfile(pathlib.Path(ready, name), assets / name)
        for shot, name in zip(shots, names):
            shot["license_url"] = LICENSES[shot["license"]]
            stop, key = places(by_id[shot["peak"]])[shot["height"]]
            stop[key] = {"file": name, **{k: shot[k] for k in KEPT if shot.get(k)}}
        peaks_file.write_text(json.dumps(peaks, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (assets / "HERKUNFT.md").write_text(origin(peaks), encoding="utf-8")

    size = sum(photo.stat().st_size for photo in assets.glob("*.webp"))
    open_places = sum(key not in stop for peak in peaks for stop, key in places(peak).values())
    print(f"{open_places} Bilder fehlen noch, zusammen {size / 1e6:.1f} MB")
    if size > FIRST_TWELVE:
        sys.exit("zu groß, für die ersten 12 Berge sind 4,5 MB vorgesehen")


if __name__ == "__main__":
    run(pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None)
