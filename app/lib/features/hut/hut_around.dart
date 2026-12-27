import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../../src/rust/api/hut.dart';
import '../scene/pen.dart';
import '../scene/solid.dart';
import 'dice.dart';
import 'hut_colors.dart';
import 'hut_solid.dart' show rock;
import 'hut_tree.dart';
import 'hut_yard.dart';

const hutLens = 556.0;
const _meadowEnd = 50.0;
const _lake = Vec(17, 21, -.55);

double _smooth(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// Höhe der Wiese: am Haus eben, hinten ansteigend, vorn zum Tal und rechts zum See fallend.
double hutGround(double x, double y) {
  final far = math.sqrt(x * x + y * y);
  if (far < 8) return 0;
  final hill = _smooth(8, 46, far) * (.7 + 1.5 * y / far - .4 * x / far);
  final shore = _smooth(19, 9, (Vec(x, y) - Vec(_lake.x, _lake.y)).length);
  return hill + (_lake.z + .05 - hill) * shore;
}

Vec _on(double x, double y) => Vec(x, y, hutGround(x, y));

class HutLand {
  HutLand(this.ink, this.season);

  final HutInk ink;
  final HutSeason season;

  bool get _snowy => season == HutSeason.winter;

  List<Drawn> backdrop() => [if (ink.night) ..._stars(), ..._Range(ink, season).drawn(), ..._woods(), ..._meadow()];

  List<Sheet> _stars() {
    final dice = Dice(47);
    final (sky, quads) = (_Ring(), <Face>[]);
    for (var i = 0; i < 900; i++) {
      final (x, h) = (dice.from(0, _Ring.round), 20 + 260 * math.pow(dice.roll(), 1.2).toDouble());
      final r = dice.pick(const [.45, .55, .7, .9]);
      quads.add(sky.face([Vec(x - r, h), Vec(x, h - r), Vec(x + r, h), Vec(x, h + r)], ink.plain(Tone.star)));
    }
    return sky.parted(quads);
  }

  List<Sheet> _woods() => [
    ..._woodline(62, 2.2, 4.2, .8, 51, Tone.woods, (_) => 1),
    // zum See und zum Tal hin bleibt der Blick frei
    ..._woodline(52, 3.0, 5.6, 1.0, 52, Tone.woods2, (turn) {
      final lake = _smooth(.62, .5, (turn - .68).abs());
      final valley = _smooth(.5, .3, (turn - 3.35).abs());
      return 1 - math.max(lake, valley);
    }),
  ];

  List<Sheet> _woodline(
    double far,
    double low,
    double high,
    double gap,
    int seed,
    Tone tone,
    double Function(double) full,
  ) {
    final dice = Dice(seed);
    const parts = 24;
    final sheets = <Sheet>[];
    final color = ink.plain(tone);
    for (var part = 0; part < parts; part++) {
      final faces = <Face>[];
      final end = 2 * math.pi * (part + 1) / parts;
      for (var turn = 2 * math.pi * part / parts; turn < end; turn += dice.from(.6, 1.35) * gap / far) {
        final h = dice.from(low, high) * full(turn);
        if (h < 1) continue;
        final z = hutGround(math.sin(turn) * far, math.cos(turn) * far) - .8;
        final w = h * .16;
        Vec at(double dx, double up) => Vec(math.sin(turn + dx / far) * far, math.cos(turn + dx / far) * far, z + up);
        void tier(double wide, double from, double to) =>
            faces.add(Face([at(-wide, from), at(wide, from), at(0, to)], color));
        faces.add(Face([at(-gap, 0), at(gap, 0), at(gap, h * .42), at(-gap, h * .42)], color));
        tier(w * 1.25, h * .1, h * .5);
        tier(w, h * .3, h * .7);
        tier(w * .74, h * .5, h * .86);
        tier(w * .46, h * .7, h);
      }
      if (faces.isNotEmpty) sheets.add(Sheet(faces));
    }
    return sheets;
  }

  List<Drawn> _meadow() {
    final base = <Face>[];
    const rings = [0.0, 8.0, 12.0, 16.0, 20.0, 24.0, 29.0, 35.0, 42.0, _meadowEnd, 63.0];
    const spokes = 48;
    Vec at(double far, int k) {
      final turn = 2 * math.pi * k / spokes;
      return _on(math.sin(turn) * far, math.cos(turn) * far);
    }

    for (var i = rings.length - 1; i > 0; i--) {
      for (var k = 0; k < spokes; k++) {
        base.add(
          Face([
            at(rings[i], k),
            at(rings[i], k + 1),
            at(rings[i - 1], k + 1),
            if (i > 1) at(rings[i - 1], k),
          ], ink.plain(Tone.meadow)),
        );
      }
    }
    return [
      Sheet(base),
      for (final (x, y, long, deep, turn, seed) in const [
        (-9.5, -7.6, 6.5, 2.3, .15, 3), (9.4, -8.6, 7.0, 2.4, -.12, 4), (-4.0, -14.5, 8.0, 2.6, .1, 5), //
        (-13.0, 2.0, 5.5, 2.4, 1.3, 6), (-1.0, 11.0, 8.0, 2.7, .1, 7), (-13.0, 17.0, 8.0, 3.0, .35, 8), //
        (12.4, 1.6, 4.4, 2.0, 1.2, 9), (19.0, -15.0, 8.0, 3.0, .7, 10), (-23.0, -10.0, 8.0, 3.2, 1.0, 11), //
        (-1.0, 27.0, 8.5, 3.2, .1, 12), (-27.0, 14.0, 9.0, 3.4, 1.3, 13), (8.0, -25.0, 9.0, 3.2, -.1, 14), //
        (-12.0, -27.0, 8.5, 3.2, .2, 15), (28.0, -3.0, 8.0, 3.2, 1.5, 16), (3.4, 6.4, 3.6, 1.1, -.1, 17),
      ])
        _patch(x, y, long, deep, turn, seed, Tone.meadow2),
      _path(),
      ..._water(),
      _loose(),
    ];
  }

  Sheet _patch(double x, double y, double long, double deep, double turn, int seed, Tone tone, {double? level}) {
    final dice = Dice(seed);
    final (c, s) = (math.cos(turn), math.sin(turn));
    Vec at(double a, double b) {
      final (px, py) = (x + a * c - b * s, y + a * s + b * c);
      return Vec(px, py, level ?? hutGround(px, py));
    }

    const n = 26;
    final rim = [
      for (var k = 0; k < n; k++)
        if ((k * 2 * math.pi / n, dice.from(.84, 1.1)) case (final angle, final out))
          at(math.cos(angle) * long * out, math.sin(angle) * deep * out),
    ];
    // zwei Ringe, damit der Fleck dem Boden folgt
    final (middle, color) = (at(0, 0), ink.plain(tone));
    Vec half(int k) => _lift((rim[k % n] + middle) * .5, level);
    return Sheet([
      for (var k = 0; k < n; k++) ...[
        Face([middle, half(k), half(k + 1)], color),
        Face([half(k), rim[k], rim[(k + 1) % n], half(k + 1)], color),
      ],
    ]);
  }

  Vec _lift(Vec p, double? level) => Vec(p.x, p.y, level ?? hutGround(p.x, p.y));

  Sheet _path() {
    final dice = Dice(6);
    const way = [
      Vec(.52, -3.3), Vec(.45, -4.4), Vec(0, -6), Vec(-1.1, -8), Vec(-2.3, -10), Vec(-2.9, -12.5), Vec(-2.6, -15.5), //
      Vec(-1.2, -19), Vec(.8, -23), Vec(2.2, -28), Vec(2, -34), Vec(.4, -40), Vec(-2, -49),
    ];
    final (left, right) = (<Vec>[], <Vec>[]);
    for (var i = 0; i < way.length; i++) {
      final along = (way[math.min(i + 1, way.length - 1)] - way[math.max(i - 1, 0)]).unit;
      for (final (edge, side) in [(left, -1), (right, 1)]) {
        final p = way[i] + Vec(along.y, -along.x) * (side * dice.from(.6, .82));
        edge.add(_on(p.x, p.y));
      }
    }
    return Sheet([
      for (var i = 1; i < way.length; i++)
        Face([left[i - 1], right[i - 1], right[i], left[i]], ink.plain(Tone.trodden)),
    ]);
  }

  List<Sheet> _water() => [
    _patch(_lake.x, _lake.y, 12.5, 8.6, .5, 21, Tone.trodden, level: _lake.z),
    _patch(_lake.x, _lake.y, 11.9, 8.0, .5, 21, Tone.lake, level: _lake.z),
    _patch(_lake.x + 1.6, _lake.y + 2.4, 8.6, 3.6, .5, 22, Tone.lake2, level: _lake.z),
    for (final (dx, dy, long) in const [(-4.0, -3.4, 2.6), (1.5, -3.8, 2.0), (-1.0, -.6, 3.0), (5.0, .4, 1.8)])
      Sheet([
        Face([
          Vec(_lake.x + dx - long, _lake.y + dy - .05, _lake.z),
          Vec(_lake.x + dx + long, _lake.y + dy - .05, _lake.z),
          Vec(_lake.x + dx + long, _lake.y + dy + .07, _lake.z),
          Vec(_lake.x + dx - long, _lake.y + dy + .07, _lake.z),
        ], ink.plain(Tone.lake3)),
      ]),
  ];

  bool _barren(double x, double y) =>
      x.abs() < 5.2 && y.abs() < 4.4 ||
      (Vec(x, y) - Vec(_lake.x, _lake.y)).length < 13.5 ||
      y < 0 && (x - .5 + 3.2 * _smooth(4, 12, -y) - 3.6 * _smooth(15, 26, -y)).abs() < 1.3;

  // Halme, Blumen und Laub liegen niedriger als jede Bank, darum reicht hier die feste Reihenfolge
  Drawn _loose() {
    final dice = Dice(13);
    final tufts = <Cutout>[];
    (double, double) spot() {
      while (true) {
        final (far, turn) = (5 + 12 * math.sqrt(dice.roll()), dice.from(0, 2 * math.pi));
        final (x, y) = (math.sin(turn) * far, math.cos(turn) * far);
        if (!_barren(x, y)) return (x, y);
      }
    }

    for (var i = 0; !_snowy && i < 130; i++) {
      final (x, y) = spot();
      tufts.add(
        Cutout(_on(x, y), [
          for (var k = 3 + dice.below(5); k > 0; k--)
            if ((dice.around(0, .22), dice.from(-.05, .05), dice.from(.1, .22)) case (final dx, final lean, final h))
              ([(dx - .014, 0), (dx + .014, 0), (dx + lean, h)], ink.plain(Tone.blade)),
        ]),
      );
    }
    final (many, tones) = switch (season) {
      HutSeason.spring => (260, const [Tone.crocus, Tone.crocus, Tone.crocus2]),
      HutSeason.summer => (170, const [Tone.bloom, Tone.bloom2]),
      _ => (0, const <Tone>[]),
    };
    for (var i = 0; i < many; i++) {
      final ((x, y), r) = (spot(), dice.from(.035, .055));
      final up = season == HutSeason.spring ? .1 : .13;
      tufts.add(
        Cutout(_on(x, y), [
          ([(-r, up), (0, up - r), (r, up), (0, up + r)], ink.plain(dice.pick(tones))),
        ]),
      );
    }
    if (season == HutSeason.autumn) {
      for (final (x, y, _) in _larches) {
        for (var i = 0; i < 70; i++) {
          final (px, py) = (x + dice.around(0, 1.5), y + dice.around(0, 1.5));
          final w = dice.from(.04, .09);
          tufts.add(
            Cutout(_on(px, py), [
              ([(-w, 0), (w, 0), (w, .035), (-w, .035)], ink.plain(dice.pick(const [Tone.larch, Tone.larch2]))),
            ]),
          );
        }
      }
    }
    return _Tufts(tufts);
  }

  void plant(Yard yard) {
    for (final (i, (x, y, h)) in _spruces.indexed) {
      yard.bodies.add(Conifer(ink, _on(x, y), h, 60 + i, larch: false, snowy: _snowy, near: true));
    }
    for (final (i, (x, y, h)) in _larches.indexed) {
      yard.bodies.add(Conifer(ink, _on(x, y), h, 30 + i, larch: true, snowy: _snowy, near: true));
    }
    final dice = Dice(77);
    for (var i = 0; i < 46; i++) {
      final (turn, far) = (dice.from(0, 2 * math.pi), dice.from(31, 44));
      final (x, y) = (math.sin(turn) * far, math.cos(turn) * far);
      final open = (turn - 3.35).abs() < .42 || (Vec(x, y) - Vec(_lake.x, _lake.y)).length < 15;
      // ineinander gewachsene Bäume kann niemand sauber sortieren
      final tight = yard.bodies.any((b) => (Vec(x, y) - Vec(b.at.x, b.at.y)).length < 2.8);
      if (open || tight) continue;
      yard.bodies.add(
        Conifer(ink, _on(x, y), dice.from(3.8, 7), 100 + i, larch: dice.roll() < .25, snowy: _snowy, near: false),
      );
    }
    final flat = Pane(yard, const Vec(0, 0), const Vec(1, 0), const Vec(0, 1));
    for (final (x, y, w) in const [
      (5.6, -6.2, 1.15),
      (6.9, -6.7, .6),
      (-6.2, -8.4, .85),
      (4.3, -10.0, .7),
      (-7.6, -5.1, .5),
      (-4.4, 7.4, 1.0),
      (6.4, 5.6, .7),
    ]) {
      rock(yard, flat.lifted(hutGround(x, y)), x, y, w, w * .42, dice, snowy: _snowy);
    }
  }
}

// Große Bäume stehen hinter dem Kreis der Kamera, sonst liefe jeder beim Drehen einmal vor dem Haus vorbei
const _spruces = [
  (-10.5, 25.5, 7.4), (-14.2, 23.0, 6.2), (-7.0, 28.0, 5.4), (2.5, 27.5, 5.0), (-24.5, 9.0, 7.0), //
  (-26.5, 4.5, 5.6), (26.8, -2.0, 6.6), (24.6, -9.5, 7.2), (27.5, -6.6, 5.2), (-22.0, -14.5, 6.8), //
  (-25.5, -11.0, 5.4), (15.0, -22.0, 6.4), (30.5, 3.5, 6.0),
  // junge am Haus, niedriger als die Fensterbank
  (-7.4, 4.6, 1.5), (-8.5, 3.4, 1.1), (7.6, 5.4, 1.4), (-9.2, -5.6, 1.2), (9.0, -3.4, 1.3),
];
const _larches = [(-18.0, 20.0, 7.8), (-26.0, -3.5, 7.4), (21.5, -14.5, 7.6), (6.5, 30.0, 6.4), (-19.5, -18.5, 6.6)];

class _Tufts implements Drawn {
  const _Tufts(this.all);

  final List<Cutout> all;

  @override
  void draw(eye, pen) {
    for (final tuft in all) {
      tuft.draw(eye, pen);
    }
  }
}

/// Rundumbild weit draußen: x läuft einmal um den Horizont, y ist die Höhe darüber, in Bildeinheiten von vorn.
class _Ring {
  static const round = 2 * math.pi * hutLens;
  static const _far = 900.0;
  static const _parts = 24;

  Vec at(Vec p) {
    final turn = (p.x - 206) / hutLens;
    return Vec(math.sin(turn) * _far, math.cos(turn) * _far, 4 + p.y * .9 / hutLens * _far);
  }

  Face face(List<Vec> flat, int ink) => Face([for (final p in flat) at(p)], ink);

  List<Sheet> parted(List<Face> faces) {
    final parts = <int, List<Face>>{};
    for (final f in faces) {
      final turn = math.atan2(f.at.first.x, f.at.first.y);
      (parts[(turn / (2 * math.pi) * _parts).floor()] ??= []).add(f);
    }
    return [for (final part in parts.values) Sheet(part)];
  }
}

const _level = 154.0;

// Kammlinie von vorn, danach einmal rundum: rechts der See, hinten das Tal, links das zweite Massiv
const _ridge = [
  (0.0, 150.0), (30.0, 131.0), (52.0, 136.0), (92.0, 103.0), (108.0, 108.0), (138.0, 86.0), (152.0, 93.0), //
  (172.0, 80.0), (204.0, 95.0), (228.0, 72.0), (243.0, 75.0), (262.0, 47.0), (272.0, 49.0), (286.0, 28.0), //
  (299.0, 44.0), (312.0, 50.0), (326.0, 75.0), (346.0, 80.0), (368.0, 104.0), (388.0, 107.0), (430.0, 128.0), //
  (482.0, 121.0), (536.0, 133.0), (604.0, 108.0), (640.0, 114.0), (690.0, 92.0), (722.0, 99.0), (770.0, 84.0), //
  (806.0, 101.0), (850.0, 97.0), (905.0, 122.0), (968.0, 117.0), (1040.0, 138.0), (1120.0, 131.0), (1210.0, 145.0), //
  (1330.0, 149.0), (1460.0, 158.0), (1600.0, 166.0), (1960.0, 168.0), (2080.0, 160.0), (2170.0, 143.0), //
  (2236.0, 149.0), (2310.0, 124.0), (2352.0, 128.0), (2410.0, 99.0), (2436.0, 104.0), (2482.0, 71.0), (2500.0, 74.0), //
  (2532.0, 56.0), (2560.0, 78.0), (2598.0, 72.0), (2640.0, 98.0), (2694.0, 88.0), (2730.0, 107.0), (2790.0, 90.0), //
  (2838.0, 118.0), (2910.0, 110.0), (2968.0, 131.0), (3050.0, 116.0), (3096.0, 122.0), (3150.0, 101.0), //
  (3196.0, 124.0), (3270.0, 119.0), (3340.0, 141.0), (3420.0, 134.0), (_Ring.round, 150.0),
];

class _Range {
  _Range(this.ink, this.season);

  final HutInk ink;
  final HutSeason season;
  final _ring = _Ring();

  Vec _up(Offset p) => Vec(p.dx, _level - p.dy);

  // Streifen zwischen Kamm und [foot], immer so breit wie ein Zacken der Linie
  List<List<Vec>> _columns(Spots line, double foot) => [
    for (var i = 1; i < line.length; i++)
      if (line[i].dx - line[i - 1].dx > .01)
        [Vec(line[i - 1].dx, _level - foot), Vec(line[i].dx, _level - foot), _up(line[i]), _up(line[i - 1])],
  ];

  List<Drawn> drawn() {
    final dice = Dice(11);
    final far = jagged(
      [
        for (var x = 0.0; x < _Ring.round - 40; x += dice.from(32, 58)) Offset(x, dice.from(104, 134)),
        const Offset(_Ring.round, 118),
      ],
      .1,
      dice,
      6,
    );
    final line = _forward(jagged(spots(_ridge), .11, dice, 4));
    final massif = _columns(line, 240);
    final shades = [..._mainShade(), for (final r in _ribs(dice, line)) ..._rib(r)];
    final lights = [for (final r in _lit) ..._rib(r)];
    final slope = _forward(
      jagged(
        [
          for (var x = 0.0, i = 0; x < _Ring.round - 30; x += dice.from(18, 28), i++)
            Offset(x, (i.isEven ? 161 : 174) + dice.from(-4, 4)),
          const Offset(_Ring.round, 166),
        ],
        .1,
        dice,
        5,
      ),
    );

    final rock = _clipped(shades, massif);
    final bright = _clipped(lights, massif);
    final snow = _snow(massif);
    final bare = season == HutSeason.summer || season == HutSeason.autumn
        ? const <List<Vec>>[]
        : _clipped([for (final r in _bare(line)) ..._rib(r)], massif);

    final spurs = _clipped([for (final r in _spurs()) ..._rib(r)], massif);

    List<Sheet> layer(List<List<Vec>> shapes, Tone tone, [double alpha = 1]) =>
        _ring.parted([for (final s in shapes) _ring.face(s, ink.plain(tone, alpha))]);

    return [
      ...layer(_columns(_forward(far), 240), Tone.far),
      ...layer(massif, Tone.rock),
      ...layer(spurs, Tone.rock3),
      ...layer(rock, Tone.rock2),
      ...layer(bright, Tone.rock),
      ...layer(snow, Tone.firn),
      ...layer(_clipped(spurs, snow), Tone.firn2, .45),
      ...layer(_clipped(rock, snow), Tone.firn2),
      ...layer(_clipped(bright, snow), Tone.firn),
      ...layer(bare, Tone.rock2),
      ...layer(_columns(slope, 240), Tone.slope),
    ];
  }

  // Zacken dürfen nicht zurücklaufen, sonst überlappen sich die Streifen
  Spots _forward(Spots line) {
    var x = line.first.dx - 1;
    return [
      for (final p in line)
        if (p.dx > x + .3) Offset(x = p.dx, p.dy),
    ];
  }

  List<List<Vec>> _snow(List<List<Vec>> massif) {
    final (height, deep) = switch (season) {
      HutSeason.winter => (400.0, 0.0),
      HutSeason.spring => (108.0, 26.0),
      HutSeason.autumn => (78.0, 20.0),
      HutSeason.summer => (56.0, 16.0),
    };
    if (season == HutSeason.winter) return massif;
    final dice = Dice(4);
    final edge = <Offset>[];
    for (var x = 0.0; x < _Ring.round; x += dice.from(8, 19)) {
      edge
        ..add(Offset(x, height - dice.from(.1, .6) * deep))
        ..add(Offset(x + dice.from(2, 6), height + math.pow(dice.roll(), 1.6) * deep));
    }
    final line = _forward(jagged(edge..add(Offset(_Ring.round, height)), .15, dice, 5));
    return _clipped(massif, [
      for (final c in _columns(line, 240)) [c[3], c[2], Vec(c[2].x, 400), Vec(c[3].x, 400)],
    ]);
  }

  // beide Listen laufen von links nach rechts, die zweite lückenlos
  List<List<Vec>> _clipped(List<List<Vec>> shapes, List<List<Vec>> area) {
    final starts = [for (final a in area) a.map((p) => p.x).reduce(math.min)];
    final widest = area.fold(
      0.0,
      (w, a) => math.max(w, a.map((p) => p.x).reduce(math.max) - a.map((p) => p.x).reduce(math.min)),
    );
    final order = [for (var i = 0; i < area.length; i++) i]..sort((a, b) => starts[a].compareTo(starts[b]));
    final out = <List<Vec>>[];
    for (final s in shapes) {
      final (from, to) = (s.map((p) => p.x).reduce(math.min), s.map((p) => p.x).reduce(math.max));
      var (low, high) = (0, order.length);
      while (low < high) {
        final mid = (low + high) >> 1;
        starts[order[mid]] < from - widest ? low = mid + 1 : high = mid;
      }
      for (var i = low; i < order.length && starts[order[i]] < to; i++) {
        final part = within(s, area[order[i]]);
        if (part.isNotEmpty) out.add(part);
      }
    }
    return out;
  }

  List<List<Vec>> _strip(
    double top,
    double foot,
    double Function(double y) left,
    double Function(double y) right,
    Dice dice,
  ) {
    final n = math.max(2, (foot - top) ~/ 6);
    final (a, b) = (<Vec>[], <Vec>[]);
    for (var i = 0; i <= n; i++) {
      final y = top + (foot - top) * i / n;
      final (l, r) = (left(y) + dice.from(-1, 1), right(y) + dice.from(-1.6, 1.6));
      a.add(Vec(math.min(l, r), _level - y));
      b.add(Vec(math.max(l, r) + .01, _level - y));
    }
    return [
      for (var i = 1; i <= n; i++) [a[i], b[i], b[i - 1], a[i - 1]],
    ];
  }

  List<List<Vec>> _rib((double, double, double, double, double, int) rib) {
    final (x, y, dx, long, wide, seed) = rib;
    return _strip(
      y,
      y + long,
      (at) => x + _between(const [(0, 0), (.36, .35), (.68, .6), (1, 1)], (at - y) / long) * dx,
      (at) {
        final t = (at - y) / long;
        return x +
            _between(const [(0, 0), (.18, 0), (.5, .4), (.8, .75), (1, 1)], t) * dx +
            _between(const [(0, 0), (.18, .42), (.5, 1), (.8, .55), (1, 0)], t) * wide;
      },
      Dice(seed),
    );
  }

  // die große Schattenseite des Hauptgipfels mit ihren zwei Ausläufern
  List<List<Vec>> _mainShade() {
    const left = [
      (20.0, 286.0),
      (46.0, 283.0),
      (60.0, 288.0),
      (84.0, 279.0),
      (104.0, 268.0),
      (122.0, 270.0),
      (146.0, 256.0),
      (170.0, 244.0),
    ];
    return [
      ..._strip(
        24,
        138,
        (y) => _between(left, y),
        (y) => _between(const [(20, 290), (60, 336), (92, 341), (112, 350), (138, 336)], y),
        Dice(3),
      ),
      ..._strip(
        138,
        174,
        (y) => _between(left, y),
        (y) => _between(const [(138, 300), (150, 284), (176, 262)], y),
        Dice(4),
      ),
      ..._strip(
        138,
        168,
        (y) => _between(const [(138, 300), (150, 309), (168, 322)], y),
        (y) => _between(const [(138, 336), (150, 334), (168, 324)], y),
        Dice(5),
      ),
    ];
  }

  static const _lit = [
    (299.0, 46.0, 14.0, 66.0, 8.0, 30), (311.0, 52.0, 16.0, 72.0, 11.0, 31), (326.0, 76.0, 8.0, 50.0, 7.0, 32), //
    (290.0, 82.0, 6.0, 48.0, 6.0, 33),
  ];

  List<(double, double, double, double, double, int)> _ribs(Dice dice, Spots line) => [
    (262, 42, -26, 82, 13, 16), (228, 68, -24, 96, 24, 7), (243, 72, -8, 46, 9, 8), (172, 76, -20, 80, 22, 9), //
    (204, 92, -6, 60, 18, 19), (138, 82, -18, 90, 20, 10), (92, 99, -20, 76, 24, 12), (30, 126, -14, 56, 26, 14), //
    (56, 134, -4, 40, 12, 15), (368, 100, -22, 84, 24, 5), (389, 104, -10, 78, 30, 6), (328, 122, -3, 48, 8, 21),
    for (final (i, (x, y)) in _ridge.indexed)
      if (x > 412 && x < _Ring.round - 20 && y < 152) ...[
        (x, y - 3, -dice.from(8, 26), math.min(dice.from(52, 100), 176 - y), dice.from(16, 30), 200 + i),
        if (dice.roll() < .9)
          (
            x + dice.from(12, 26),
            y + dice.from(4, 14),
            -dice.from(4, 14),
            dice.from(30, 56),
            dice.from(9, 18),
            300 + i,
          ),
      ],
  ];

  // Rippen zwischen den Gipfeln, damit der Kamm auch neben dem Hauptgipfel Form hat
  List<(double, double, double, double, double, int)> _spurs() {
    final dice = Dice(91);
    return [
      for (var x = 4.0; x < _Ring.round; x += dice.from(13, 30))
        if (_between(_ridge, x) + dice.from(1, 26) case final y when y < 150)
          (x, y, -dice.from(4, 20), dice.from(26, 64), dice.from(7, 17), 600 + x.round()),
    ];
  }

  List<(double, double, double, double, double, int)> _bare(Spots line) {
    final dice = Dice(81);
    return [
      for (var x = 6.0; x < _Ring.round; x += dice.from(9, 26))
        if (_between(_ridge, x) + dice.from(4, 46) case final y when y < 146)
          (x, y, dice.from(-10, 4), dice.from(16, 32), dice.from(3.4, 5), 400 + x.round()),
    ];
  }
}

double _between(List<(num, num)> knots, num at) {
  for (var i = 1; i < knots.length; i++) {
    final ((a, va), (b, vb)) = (knots[i - 1], knots[i]);
    if (at <= b) return va + (vb - va) * ((at - a) / (b - a)).clamp(0, 1);
  }
  return knots.last.$2.toDouble();
}

typedef Spots = List<Offset>;

Spots spots(List<(double, double)> at) => [for (final (x, y) in at) Offset(x, y)];

Spots jagged(Spots line, double rough, Dice dice, [double shortest = 4.5]) {
  final out = [line.first];
  void part(Offset a, Offset b) {
    final way = b - a;
    final far = way.distance;
    if (far < shortest) {
      out.add(b);
      return;
    }
    final t = dice.from(.38, .62);
    final off = dice.from(-rough, rough) * far;
    final mid = a + way * t + Offset(-way.dy, way.dx) / far * off;
    part(a, mid);
    part(mid, b);
  }

  for (var i = 1; i < line.length; i++) {
    part(line[i - 1], line[i]);
  }
  return out;
}
