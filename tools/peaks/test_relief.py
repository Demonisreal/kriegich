import array, itertools, json, math, pathlib, random, shutil, struct, sys, tempfile, unittest, zlib

import preview, relief

PEAKS = {peak["id"]: peak for peak in json.loads((relief.ASSETS / "peaks.json").read_text(encoding="utf-8"))}


def slope(lat, lon):
    return 500 + 2000 * (lat - 47) + 300 * (lon - 12)


def write_tile(path, north, east, side=1200, wide=3600):
    blocks = []
    for top, left in itertools.product(range(0, 3600, side), range(0, wide, side)):
        packed = bytearray()
        for line in range(top, top + side):
            lat = north + 1 - line / 3600
            floats = array.array("f", (slope(lat, east + c / wide) for c in range(left, left + side)))
            if sys.byteorder == "little":
                floats.byteswap()
            raw = floats.tobytes()
            planes = b"".join(raw[k::4] for k in range(4))
            packed += bytes((b - a) & 255 for a, b in zip(b"\0" + planes, planes))
        blocks.append(zlib.compress(bytes(packed), 1))
    many = len(blocks)
    tags = [(256, "H", (wide,)), (257, "H", (3600,)), (258, "H", (32,)), (259, "H", (8,)), (277, "H", (1,)),
            (317, "H", (3,)), (322, "H", (side,)), (323, "H", (side,)), (324, "I", None),
            (325, "I", tuple(map(len, blocks))), (339, "H", (3,)), (33550, "d", (1 / wide, 1 / 3600, 0)),
            (33922, "d", (0, 0, 0, east, math.nextafter(north + 1, 0), 0))]
    body = 10 + 12 * len(tags)
    starts = tuple(itertools.accumulate(map(len, blocks[:-1]), initial=body + 200))
    head, extra = struct.pack("<2sHIH", b"II", 42, 8, len(tags)), b""
    for tag, form, numbers in tags:
        numbers = starts if numbers is None else numbers
        filled = struct.pack(f"<{len(numbers)}{form}", *numbers)
        head += struct.pack("<HHI", tag, {"H": 3, "I": 4, "d": 12}[form], len(numbers))
        if len(filled) > 4:
            head += struct.pack("<I", body + len(extra))
            extra += filled
        else:
            head += filled.ljust(4, b"\0")
    assert many == 3 * -(-wide // side) and len(extra) <= 200
    path.write_bytes(head + extra.ljust(200, b"\0") + b"".join(blocks))


class Tiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = pathlib.Path(tempfile.mkdtemp())
        cls.addClassCleanup(shutil.rmtree, cls.folder)
        write_tile(cls.folder / "N47E012.tif", 47, 12)
        shutil.copyfile(cls.folder / "N47E012.tif", cls.folder / "N47E013.tif")

    def test_liest_hoehen_zwischen_den_pixeln(self):
        ground = relief.Ground(self.folder)
        for spot in ((47.5, 12.5), (47.99995, 12.0001), (47.66668, 12.33332), (47.123456, 12.654321)):
            self.assertAlmostEqual(ground.height(*spot), slope(*spot), delta=0.01)
        self.assertLess(len(ground.tiles[47, 12].blocks), 9)

    def test_sued_west_und_hoher_norden(self):
        write_tile(self.folder / "S33W071.tif", -33, -71)
        write_tile(self.folder / "S33W070.tif", -33, -70)
        write_tile(self.folder / "S04E037.tif", -4, 37)
        write_tile(self.folder / "N63W152.tif", 63, -152, wide=1800)
        write_tile(self.folder / "N63W151.tif", 63, -151, wide=1800)
        ground = relief.Ground(self.folder)
        for spot in ((-32.653, -70.011), (-32.5, -70.0001), (-3.0758, 37.3533), (63.069, -151.0063),
                     (63.12345, -151.0002), (63.5, -150.9)):
            self.assertAlmostEqual(ground.height(*spot), slope(*spot), delta=0.05)
        self.assertEqual(set(ground.tiles), {(-33, -71), (-33, -70), (-4, 37), (63, -152), (63, -151)})

    def test_falsche_kachel_faellt_auf(self):
        with self.assertRaises(SystemExit):
            relief.Ground(self.folder).height(47.5, 13.5)
        kaputt = self.folder / "N46E012.tif"
        kaputt.write_bytes(b"kein Bild")
        with self.assertRaises(SystemExit):
            relief.Ground(self.folder).height(46.5, 12.5)


class Ways(unittest.TestCase):
    def way(self, number, *line, **tags):
        return {"id": number, "tags": {"highway": "path", **tags}, "geometry": [{"lat": a, "lon": b} for a, b in line]}

    def test_markiert_schlaegt_kurz_und_schweres_bleibt_draussen(self):
        start, goal, around, steep = (47.0, 12.0), (47.01, 12.0), (47.005, 12.003), (47.005, 12.0)
        ways = [
            self.way(1, start, around, goal), {"id": 1},
            self.way(2, start, (47.005, 11.999), goal),
            self.way(3, start, steep, goal, sac_scale="alpine_hiking"),
            self.way(4, start, goal, access="private"),
        ]
        self.assertEqual(relief.walk(relief.network(ways, 3), start, goal), [start, around, goal])
        self.assertIn(steep, relief.network(ways, 4))

    def test_kletterrouten_erst_ab_sechs(self):
        ways = [{**self.way(1, (47.0, 12.0), (47.1, 12.0)), "tags": {"climbing": "route"}}]
        self.assertEqual((len(relief.network(ways, 5)), len(relief.network(ways, 6))), (0, 2))

    def test_luecke_verbindet_zwei_wege(self):
        ways = [self.way(1, (47.0, 12.0), (47.01, 12.0)), self.way(2, (47.02, 12.0), (47.03, 12.0))]
        net = relief.network(ways, 3)
        gaps = [[(47.0101, 12.0), (47.015, 12.001), (47.02, 12.0)], [(47.03, 12.0), (47.04, 12.0)]]
        loose = relief.bridged(net, gaps)
        self.assertEqual(
            relief.walk(net, (47.0, 12.0), (47.04, 12.0)),
            [(47.0, 12.0), (47.01, 12.0), (47.015, 12.001), (47.02, 12.0), (47.03, 12.0), (47.04, 12.0)])
        self.assertIn(((47.01, 12.0), (47.015, 12.001)), loose)
        self.assertNotIn(((47.0, 12.0), (47.01, 12.0)), loose)

    def test_inseln_zaehlen_nicht(self):
        ways = [self.way(1, (47.0, 12.0), (47.1, 12.0), (47.2, 12.0)), self.way(2, (47.0, 12.5), (47.0, 12.6))]
        self.assertEqual(len(relief.connected(relief.network(ways, 3))), 3)


class Climbing(unittest.TestCase):
    def test_steigt_auch_durch_senken(self):
        way = [k * 20 for k in range(301)]
        real = [600 + k + 120 * math.sin(k / 20) for k in range(301)]
        up = relief.climbing(way, real, 617, 940)
        self.assertEqual((up[0], up[-1]), (617, 940))
        self.assertTrue(all(a < b for a, b in itertools.pairwise(up)))

    def test_folgt_dem_gelaende_wo_es_steigt(self):
        way = [k * 20 for k in range(101)]
        real = [700 + 5 * k for k in range(101)]
        for at, height in zip(relief.climbing(way, real, 700, 1200), real):
            self.assertAlmostEqual(at, height, delta=0.01)


class Meshes(unittest.TestCase):
    def setUp(self):
        chance = random.Random(7)
        self.mesh = relief.Mesh(12, 10, 50, 43, lambda x, y: chance.randrange(600, 900))

    def test_stuecke_liegen_flach_auf_einem_dreieck(self):
        a, b = (83, 60), (471, 352)
        cuts = self.mesh.cuts(a, b)
        self.assertGreater(len(cuts), 20)

        def at(s):
            return self.mesh.at(a[0] + (b[0] - a[0]) * s, a[1] + (b[1] - a[1]) * s)

        for s, t in itertools.pairwise(cuts):
            self.assertAlmostEqual(at((s + t) / 2), (at(s) + at(t)) / 2, places=6)

    def test_ecken_und_packen(self):
        self.assertAlmostEqual(self.mesh.at(3.5 * 50, 5 * 43), self.mesh.heights[5 * 12 + 3])
        rows = preview.unpacked({"heights": relief.packed(self.mesh), "wide": 12})
        self.assertEqual([height for row in rows for height in row], self.mesh.heights)


class Shipped(unittest.TestCase):
    def test_jeder_berg_passt_zu_seinen_etappen(self):
        found = {path.stem.removeprefix("relief-"): path for path in relief.ASSETS.glob("relief-*.json")}
        self.assertEqual(found.keys(), PEAKS.keys())
        for name, path in found.items():
            with self.subTest(name):
                made = json.loads(path.read_text(encoding="utf-8"))
                route = made["route"]
                self.assertEqual({len(route[key]) for key in "xyz"}, {len(route["at"])})
                self.assertTrue(all(a < b for a, b in itertools.pairwise(route["at"])))
                self.assertEqual([route["at"][k] for k in made["stops"]], [s["height"] for s in PEAKS[name]["stops"]])
                self.assertEqual(len(made["walked"]), len(made["stops"]))
                ends = [height for gap in made.get("gaps", []) for height in gap]
                self.assertEqual(ends, sorted(ends))
                rows = preview.unpacked(made)
                self.assertEqual((len(rows), {len(row) for row in rows}), (made["high"], {made["wide"]}))
                self.assertEqual({len(row) for row in preview.covered(made)}, {made["wide"]})
                self.assertTrue(all(made["cell"] < x < (made["wide"] - 2) * made["cell"] for x in route["x"]))
                self.assertTrue(all(0 < y < (made["high"] - 1) * made["row"] for y in route["y"]))


if __name__ == "__main__":
    unittest.main()
