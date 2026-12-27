import array, base64, bisect, heapq, itertools, json, math, pathlib, struct, sys, zlib

HERE = pathlib.Path(__file__).resolve().parent
ASSETS = HERE.parents[1] / "app/assets/peaks"
LONGEST = 128
SIDES, ENDS = 0.08, 0.04
BROAD = 1.2
NORTH, EAST = 111_194.9, 111_319.5
SLOPE = math.sqrt(3) / 2
ALL_PEAKS, PEAKS_PLANNED = 1_500_000, 44

WALKED = ("path", "footway", "track", "steps", "bridleway", "pedestrian")
STREETS = ("residential", "living_street", "unclassified", "service", "tertiary", "secondary")
GRADES = ("hiking", "mountain_hiking", "demanding_mountain_hiking", "alpine_hiking", "demanding_alpine_hiking",
          "difficult_alpine_hiking")
QUERY = """[out:json][timeout:90];
(way[highway~"^({kinds}|via_ferrata)$"]({box});way[climbing=route]({box});)->.w;
.w out tags geom;
rel[route~"^(hiking|foot)$"]({box})->.r;
way(r.r)({box});
out ids;"""


class Tile:
    def __init__(self, path, north, east):
        self.raw = path.read_bytes()
        if self.raw[:4] != b"II*\0":
            sys.exit(f"{path.name}: kein TIFF")
        start, = struct.unpack_from("<I", self.raw, 4)
        count, = struct.unpack_from("<H", self.raw, start)
        tags = {}
        for i in range(count):
            tag, kind, many, _ = struct.unpack_from("<HHII", self.raw, start + 2 + 12 * i)
            if form := {3: "H", 4: "I", 12: "d"}.get(kind):
                at = start + 10 + 12 * i
                if struct.calcsize(form) * many > 4:
                    at, = struct.unpack_from("<I", self.raw, at)
                tags[tag] = struct.unpack_from(f"<{many}{form}", self.raw, at)
        if [tags.get(t, (1,)) for t in (258, 259, 277, 317, 339)] != [(32,), (8,), (1,), (3,), (3,)]:
            sys.exit(f"{path.name}: unerwartete Kopfdaten")
        self.wide, self.high, self.side = tags[256][0], tags[257][0], tags[322][0]
        if math.dist(tags[33922][3:5], (east, north + 1)) > 1e-9 or abs(tags[33550][1] * self.high - 1) > 1e-9:
            sys.exit(f"{path.name}: liegt woanders")
        self.starts, self.sizes = tags[324], tags[325]
        self.blocks, self.rows = {}, {}

    def row(self, block, line):
        if (block, line) not in self.rows:
            if block not in self.blocks:
                start = self.starts[block]
                self.blocks[block] = zlib.decompress(self.raw[start:start + self.sizes[block]])
            width = 4 * self.side
            packed = self.blocks[block][line * width:(line + 1) * width]
            planes = bytes(b & 255 for b in itertools.accumulate(packed))
            heights = bytearray(width)
            for k in range(4):
                heights[k::4] = planes[k * self.side:(k + 1) * self.side]
            floats = array.array("f", bytes(heights))
            if sys.byteorder == "little":
                floats.byteswap()
            self.rows[block, line] = floats
        return self.rows[block, line]

    def pixel(self, line, column):
        across = -(-self.wide // self.side)
        block = line // self.side * across + column // self.side
        return self.row(block, line % self.side)[column % self.side]


def tile_name(north, east):
    return f"{'NS'[north < 0]}{abs(north):02d}{'EW'[east < 0]}{abs(east):03d}.tif"


class Ground:
    def __init__(self, folder):
        self.folder, self.tiles = folder, {}

    def tile(self, line, east):
        north = 89 - line // 3600
        if (north, east) not in self.tiles:
            self.tiles[north, east] = Tile(self.folder / tile_name(north, east), north, east)
        return self.tiles[north, east]

    def pixel(self, line, east, column, wide):
        return self.tile(line, east + column // wide).pixel(line % 3600, column % wide)

    def height(self, lat, lon):
        line, east = (90 - lat) * 3600, math.floor(lon)
        i = math.floor(line)
        wide = self.tile(i, east).wide
        column = (lon - east) * wide
        j = math.floor(column)
        down, right = line - i, column - j
        return sum(
            self.pixel(i + a, east, j + b, wide) * (down if a else 1 - down) * (right if b else 1 - right)
            for a in (0, 1) for b in (0, 1))


def meters(a, b):
    return math.hypot((a[0] - b[0]) * NORTH, (a[1] - b[1]) * EAST * math.cos(math.radians(a[0])))


def network(ways, grade):
    marked = {way["id"] for way in ways if "tags" not in way}
    net = {}
    for way in ways:
        tags = way.get("tags", {})
        if "geometry" not in way or tags.get("foot") == "no" or tags.get("access") in ("no", "private"):
            continue
        hard = GRADES.index(tags["sac_scale"]) + 1 if tags.get("sac_scale") in GRADES else 1
        kind = tags.get("highway", "climbing")
        if hard > grade or kind in ("via_ferrata", "climbing") and grade < 6:
            continue
        toll = 1 if way["id"] in marked else 2 if kind in STREETS else 1.5
        line = [(p["lat"], p["lon"]) for p in way["geometry"]]
        for a, b in zip(line, line[1:]):
            net.setdefault(a, []).append((b, meters(a, b) * toll))
            net.setdefault(b, []).append((a, meters(a, b) * toll))
    return net


def connected(net):
    left, best = set(net), set()
    while len(left) > len(best):
        seen, todo = set(), [next(iter(left))]
        while todo:
            if (spot := todo.pop()) not in seen:
                seen.add(spot)
                todo += [near for near, _ in net[spot]]
        left -= seen
        best = max(best, seen, key=len)
    return best


def nearest(spots, wanted):
    return min(spots, key=lambda spot: meters(wanted, spot))


def bridged(net, gaps):
    loose = set()
    for gap in gaps:
        ends = [near if meters(spot, near := nearest(net, spot)) < 50 else tuple(spot) for spot in (gap[0], gap[-1])]
        line = [ends[0], *map(tuple, gap[1:-1]), ends[1]]
        for a, b in itertools.pairwise(line):
            net.setdefault(a, []).append((b, meters(a, b)))
            net.setdefault(b, []).append((a, meters(a, b)))
            loose |= {(a, b), (b, a)}
    return loose


def walk(net, start, goal):
    costs, came, todo = {start: 0}, {}, [(0, start)]
    while todo:
        cost, spot = heapq.heappop(todo)
        if spot == goal:
            break
        if cost > costs[spot]:
            continue
        for near, toll in net[spot]:
            if cost + toll < costs.get(near, math.inf):
                costs[near], came[near] = cost + toll, spot
                heapq.heappush(todo, (cost + toll, near))
    line = [goal]
    while line[-1] != start:
        line.append(came[line[-1]])
    return line[::-1]


def climbing(way, heights, low, high):
    long = way[-1]
    off, tilt = low - heights[0], (high - heights[-1] - low + heights[0]) / long
    least = (high - low) / long / 5
    pools = []
    for at, height in zip(way, heights):
        pools.append([height + off + tilt * at - least * at, 1])
        while len(pools) > 1 and pools[-2][0] >= pools[-1][0]:
            mean, many = pools.pop()
            pools[-1] = [(pools[-1][0] * pools[-1][1] + mean * many) / (pools[-1][1] + many), pools[-1][1] + many]
    flat = [mean for mean, many in pools for _ in range(many)]
    up = [min(max(mean, low), high - least * long) + least * at for mean, at in zip(flat, way)]
    return [low, *up[1:-1], high]


def thinned(points, slack):
    first, last = points[0], points[-1]
    if len(points) < 3:
        return points
    span = [b - a for a, b in zip(first[:3], last[:3])]
    square = sum(s * s for s in span) or 1

    def away(p):
        t = min(max(sum((c - a) * s for c, a, s in zip(p, first, span)) / square, 0), 1)
        return math.dist(p[:3], [a + t * s for a, s in zip(first, span)])

    far = max(range(1, len(points) - 1), key=lambda i: away(points[i]))
    if away(points[far]) <= slack:
        return [first, last]
    return thinned(points[:far + 1], slack)[:-1] + thinned(points[far:], slack)


class Mesh:
    def __init__(self, wide, high, cell, row, height):
        self.wide, self.high, self.cell, self.row = wide, high, cell, row
        self.heights = [height(min(max(i + j % 2 / 2, 0.5), wide - 1) * cell, j * row)
                        for j in range(high) for i in range(wide)]

    def at(self, x, y):
        j = min(int(y / self.row), self.high - 2)
        v = y / self.row - j
        u = x / self.cell - (1 - v if j % 2 else v) / 2
        i = min(max(math.floor(u), 0), self.wide - 2)
        u, sw = u - i, j * self.wide + i
        a, b, c, d = (self.heights[k] for k in (sw, sw + 1, sw + self.wide, sw + self.wide + 1))
        if j % 2:
            return a + u * (b - a) + v * (d - b) if u > v else a + v * (c - a) + u * (d - c)
        return a + u * (b - a) + v * (c - a) if u + v < 1 else d + (1 - u) * (c - d) + (1 - v) * (b - d)

    def cuts(self, a, b):
        (ax, ay), (bx, by) = ((x / self.cell, y / self.row) for x, y, *_ in (a, b))
        found = {0.0, 1.0}
        for p, q in ((ay, by), (ax - ay / 2, bx - by / 2), (ax + ay / 2, bx + by / 2)):
            found |= {(k - p) / (q - p) for k in range(math.ceil(min(p, q)), math.floor(max(p, q)) + 1) if p != q}
        return sorted(found)


def cover(mesh, tones):
    wood, rock, snow = tones

    def near(k):
        j, i = divmod(k, mesh.wide)
        side = j % 2 - 1
        around = ((i - 1, j), (i + 1, j), (i + side, j - 1), (i + side + 1, j - 1), (i + side, j + 1),
                  (i + side + 1, j + 1))
        return [q * mesh.wide + p for p, q in around if 0 <= p < mesh.wide and 0 <= q < mesh.high]

    def calmed(field):
        return [(2 * field[k] + sum(field[n] for n in hood)) / (len(hood) + 2) for k, hood in enumerate(hoods)]

    hoods = [near(k) for k in range(len(mesh.heights))]
    height = calmed(calmed(mesh.heights))
    steep = calmed(calmed([
        max(abs(mesh.heights[n] - mesh.heights[k]) for n in hood) / mesh.cell for k, hood in enumerate(hoods)]))
    return bytes(
        3 if high > snow and tilt < 1.3 else
        2 if high > rock or high > wood and tilt > 0.9 else
        int(high > wood)
        for high, tilt in zip(height, steep))


def packed(mesh):
    steps = array.array("H", (
        (height - (mesh.heights[k - 1] if k % mesh.wide else 0)) & 0xFFFF for k, height in enumerate(mesh.heights)))
    if sys.byteorder == "big":
        steps.byteswap()
    return base64.b64encode(zlib.compress(steps.tobytes(), 9)).decode()


def relief(peak, trail, ways, ground):
    net = network(ways, trail.get("grade", 3))
    loose = bridged(net, trail.get("gaps", []))
    whole = connected(net)
    spots = [nearest(whole, stop) for stop in trail["stops"]]
    legs = []
    for (a, b), past in itertools.zip_longest(itertools.pairwise(spots), trail.get("via", []), fillvalue=[]):
        touched = [a, *(nearest(whole, spot) for spot in past), b]
        legs.append([a, *itertools.chain(*(walk(net, p, q)[1:] for p, q in itertools.pairwise(touched)))])

    turn, (lat, lon) = math.radians(trail["view"]), trail["stops"][-1]
    across, sin, cos = EAST * math.cos(math.radians(lat)), math.sin(turn), math.cos(turn)

    def flat(spot):
        e, n = (spot[1] - lon) * across, (spot[0] - lat) * NORTH
        return n * sin - e * cos, -e * sin - n * cos

    seen = [flat(p) for p in [*itertools.chain(*legs), *trail["stops"], *trail.get("around", [])]]
    left, near = (min(p[k] for p in seen) for k in (0, 1))
    right, far = (max(p[k] for p in seen) for k in (0, 1))
    size, ends = max(right - left, far - near), trail.get("ends", ENDS)
    tall = far - near + 2 * ends * size
    long = max(right - left + 2 * SIDES * size, trail.get("broad", BROAD) * tall)
    left, near = (left + right - long) / 2, near - ends * size
    cell = math.ceil(max(long / (LONGEST - 1.5), tall / (LONGEST - 1) / SLOPE))
    row = round(cell * SLOPE)

    def height(x, y):
        x, y = x + left, y + near
        return ground.height(lat + (x * sin - y * cos) / NORTH, lon - (x * cos + y * sin) / across)

    half = cell / 2
    mesh = Mesh(math.ceil(long / cell + 0.5) + 1, math.ceil(tall / row) + 1, cell, row, lambda x, y: round(
        sum(height(x + a * half, y + b * half) for a in (-1, 0, 1) for b in (-1, 0, 1)) / 9))
    line = round(-near / row)
    summit = line * mesh.wide + round(-left / cell - line % 2 / 2)
    mesh.heights[summit] = max(mesh.heights[summit], peak["stops"][-1]["height"])

    route, stops, walked, gaps, off = [], [0], [0], [], 0
    for leg, (low, top) in zip(legs, itertools.pairwise(stop["height"] for stop in peak["stops"])):
        corners = [(x - left, y - near) for x, y in map(flat, leg)]
        fine, open_ends = [corners[0]], []
        for a, b, edge in zip(corners, corners[1:], itertools.pairwise(leg)):
            parts = math.ceil(math.dist(a, b) / 20)
            if edge in loose:
                open_ends.append((len(fine) - 1, len(fine) - 1 + parts))
            fine += [(a[0] + (b[0] - a[0]) * k / parts, a[1] + (b[1] - a[1]) * k / parts) for k in range(1, parts + 1)]
        way = [0, *itertools.accumulate(math.dist(a, b) for a, b in itertools.pairwise(fine))]
        real = [height(*p) for p in fine]
        up = climbing(way, real, low, top)
        off = max(off, *(abs(a - b) for a, b in zip(up, real)))
        for a, b in open_ends:
            if gaps and gaps[-1][1] == round(up[a], 1):
                gaps[-1][1] = round(up[b], 1)
            else:
                gaps.append([round(up[a], 1), round(up[b], 1)])
        line = thinned([(*p, h) for p, h in zip(fine, up)], cell / 5)
        for a, b in itertools.pairwise(line):
            for s in mesh.cuts(a, b)[:-1]:
                x, y, at = (p + (q - p) * s for p, q in zip(a, b))
                if not route or at - route[-1][3] >= 0.1:
                    route.append((round(x), round(y), round(mesh.at(x, y)), round(at, 1)))
        while route[-1][3] >= top:
            route.pop()
        x, y, at = line[-1]
        route.append((round(x), round(y), round(mesh.at(x, y)), at))
        stops.append(len(route) - 1)
        walked.append(round(walked[-1] + way[-1]))

    return {
        "way": trail["way"], "wide": mesh.wide, "high": mesh.high, "cell": cell, "row": row, "heights": packed(mesh),
        "route": {name: [p[k] for p in route] for k, name in enumerate(("x", "y", "z", "at"))},
        "stops": stops, "walked": walked, **({"gaps": gaps} if gaps else {}), "view": trail["view"],
        "tilt": trail["tilt"], "lift": trail["lift"],
        "cover": base64.b64encode(zlib.compress(cover(mesh, trail["tones"]), 9)).decode(),
    }, mesh, off


def question(trail):
    seen = trail["stops"] + trail.get("around", [])
    box = ",".join(f"{pick(p[k] for p in seen) + by:.3f}" for pick, by in ((min, -0.015), (max, 0.015)) for k in (0, 1))
    return QUERY.format(kinds="|".join(WALKED + STREETS), box=box)


def run(folder, only=(), assets=ASSETS):
    peaks = {peak["id"]: peak for peak in json.loads((assets / "peaks.json").read_text(encoding="utf-8"))}
    trails = json.loads((HERE / "trails.json").read_text(encoding="utf-8"))
    for name in only or trails:
        ways = json.loads((folder / "wege" / f"{name}.json").read_text(encoding="utf-8"))["elements"]
        made, mesh, off = relief(peaks[name], trails[name], ways, Ground(folder))
        target = assets / f"relief-{name}.json"
        target.write_text(json.dumps(made, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
        print(f"{name}: {mesh.wide} × {mesh.high} zu {mesh.cell} m, höchster Punkt {max(mesh.heights)} m, "
              f"Weg {made['walked'][-1] / 1000:.1f} km, {len(made['route']['x'])} Punkte, "
              f"bis {off:.0f} m neben dem Gelände, {target.stat().st_size / 1000:.0f} KB")
    size = [made.stat().st_size for made in assets.glob("relief-*.json")]
    if sum(size) / len(size) * PEAKS_PLANNED > ALL_PEAKS:
        sys.exit("zu groß, für alle 44 Berge sind 1,5 MB vorgesehen")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--frage"]:
        print(question(json.loads((HERE / "trails.json").read_text(encoding="utf-8"))[sys.argv[2]]))
    else:
        run(pathlib.Path(sys.argv[1]), sys.argv[2:])
