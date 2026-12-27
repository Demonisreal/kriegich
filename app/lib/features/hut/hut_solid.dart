import 'dart:math' as math;

import '../../src/rust/api/hut.dart';
import '../scene/pen.dart';
import '../scene/solid.dart';
import 'dice.dart';
import 'hut.dart';
import 'hut_colors.dart';
import 'hut_yard.dart';

const _half = 3.8;
const _deep = 2.6;
const _foot = .6;
const _top = 3.05;
const _long = 2 * _half;

const _slope = .58;
final _run = (math.cos(_slope), math.sin(_slope));
// Schornstein und Steine sind in Bildeinheiten angegeben
const _metre = 26.0;
const _over = .68;
const _gable = .6;
const _thick = .15;
const _snowDeep = .3;
const _set = .1;
// Dachfläche oben: Höhe über der Wandflucht und an der Traufe
final _overWall = _top + .04 + _thick / math.cos(_slope);
final _eave = _overWall - _over * math.tan(_slope);
final _ridge = _overWall + _deep * math.tan(_slope);
final _rise = (_deep + _over) / math.cos(_slope);
const _roofLong = _long + 2 * _gable;

const _sill = _foot + .88;
const _windows = [1.42, 6.54];
const _chimney = Vec(-2.04, -.42);

class HutHouse {
  HutHouse(this.yard, this.parts, this.season)
    : front = Pane(yard, const Vec(-_half, -_deep), const Vec(1, 0)),
      east = Pane(yard, const Vec(_half, -_deep), const Vec(0, 1)),
      back = Pane(yard, const Vec(_half, _deep), const Vec(-1, 0)),
      west = Pane(yard, const Vec(-_half, _deep), const Vec(0, -1)),
      southRoof = Pane(yard, Vec(-_half - _gable, -_deep - _over, _eave), const Vec(1, 0), Vec(0, _run.$1, _run.$2)),
      northRoof = Pane(yard, Vec(_half + _gable, _deep + _over, _eave), const Vec(-1, 0), Vec(0, -_run.$1, _run.$2));

  final Yard yard;
  final Set<HutPart> parts;
  final HutSeason season;
  final Pane front;
  final Pane east;
  final Pane back;
  final Pane west;
  final Pane southRoof;
  final Pane northRoof;

  bool get _snowy => season == HutSeason.winter;
  bool _has(HutPart part) => parts.contains(part);

  void build() {
    _plinth();
    _walls();
    for (final u in _windows) {
      _window(front, u, _sill, .92, 1.04);
    }
    _window(back, 5.1, _sill + .1, .92, .94);
    _window(east, 2.6, _sill, .92, 1.04);
    _window(east, 2.6, 3.42, .46, .46);
    _hatch();
    _door();
    _roof();
    if (_has(HutPart.stove)) _stove();
    if (_has(HutPart.lantern)) _lantern();
    if (_has(HutPart.bench)) _bench();
    if (_has(HutPart.woodpile)) {
      _woodpile(front, .31, 2.38, 1.18, 8);
      _woodpile(back, 1.05, 1.95, .92, 18);
    }
    if (_has(HutPart.flowerBox)) _flowerBox();
  }

  void _plinth() {
    final (w, d) = (_half + .1, _deep + .1);
    final sides = [
      (Pane(yard, Vec(-w, -d), const Vec(1, 0)), 2 * w, 2),
      (Pane(yard, Vec(w, -d), const Vec(0, 1)), 2 * d, 12),
      (Pane(yard, Vec(w, d), const Vec(-1, 0)), 2 * w, 22),
      (Pane(yard, Vec(-w, d), const Vec(0, -1)), 2 * d, 32),
    ];
    for (final (side, long, seed) in sides) {
      masonry(side, 0, 0, long, _foot, seed: seed, row: .21);
      _turf(side, long, seed);
    }
    Pane(yard, Vec(-w, -d, _foot), const Vec(1, 0), const Vec(0, 1)).rect(0, 0, 2 * w, 2 * d, Tone.stone2);
    final (middle, wide) = (4.32 - _half, [1.85, 1.54, 1.27]);
    for (final (i, tone) in const [Tone.stone2, Tone.stone, Tone.stone3].indexed) {
      final (w, z) = (wide[i], i * .2);
      yard.box(
        Vec(middle - w / 2, -d - .9 + i * .3, z),
        Vec(middle + w / 2, -d, z + .2),
        tone,
        top: _snowy ? Tone.snow : Tone.step,
      );
    }
  }

