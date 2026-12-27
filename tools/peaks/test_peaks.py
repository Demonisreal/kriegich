import json, pathlib, shutil, subprocess, tempfile, unittest

import peaks

# Aufruf: python3 -m unittest discover tools/peaks
SHOT = {
    "file": "tal.jpg", "peak": "watzmann", "height": 670, "title": "Tal | von oben", "author": "Test Person",
    "license": "CC BY-SA 4.0", "license_url": "https://creativecommons.org/licenses/by-sa/4.0/",
    "page": "https://example.org/tal", "proof": "selbst erzeugt",
}


class Peaks(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.assets, self.folder = self.root / "assets", self.root / "fotos"
        self.assets.mkdir()
        self.folder.mkdir()
        # ohne Fotos, sonst hinge der Test am Stand der App
        rows = json.loads((peaks.ASSETS / "peaks.json").read_text(encoding="utf-8"))
        for stop in (stop for peak in rows for stop in peak["stops"]):
            stop.pop("photo", None)
            stop.pop("halfway", None)
        (self.assets / "peaks.json").write_text(json.dumps(rows), encoding="utf-8")

    def draw(self, name, size):
        subprocess.run(
            ["magick", "-size", size, "gradient:#7fa6c8-#4a6f92", "-set", "comment", "geheimer Ort", self.folder / name],
            check=True)

    def take(self, *shots):
        (self.folder / "fotos.json").write_text(json.dumps(shots), encoding="utf-8")
        peaks.run(self.folder, self.assets)
        rows = json.loads((self.assets / "peaks.json").read_text(encoding="utf-8"))
        return next(peak for peak in rows if peak["id"] == "watzmann")["stops"]

    def size(self, name):
        return subprocess.check_output(["magick", "identify", "-format", "%wx%h %m", self.assets / name], text=True)

    def test_schneidet_und_traegt_ein(self):
        self.draw("tal.jpg", "2400x1000")
        self.draw("weg.png", "1200x1600")
        stops = self.take(SHOT, {**SHOT, "file": "weg.png", "height": 1300, "notice": "© Test"})
        self.assertEqual(self.size("watzmann-670.webp"), "900x675 WEBP")
        self.assertEqual(self.size("watzmann-1300.webp"), "900x675 WEBP")
        self.assertEqual(stops[0]["photo"]["file"], "watzmann-670.webp")
        self.assertEqual(stops[1]["halfway"]["notice"], "© Test")
        self.assertNotIn(b"geheimer", (self.assets / "watzmann-670.webp").read_bytes())
        origin = (self.assets / "HERKUNFT.md").read_text(encoding="utf-8")
        self.assertIn("| watzmann-670.webp | Watzmann, 670 m | [Tal \\| von oben](https://example.org/tal) ", origin)
        self.assertIn("Test Person, © Test", origin)

    def test_kleines_bild_wird_nicht_groesser(self):
        self.draw("tal.jpg", "640x640")
        self.take(SHOT)
        self.assertEqual(self.size("watzmann-670.webp"), "640x480 WEBP")

    def test_fehlende_angabe_schreibt_nichts(self):
        self.draw("tal.jpg", "1200x900")
        before = (self.assets / "peaks.json").read_bytes()
        for change in ({"author": ""}, {"author": " "}, {"title": "\n"}, {"license": "CC BY-SA"},
                       {"license": "CC-BY-SA"}, {"license": "cc by-sa 4.0"}, {"license": "CC BY-ND 4.0"},
                       {"license": "CC BY-NC 4.0"}, {"license": "CC BY-NC-SA 4.0"}, {"height": 700}, {"peak": "eiger"},
                       {"license_url": "https://creativecommons.org/licenses/by/2.0/"}, {"page": "http://example.org"},
                       {"file": "weg.jpg"}):
            with self.assertRaises(SystemExit, msg=change):
                self.take({**SHOT, **change})
        self.assertEqual((self.assets / "peaks.json").read_bytes(), before)
        self.assertEqual(list(self.assets.glob("*.webp")), [])

    def test_link_kommt_aus_der_lizenz(self):
        self.draw("tal.jpg", "1200x900")
        shot = {key: text for key, text in SHOT.items() if key != "license_url"}
        photo = self.take({**shot, "license": "CC BY-SA 3.0 de", "author": " Test Person\n"})[0]["photo"]
        self.assertEqual(photo["license_url"], "https://creativecommons.org/licenses/by-sa/3.0/de/")
        self.assertEqual(photo["author"], "Test Person")

    def test_doppelter_ort_und_kaputtes_bild_uebernehmen_nichts(self):
        self.draw("tal.jpg", "1200x900")
        (self.folder / "kaputt.jpg").write_bytes(b"kein Bild")
        before = (self.assets / "peaks.json").read_bytes()
        with self.assertRaises(SystemExit):
            self.take(SHOT, {**SHOT, "title": "noch eins"})
        with self.assertRaises((SystemExit, subprocess.CalledProcessError)):
            self.take(SHOT, {**SHOT, "file": "kaputt.jpg", "height": 1930})
        self.assertEqual((self.assets / "peaks.json").read_bytes(), before)
        self.assertEqual([p.name for p in self.assets.iterdir()], ["peaks.json"])


if __name__ == "__main__":
    unittest.main()
