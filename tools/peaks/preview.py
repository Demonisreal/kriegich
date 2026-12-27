import array, base64, bisect, itertools, json, math, pathlib, subprocess, sys, zlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
ASSETS = ROOT / "app/assets/peaks"
FONT = ROOT / "app/assets/fonts/Figtree-SemiBold.ttf"
WIDE, FINE = 1080, 2
AWAY = 3.6
SIDE, TOP, FOOT = 40, 190, 40
WALKED = 0.38

LOOKS = {
    "hell": {
        "card": 0xF1F1F4, "ink": 0x16161A, "soft": 0x6A6A72, "ground": 0xFFFFFF, "now": 0xC2551A, "rest": 0x3C4046,
        "edge": 0x47534B, "wall": 0xD6D4CF, "land": (0x7E927C, 0x9FA88F, 0xADABA6, 0xF1F3F3),
    },
    "dunkel": {
        "card": 0x222227, "ink": 0xF2F2F4, "soft": 0xA0A0AA, "ground": 0x121214, "now": 0xFF9D66, "rest": 0xE4E4E8,
        "edge": 0x14181A, "wall": 0x2D2F33, "land": (0x43524A, 0x586156, 0x6B6D70, 0xA9B0B6),
    },
}
SUN = (-0.62, 0.35, 0.70)


def rgb(tone, by=1.0):
    return bytes(min(255, round((tone >> shift & 255) * by)) for shift in (16, 8, 0))


class Sheet:
    def __init__(self, wide, high, tone):
        self.wide, self.high = wide, high
        self.rows = [bytearray(rgb(tone) * wide) for _ in range(high)]

    def fill(self, corners, colour):
        ys = [y for _, y in corners]
        for line in range(max(math.ceil(min(ys) - 0.5), 0), min(math.ceil(max(ys) - 0.5), self.high)):
            y = line + 0.5
            xs = [ax + (y - ay) * (bx - ax) / (by - ay)
                  for (ax, ay), (bx, by) in zip(corners, corners[1:] + corners[:1]) if (ay <= y) != (by <= y)]
            if xs:
                a, b = max(math.ceil(min(xs) - 0.5), 0), min(math.ceil(max(xs) - 0.5), self.wide)
                if b > a:
                    self.rows[line][3 * a:3 * b] = colour * (b - a)

    def dot(self, x, y, r, colour):
        self.fill([(x + r * math.cos(k * math.pi / 16), y + r * math.sin(k * math.pi / 16)) for k in range(32)], colour)

    def line(self, a, b, thick, colour):
        long = math.dist(a, b) or 1
        u, v = (b[1] - a[1]) / long * thick / 2, (a[0] - b[0]) / long * thick / 2
        self.fill([(a[0] + u, a[1] + v), (b[0] + u, b[1] + v), (b[0] - u, b[1] - v), (a[0] - u, a[1] - v)], colour)
        if thick > 3:
            self.dot(*a, thick / 2, colour)
            self.dot(*b, thick / 2, colour)


def unpacked(made):
    steps = array.array("H", zlib.decompress(base64.b64decode(made["heights"])))
    if sys.byteorder == "big":
        steps.byteswap()
    rows = itertools.batched(steps, made["wide"])
    return [[height & 0xFFFF for height in itertools.accumulate(row)] for row in rows]


def covered(made):
    return list(itertools.batched(zlib.decompress(base64.b64decode(made["cover"])), made["wide"]))


def place(made, height):
    at = made["route"]["at"]
    k = min(max(bisect.bisect_right(at, height), 1), len(at) - 1)
    share = min(max((height - at[k - 1]) / (at[k] - at[k - 1]), 0), 1)
    return [a + (b - a) * share for a, b in ((made["route"][c][k - 1], made["route"][c][k]) for c in "xyz")], k