  // Gras oder Schnee am Sockel, damit das Haus nicht wie hingestellt aussieht
  void _turf(Pane side, double long, int seed) {
    final dice = Dice(seed + 5);
    final high = _snowy ? .16 : .08;
    var before = high * .6;
    for (var u = 0.0; u < long;) {
      final w = math.min(_snowy ? dice.from(.3, .8) : dice.from(.07, .13), long - u);
      final next = dice.from(.35, 1.1) * high;
      // Schnee läuft durch, Gras steht in Spitzen
      side.shape([(u, 0), (u + w, 0), if (_snowy) (u + w, next), (u, before)], Tone.meadow);
      before = next;
      u += w;
    }
  }

  void _walls() {
    for (final (side, long, seed) in [
      (front, _long, 4),
      (east, 2 * _deep, 14),
      (back, _long, 24),
      (west, 2 * _deep, 34),
    ]) {
      final dice = Dice(seed);
      const n = 13;
      const h = (_top - _foot) / n;
      side.rect(0, _foot, long, _top - _foot, Tone.log);
      for (var i = 0; i < n; i++) {
        final v = _foot + i * h;
        side.rect(0, v, long, h, dice.pick(const [Tone.log, Tone.log, Tone.log2, Tone.log3]));
        if (dice.roll() < .6) {
          final u = dice.from(.3, long - 2.4);
          side.rect(u, v, dice.from(1, 2.3), h, dice.pick(const [Tone.log2, Tone.log3, Tone.log]));
        }
      }
      for (var i = 1; i < n; i++) {
        side.rect(0, _foot + i * h - .017, long, .034, Tone.seam);
      }
      if (side == front || side == back) {
        // Balkenköpfe der Innenwand
        final u = side == front ? 2.92 : long - 3.19;
        for (var i = 0; i < n; i++) {
          final (v, wide) = (_foot + i * h + .015, i.isOdd ? .27 : .2);
          side.box(u + (.27 - wide) / 2, v, wide, h - .03, .05, i.isOdd ? Tone.logEnd : Tone.logEnd2);
        }
        side.rect(0, _top - .2, long, .2, Tone.rafterGap);
        for (var u = .12; u < long - .2; u += .8) {
          side.box(u, _top - .19, .15, .19, .3, Tone.rafter);
        }
      }
      // überkämmte Ecken: vorn und hinten stehen die geraden Lagen über, an den Seiten die ungeraden
      final lap = side == front || side == back ? 0 : 1;
      for (var i = lap; i < n; i += 2) {
        final v = _foot + i * h + .012;
        for (final u in [-.2, long]) {
          final at = side.spot(u, v, -.17);
          _logEnd(side, at, h - .024);
        }
      }
    }
    for (final side in [east, west]) {
      const tall = _deep * .656;
      const n = 20;
      const w = 2 * _deep / n;
      final dice = Dice(side == east ? 41 : 42);
      double under(double u) => _top + .04 + tall * (1 - (u - _deep).abs() / _deep);
      for (var i = 0; i < n; i++) {
        final u = i * w;
        side.shape([
          (u, _top),
          (u + w, _top),
          (u + w, under(u + w)),
          (u, under(u)),
        ], dice.pick(const [Tone.box, Tone.box, Tone.log3, Tone.box2]));
        if (i == 0) continue;
        side.shape([(u - .012, _top), (u + .012, _top), (u + .012, under(u)), (u - .012, under(u))], Tone.seam);
      }
      side.box(0, _top - .06, 2 * _deep, .12, .05, Tone.log3);
    }
  }

  void _logEnd(Pane side, Vec at, double high) {
    final end = Pane(yard, at, side.right);
    end.box(0, 0, .2, high, .17, Tone.log3);
    Pane(yard, end.spot(.2, 0), end.right * -1).rect(0, 0, .2, high, Tone.log2);
    end.lifted(.17).rect(0, 0, .2, high, Tone.log2);
    for (final (from, turn) in [(end.spot(.2, 0, .17), end.out * -1), (end.spot(0, 0), end.out)]) {
      Pane(yard, from, turn).rect(0, 0, .17, high, Tone.logEnd);
    }
  }

  void _window(Pane side, double middle, double sill, double w, double h) {
    final u = middle - w / 2;
    side
      ..rect(u, sill, w, h, Tone.glass)
      ..shape([(u, sill + h), (u, sill + h * .38), (u + w * .5, sill + h)], Tone.glass2);
    // Sprossen liegen fast in der Scheibe
    side
      ..box(middle - .035, sill, .07, h, .03, Tone.frame)
      ..box(u, sill + h * .62, w / 2 - .035, .055, .03, Tone.frame)
      ..box(middle + .035, sill + h * .62, w / 2 - .035, .055, .03, Tone.frame);
    _reveal(side, u, sill, w, h);
    side.box(u - .15, sill - .18, w + .3, .09, .17, Tone.sill);
    final (snow, wide) = (_snowy, w + .24);
    final boxed = side == front && middle == _windows.last && _has(HutPart.flowerBox);
    if (snow && !boxed) _lies(side, middle - wide / 2, sill - .09, wide, .15, .1);
    if (_has(HutPart.shutters) && w > .5) _shutters(side, middle, sill, w, h);
  }

  // Schnee auf einem Brett an der Wand
  void _lies(Pane side, double u, double v, double w, double deep, double high) {
    final (a, b) = (side.spot(u, v, .01), side.spot(u + w, v, deep));
    yard.drift(Vec(math.min(a.x, b.x), math.min(a.y, b.y), v), Vec(math.max(a.x, b.x), math.max(a.y, b.y), v + high));
  }

  void _shutters(Pane side, double middle, double sill, double w, double h) {
    const wide = .46;
    for (final u in [middle - w / 2 - .1 - wide, middle + w / 2 + .1]) {
      final wing = side.box(u, sill - .06, wide, h + .12, .05, Tone.shutter);
      for (final t in [1 / 3, 2 / 3]) {
        wing.rect(u + wide * t - .012, sill - .06, .024, h + .12, Tone.shutterSeam);
      }
      wing
        ..rect(u + .03, sill + .08, wide - .06, .09, Tone.shutter2)
        ..rect(u + .03, sill + h - .18, wide - .06, .09, Tone.shutter2);
    }
  }

  // Rahmen steht vor der Wand, was er einfasst, liegt dahinter in der Laibung
  void _reveal(Pane side, double u, double v, double w, double h, {bool foot = true}) {
    const wide = .09;
    for (final at in [u - wide, u + w]) {
      side.box(at, foot ? v - wide : v, wide, h + (foot ? 2 : 1) * wide, _set, Tone.frame);
    }
    side.box(u, v + h, w, wide, _set, Tone.frame);
    if (foot) side.box(u, v - wide, w, wide, _set, Tone.frame);
  }

  void _hatch() {
    final (u, w) = (_deep - .29, .58);
    west.rect(u, 3.36, w, .66, Tone.door);
    for (final t in [1 / 3, 2 / 3]) {
      west.rect(u + w * t - .012, 3.36, .024, .66, Tone.doorSeam);
    }
    west
      ..rect(u, 3.46, .42, .06, Tone.iron)
      ..rect(u, 3.86, .42, .06, Tone.iron);
    _reveal(west, u, 3.36, w, .66);
  }