def draw(peak, made, look, turn=0, walked=WALKED):
    tones, cell, land = LOOKS[look], made["cell"], unpacked(made)
    wide, high, row, lift = made["wide"], made["high"], made["row"], made["lift"]
    right, away = (math.cos(turn), math.sin(turn)), (-math.sin(turn), math.cos(turn))
    flat, up = math.sin(math.radians(made["tilt"])), math.cos(math.radians(made["tilt"]))
    mid = (wide * cell / 2, (high - 1) * row / 2)

    kinds, reach = covered(made), AWAY * max(wide * cell, high * row)
    centre = sum(map(sum, land)) / wide / high
    eye = (mid[0] - away[0] * reach * up, mid[1] - away[1] * reach * up, centre * lift + reach * flat)

    def depth(x, y):
        return math.dist((x, y), eye[:2])

    def seen(x, y, z):
        x, y, z = x - mid[0], y - mid[1], (z - centre) * lift
        far = x * away[0] + y * away[1]
        near = reach / (reach + far * up - z * flat)
        return (x * right[0] + y * right[1]) * near, -(z * up + far * flat) * near

    def node(i, j, z=None):
        return min(max(i + j % 2 / 2, 0.5), wide - 1) * cell, j * row, land[j][i] if z is None else z

    def below(x, y):
        j = round(y / row)
        i = round(x / cell - j % 2 / 2)
        return land[j][i] if 0 <= i < wide and 0 <= j < high else None

    floor = min(map(min, land)) - 0.012 * cell * wide / lift
    rim = [node(i, j, z) for j in range(high) for i in range(wide) for z in (None, floor)]
    flatly = [seen(*p) for p in rim]
    left, over = min(p[0] for p in flatly), min(p[1] for p in flatly)
    broad, tall = max(p[0] for p in flatly) - left, max(p[1] for p in flatly) - over
    size = FINE * (WIDE - 2 * SIDE) / broad
    page = round(tall * size / FINE) + TOP + FOOT
    dx = (FINE * WIDE - broad * size) / 2 - left * size
    dy = FINE * (page - FOOT) - (tall + over) * size

    def spot(x, y, z):
        a, b = seen(x, y, z)
        return a * size + dx, b * size + dy

    def stands_out(a, b):
        x, y, z = ((p + q) / 2 for p, q in zip(a, b))
        far = depth(x, y)
        for k in range(1, 9):
            share = k * cell / far
            there = below(x + (x - eye[0]) * share, y + (y - eye[1]) * share)
            if there is None:
                return True
            if there * lift > z * lift + (z * lift - eye[2]) * share:
                return False
        return True

    sheet = Sheet(FINE * WIDE, FINE * page, tones["card"])
    sun = [SUN[0] * r + SUN[1] * a for r, a in zip(right, away)] + [SUN[2]]
    jobs, sides = [], {}
    for j, i in itertools.product(range(high - 1), range(wide - 1)):
        sw, se, nw, ne = ((i + a, j + b) for b in (0, 1) for a in (0, 1))
        three = ((sw, se, ne), (sw, ne, nw)) if j % 2 else ((sw, se, nw), (se, ne, nw))
        for corners in three:
            solid = [node(*c) for c in corners]
            (ax, ay, az), (bx, by, bz), (cx, cy, cz) = solid
            nz = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
            nx, ny = (by - ay) * (cz - az) * lift - (bz - az) * lift * (cy - ay), \
                (bz - az) * lift * (cx - ax) - (bx - ax) * (cz - az) * lift
            long = math.hypot(nx, ny, nz)
            light = max((nx * sun[0] + ny * sun[1] + nz * sun[2]) / long, 0)
            shades = [rgb(tones["land"][kind], 0.86 + 0.18 * light if kind == 3 else 0.62 + 0.52 * light)
                      for kind in (kinds[q][p] for p, q in corners)]
            face = [spot(*p) for p in solid]
            far = depth((ax + bx + cx) / 3, (ay + by + cy) / 3)
            jobs.append((-far, 0, face, bytes(sum(part) // 3 for part in zip(*shades))))
            front = nx * (eye[0] - ax) + ny * (eye[1] - ay) + nz * (eye[2] - az * lift) > 0
            for a, b in itertools.combinations(range(3), 2):
                key = tuple(sorted((corners[a], corners[b])))
                if key in sides and sides[key][0] != front and stands_out(solid[a], solid[b]):
                    jobs.append((-min(far, sides[key][1]), 1, [face[a], face[b]], None))
                sides[key] = (front, far)
    for line in ([(i, 0) for i in range(wide)], [(i, high - 1) for i in range(wide)],
                 [(0, j) for j in range(high)], [(wide - 1, j) for j in range(high)]):
        (ai, aj), (bi, bj) = line[0], line[-1]
        out = (0, -1) if aj == bj == 0 else (0, 1) if aj == bj else (-1, 0) if ai == 0 else (1, 0)
        edge = node(*line[0])
        if out[0] * (eye[0] - edge[0]) + out[1] * (eye[1] - edge[1]) > 0:
            shade = 0.95 + 0.1 * (out[0] * sun[0] + out[1] * sun[1])
            for a, b in itertools.pairwise(line):
                top = [spot(*node(*c)) for c in (a, b)]
                low = [spot(*node(*c, floor)) for c in (b, a)]
                jobs.append((-depth(*node(*a)[:2]) + 2 * cell, 0, top + low, rgb(tones["wall"], shade)))

    def loose(a, b):
        return any(low <= (a[3] + b[3]) / 2 <= high for low, high in made.get("gaps", []))

    def hidden(x, y, z, _):
        z += 0.12 * cell
        far = depth(x, y)
        for k in range(1, 3 * max(wide, high)):
            share = k * cell / 2 / far
            there = below(x + (eye[0] - x) * share, y + (eye[1] - y) * share)
            if there is None:
                return False
            if there * lift > z * lift + (eye[2] - z * lift) * share + 0.3 * cell:
                return True

    stops = peak["stops"]
    now = stops[0]["height"] + walked * (stops[-1]["height"] - stops[0]["height"])
    here, turned_at = place(made, now)
    line = list(zip(*(made["route"][c] for c in ("x", "y", "z", "at"))))
    here = (*here, now)
    done, rest = [*line[:turned_at], here], [here, *line[turned_at:]]
    for job in sorted(jobs, key=lambda job: job[:2]):
        if job[1]:
            sheet.line(*job[2], 1.1 * FINE, rgb(tones["edge"]))
        else:
            sheet.fill(job[2], job[3])
    for points, thick, tone in (
            (rest, 7.0, "ground"), (rest, 3.0, "rest"), (done, 10.0, "ground"), (done, 6.0, "now")):
        run_on = 0
        for a, b in itertools.pairwise(points):
            p, q = spot(*a[:3]), spot(*b[:3])
            run_on += math.dist(p, q)
            if loose(a, b):
                if run_on % (28 * FINE) < 13 * FINE:
                    sheet.line(p, q, thick * FINE, rgb(tones[tone]))
            elif not hidden(*[(s + t) / 2 for s, t in zip(a, b)]):
                sheet.line(p, q, thick * FINE, rgb(tones[tone]))
            elif tone != "ground" and run_on % (9 * FINE) < 4 * FINE:
                sheet.dot(*q, 1.2 * FINE, rgb(tones[tone]))

    marks = []
    for stop, k in zip(stops, made["stops"]):
        x, y = spot(*(made["route"][c][k] for c in "xyz"))
        marks.append((x, y, f"{stop['name']}, {stop['height']} m"))
        sheet.dot(x, y, 6.5 * FINE, rgb(tones["ground"]))
        sheet.dot(x, y, 4.5 * FINE, rgb(tones["rest"]))
        if stop["height"] > now:
            sheet.dot(x, y, 2.5 * FINE, rgb(tones["ground"]))
    x, y = spot(*here[:3])
    sheet.dot(x, y, 16 * FINE, rgb(tones["ground"]))
    sheet.dot(x, y, 12 * FINE, rgb(tones["now"]))
    marks.insert(-1, (x, y, f"Du bist hier, {now:.0f} m"))
    return sheet, marks, [spot(*p[:3]) for p in line[::3]]


def save(sheet, marks, trace, peak, way, target, look):
    tones = LOOKS[look]
    ink, soft, plate = ("#" + rgb(tones[name]).hex() for name in ("ink", "soft", "ground"))
    words = ["-font", str(FONT), "-fill", ink, "-pointsize", "46", "-annotate", "+40+68", peak["name"],
             "-fill", soft, "-pointsize", "30", "-annotate", "+40+112", way]
    taken = []
    points = [(x / FINE, y / FINE) for x, y, _ in marks]
    for (x, y), (*_, text) in zip(points[::-1], marks[::-1]):
        broad = 26 + int(subprocess.check_output(
            ["magick", "-font", str(FONT), "-pointsize", "25", f"label:{text}", "-format", "%w", "info:"]))
        spots = [(x - broad / 2, y - 62)] * (not taken) + [
            (x + 22, y - 20), (x - 22 - broad, y - 20), (x + 14, y - 58), (x - 14 - broad, y - 58),
            (x + 14, y + 16), (x - 14 - broad, y + 16)]

        def hides(spot):
            a, b = spot
            boxes = sum(a < c + w + 6 and c < a + broad + 6 and b < d + 46 and d < b + 46 for c, d, w in taken)
            dots = sum(a - 12 < p < a + broad + 12 and b - 12 < q < b + 52 for p, q in points)
            path = sum(a < p / FINE < a + broad and b < q / FINE < b + 40 for p, q in trace)
            return 1000 * (boxes + dots) + path

        a, b = min(((min(max(a, SIDE + 8), WIDE - SIDE - 8 - broad), b) for a, b in spots), key=hides)
        taken.append((a, b, broad))
        words += ["-fill", plate, "-draw", f"roundrectangle {a:.0f},{b:.0f} {a + broad:.0f},{b + 40:.0f} 10,10",
                  "-fill", ink, "-pointsize", "25", "-annotate", f"+{a + 13:.0f}+{b + 29:.0f}", text]
    subprocess.run(
        ["magick", "-size", f"{sheet.wide}x{sheet.high}", "-depth", "8", "rgb:-", "-filter", "Box",
         "-resize", f"{WIDE}x", *words, "-strip", str(target)],
        input=b"".join(sheet.rows), check=True)


if __name__ == "__main__":
    folder = pathlib.Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    for peak in json.loads((ASSETS / "peaks.json").read_text(encoding="utf-8")):
        source = ASSETS / f"relief-{peak['id']}.json"
        if sys.argv[2:] and peak["id"] not in sys.argv[2:] or not source.is_file():
            continue
        made = json.loads(source.read_text(encoding="utf-8"))
        for look in LOOKS:
            save(*draw(peak, made, look), peak, made["way"], folder / f"{peak['id']}-{look}.png", look)