  void _door() {
    final (u, w, h) = (100 / _metre, 24.5 / _metre, 2.0);
    front.rect(u, _foot, w, h, Tone.door);
    for (var i = 1; i < 5; i++) {
      front.rect(u + w * i / 5 - .015, _foot, .03, h, Tone.doorSeam);
    }
    front
      ..rect(u, _foot + .36, w * .72, .065, Tone.iron)
      ..rect(u, _foot + h - .37, w * .72, .065, Tone.iron)
      ..rect(u + w - .18, _foot + .78, .065, .23, Tone.iron);
    _reveal(front, u, _foot, w, h, foot: false);
  }

  void _roof() {
    for (final (side, seed) in [(southRoof, 9), (northRoof, 19)]) {
      _shingles(side, Dice(seed));
      final under = [
        for (final (u, v) in const [(0.0, 0.0), (0.0, 1.0), (1.0, 1.0), (1.0, 0.0)])
          side.spot(u * _roofLong, v * _rise - (v > 0 ? _thick * math.tan(_slope) : 0), -_thick),
      ];
      final over = [side.spot(0, 0), side.spot(0, _rise), side.spot(_roofLong, _rise), side.spot(_roofLong, 0)];
      yard
        ..face(under, Tone.rafterGap)
        ..face([under[0], under[3], over[3], over[0]], Tone.eave)
        ..face([over[0], over[1], under[1], under[0]], Tone.verge)
        ..face([under[3], under[2], over[2], over[3]], Tone.verge);
      if (_snowy) {
        _roofSnow(side, Dice(seed + 22));
      } else {
        _roofStones(side, Dice(seed + 8));
      }
    }
  }

  void _shingles(Pane side, Dice dice) {
    // an den Nähten der Schneedecke scheint sonst das Dach durch
    side.rect(0, 0, _roofLong, _rise, _snowy ? Tone.snow : Tone.roof);
    const n = 15;
    final h = _rise / n;
    if (_snowy) return;
    for (var i = 0; i < n; i++) {
      for (var u = -dice.from(0, .15); u < _roofLong;) {
        final w = dice.from(.13, .26);
        final (a, b) = (math.max(u, 0.0), math.min(u + w, _roofLong));
        final z = dice.roll();
        if (z < .36) side.rect(a, i * h, b - a, h, z < .2 ? Tone.roof2 : Tone.roof3);
        if (u > 0) side.rect(u - .01, i * h, .02, h * .94, Tone.roofSeam);
        u += w;
      }
      if (i > 0) side.rect(0, i * h - .018, _roofLong, .036, Tone.roofSeam);
    }
    side
      ..rect(0, 0, .09, _rise, Tone.verge)
      ..rect(_roofLong - .09, 0, .09, _rise, Tone.verge)
      ..rect(0, _rise - .1, _roofLong, .1, Tone.eave);
  }

  void _roofStones(Pane side, Dice dice) {
    for (final v in [_rise * .38, _rise * .78]) {
      side.box(.12, v, _roofLong - .24, .07, .06, Tone.pole);
      for (var u = .4 + dice.from(0, .3); u < _roofLong - .7; u += dice.from(.8, 1.7)) {
        final at = side.spot(u, v + .07);
        final chimney = (at.x - _chimney.x).abs() < .7 && (at.y - _chimney.y).abs() < .8;
        if (!chimney) rock(yard, side, u, v + .08, dice.from(.28, .44), dice.from(.12, .18), dice);
      }
    }
  }

  void _roofSnow(Pane side, Dice dice) {
    const deep = _snowDeep;
    final top = side.lifted(deep);
    final (left, right) = (-.08, _roofLong + .08);
    final ridge = _rise + deep * math.tan(_slope);
    final edge = <(double, double)>[(left, -.05)];
    while (edge.last.$1 < right - .5) {
      edge.add((edge.last.$1 + dice.from(.3, .7), -dice.from(.02, .13)));
    }
    edge.add((right, -.05));
    for (var i = 1; i < edge.length; i++) {
      final ((a, va), (b, vb)) = (edge[i - 1], edge[i]);
      top.shape([(a, va + .1), (b, vb + .1), (b, ridge), (a, ridge)], Tone.snow);
      yard
        ..face([side.spot(a, va, .13), side.spot(b, vb, .13), top.spot(b, vb + .1), top.spot(a, va + .1)], Tone.snow)
        ..faces.add(
          Face([
            side.spot(a, va + .02),
            side.spot(b, vb + .02),
            side.spot(b, vb, .13),
            side.spot(a, va, .13),
          ], yard.ink.plain(Tone.snow2)),
        );
    }
    for (final (u, turn) in [(left, false), (right, true)]) {
      final end = [
        side.spot(u, -.03),
        side.spot(u, -.05, .13),
        top.spot(u, .05),
        top.spot(u, ridge),
        side.spot(u, _rise),
      ];
      yard.faces.add(Face(turn ? end.reversed.toList() : end, yard.ink.plain(Tone.snow2)));
    }
    for (final (u, v, long) in [(1.9, .72, 2.2), (5.2, .7, 2.0), (.5, .27, 1.7), (3.0, .25, 2.7), (7.2, .29, .9)]) {
      top.shape([
        (u, v * _rise),
        (u + long * .3, v * _rise - .05),
        (u + long, v * _rise - .02),
        (u + long * .7, v * _rise + .05),
        (u + long * .25, v * _rise + .06),
      ], Tone.snow2);
    }
  }

  void _stove() {
    const w = .65;
    final (left, near) = (Vec(-w / 2, -w / 2), Vec(w / 2, -w / 2));
    final (low, high) = (_ridge - 1.1, _ridge + .72);
    if (_snowy) _thawed();
    for (final (i, (corner, turn)) in [
      (left, const Vec(1, 0)),
      (near, const Vec(0, 1)),
      (left * -1, const Vec(-1, 0)),
      (near * -1, const Vec(0, -1)),
    ].indexed) {
      masonry(
        Pane(yard, _chimney + corner + Vec(0, 0, low), turn),
        0,
        0,
        w,
        high - low,
        seed: 6 + i,
        row: .18,
        wide: (.15, .31),
      );
    }
    yard.box(
      _chimney + Vec(-w / 2 - .07, -w / 2 - .07, high),
      _chimney + Vec(w / 2 + .07, w / 2 + .07, high + .12),
      Tone.step,
      top: Tone.iron,
    );
    yard.bodies.add(Cutout(_chimney + Vec(0, 0, high + .13), _smoke(yard.ink.plain(Tone.smoke, .7))));
  }

  // um den warmen Schornstein ist der Schnee weggetaut
  void _thawed() {
    final top = southRoof.lifted(_snowDeep);
    final u = _chimney.x + _half + _gable;
    final v = (_chimney.y + _deep + _over) / _run.$1;
    top
      ..shape([
        (u - .55, v - .5),
        (u - .2, v - .72),
        (u + .3, v - .66),
        (u + .56, v - .35),
        (u + .5, v + .45),
        (u - .5, v + .45),
      ], Tone.roof3)
      ..shape([
        (u - .46, v - .44),
        (u - .12, v - .6),
        (u + .3, v - .52),
        (u + .46, v - .3),
        (u + .4, v + .4),
        (u - .4, v + .4),
      ], Tone.roof);
  }

  void _lantern() {
    final (u, v) = (5.0, _foot + 1.98);
    front
      ..box(u - .035, v - .2, .07, .3, .03, Tone.iron)
      ..box(u - .02, v, .04, .045, .36, Tone.iron);
    final at = front.spot(u, v, .28);
    Vec p(double x, double y, double z) => at + Vec(x, y, z);
    final (w, r) = (.1, .13);
    yard
      ..box(p(-.015, -.015, -.12), p(.015, .015, 0), Tone.iron)
      ..box(p(-w, -w, -.5), p(w, w, -.22), Tone.lamp)
      ..box(p(-r, -r, -.55), p(r, r, -.5), Tone.iron);
    final eaves = [p(-r, -r, -.22), p(r, -r, -.22), p(r, r, -.22), p(-r, r, -.22)];
    for (var i = 0; i < 4; i++) {
      yard.face([eaves[i], eaves[(i + 1) % 4], p(0, 0, -.1)], Tone.iron);
    }
    for (final (x, y) in [(-w, -w), (w, -w), (w, w), (-w, w)]) {
      yard.box(p(x - .012, y - .012, -.5), p(x + .012, y + .012, -.22), Tone.iron);
    }
  }

  void _bench() {
    final (x0, x1, y1) = (5.65 - _half, 7.42 - _half, -_deep - .18);
    final y0 = y1 - .5;
    for (final x in [x0 + .12, x1 - .22]) {
      yard
        ..box(Vec(x, y1 - .06), Vec(x + .1, y1, .88), Tone.plank2)
        ..box(Vec(x, y0 + .05), Vec(x + .1, y0 + .14, .41), Tone.plank2)
        ..box(Vec(x + .01, y0 + .14, .14), Vec(x + .09, y1 - .06, .21), Tone.plank2);
    }
    for (final z in [.55, .74]) {
      yard.box(Vec(x0, y1 - .1, z), Vec(x1, y1 - .06, z + .14), Tone.plank);
    }
    for (final y in [y0, y0 + .2]) {
      yard.box(Vec(x0 - .05, y, .41), Vec(x1 + .05, y + .17, .46), Tone.plank);
    }
    if (_snowy) {
      yard
        ..drift(Vec(x0 - .04, y0 + .01, .46), Vec(x1 + .04, y0 + .37, .58))
        ..drift(Vec(x0, y1 - .1, .88), Vec(x1, y1, .95), .02);
    }
  }

  void _woodpile(Pane wall, double u0, double long, double high, int seed) {
    const deep = .42;
    final dice = Dice(seed);
    // vor dem Sockel, der steht 10 cm über
    final pile = Pane(yard, wall.spot(u0, 0, .1), wall.right);
    final ends = pile.box(0, 0, long, high - .02, deep, Tone.pileGap);
    var row = 0;
    for (var v = .1; v < high - .1; v += .181, row++) {
      for (var u = .05 + row % 2 * .09; u < long - .12;) {
        final d = math.min(dice.from(.165, .23), long - .04 - u);
        final split = dice.roll() < .45;
        final (corners, turn) = (split ? 3 : 6, dice.from(0, 6.28));
        final r = d / 2 + (split ? .017 : .004);
        ends.shape([
          for (var k = 0; k < corners; k++)
            if (turn + k * 2 * math.pi / corners case final angle)
              (u + d / 2 + math.cos(angle) * r, v + math.sin(angle) * math.min(r, .106)),
        ], dice.pick(const [Tone.split, Tone.split, Tone.split2, Tone.split3]));
        u += d + .01;
      }
    }
    // von der Seite sieht man die Scheite der Länge nach
    for (final side in [Pane(yard, pile.spot(0, 0), pile.out), Pane(yard, pile.spot(long, 0, deep), pile.out * -1)]) {
      for (var v = .02; v < high - .16; v += .15) {
        side.rect(.02, v, deep - .04, .13, dice.pick(const [Tone.split3, Tone.split3, Tone.plank2]));
      }
    }
    for (final u in [-.1, long]) {
      pile.box(u, 0, .1, high, deep + .02, Tone.plank2);
    }
    pile.box(-.15, high, long + .3, .08, deep + .1, Tone.plank);
    if (_snowy) _lies(wall, u0 - .13, high + .08, long + .26, deep + .18, .16);
  }

  void _flowerBox() {
    final (u, v) = (_windows.last - .58, _sill - .35);
    front.box(u + .15, v, .06, .1, .19, Tone.iron);
    front.box(u + .95, v, .06, .1, .19, Tone.iron);
    // vor dem Fensterbrett, sonst wachsen die Blumen hinein
    front.lifted(.18).box(u, v, 1.16, .21, .2, Tone.box).rect(u, v + .16, 1.16, .05, Tone.box2);
    final dice = Dice(23);
    int ink(Tone tone) => yard.ink.plain(tone);
    for (var i = 0; i < 9; i++) {
      final at = front.spot(u + .08 + i * .125, v + .215, .28);
      yard.bodies.add(
        Cutout(at, [
          for (var k = -1; k < 2; k++)
            ([(k * .045 - .04, 0), (k * .045 + .04, 0), (k * .055, dice.from(.1, .2))], ink(Tone.leaf)),
          if (!_snowy)
            for (var k = 0; k < 2; k++)
              if ((dice.from(-.06, .06), dice.from(.08, .2), dice.from(.035, .05)) case (final x, final z, final d))
                ([(x - d, z), (x, z - d), (x + d, z), (x, z + d)], ink((i + k) % 3 == 0 ? Tone.petal2 : Tone.petal)),
        ]),
      );
    }
    if (_snowy) _lies(front.lifted(.18), u, v + .21, 1.16, .2, .07);
  }
}

void masonry(
  Pane side,
  double u0,
  double v0,
  double long,
  double high, {
  required int seed,
  required double row,
  (double, double) wide = (.23, .5),
}) {
  final dice = Dice(seed);
  side.rect(u0, v0, long, high, Tone.mortar);
  final n = (high / row).round();
  final h = high / n;
  double nudge() => dice.from(0, .018);
  for (var j = 0; j < n; j++) {
    final v = v0 + j * h;
    for (var u = u0; u < u0 + long - .04;) {
      var w = math.min(dice.from(wide.$1, wide.$2), u0 + long - u);
      if (u0 + long - u - w < .12) w = u0 + long - u;
      side.shape([
        (u + .02 + nudge(), v + .02 + nudge()),
        (u + w * .55, v + .013),
        (u + w - .02 - nudge(), v + .02 + nudge()),
        (u + w - .013, v + h * .5),
        (u + w - .02 - nudge(), v + h - .02 - nudge()),
        (u + w * .5, v + h - .013),
        (u + .02 + nudge(), v + h - .02 - nudge()),
        (u + .013, v + h * .55),
      ], dice.pick(const [Tone.stone, Tone.stone, Tone.stone2, Tone.stone3]));
      u += w;
    }
  }
}

/// Kantiger Stein auf einer Fläche, [v] ist seine vordere Kante.
void rock(Yard yard, Pane on, double u, double v, double w, double h, Dice dice, {bool snowy = false}) {
  final foot = [
    for (final (a, b) in const [(0.0, .3), (.25, 0.0), (.75, .02), (1.0, .35), (.8, .8), (.3, .85)])
      (a + dice.from(-.07, .07), b + dice.from(-.07, .07)),
  ];
  final lean = dice.from(-.12, .12);
  List<Vec> ring(double wide, double high) => [
    for (final (a, b) in foot)
      on.spot(u + (.5 + lean * high + (a - .5) * wide) * w, v + (.42 + (b - .42) * wide) * w * .8, h * high),
  ];
  final rings = [ring(1, 0), ring(.84, .55), ring(.4, 1)];
  for (var r = 1; r < rings.length; r++) {
    for (var i = 0; i < foot.length; i++) {
      final k = (i + 1) % foot.length;
      final tone = snowy && r == 2 ? Tone.snow : Tone.stone;
      yard.face([rings[r - 1][i], rings[r - 1][k], rings[r][k], rings[r][i]], tone);
    }
  }
  yard.face(rings.last, snowy ? Tone.snow : Tone.stone3);
}

// Umriss, links und rechts gleich viele Punkte
List<(List<(double, double)>, int)> _smoke(int ink) {
  const left = [(-3, 0), (-3.7, 9), (-1.6, 17), (.8, 26), (3, 34), (8.4, 40), (13, 48), (19, 53.6), (28, 59)];
  const right = [(3, 0), (5.4, 6), (8.6, 11.4), (12, 19), (15, 27), (19.6, 34), (23, 43), (24.4, 50), (29, 59)];
  (double, double) at((num, num) p) => (p.$1 / _metre * 1.25, p.$2 / _metre * 1.25);
  return [
    for (var i = 1; i < left.length; i++) ([at(left[i - 1]), at(right[i - 1]), at(right[i]), at(left[i])], ink),
  ];
}
