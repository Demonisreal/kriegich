import 'dart:math' as math;
import 'dart:typed_data';

import '../scene/eye.dart';
import '../scene/pen.dart';
import '../scene/solid.dart';
import 'dice.dart';
import 'hut_colors.dart';
import 'hut_yard.dart';

/// Nadelbaum aus gezackten Kränzen. Die ordnen sich von unten nach oben und je Kranz von hinten nach vorn.
class Conifer extends Body {
  Conifer(HutInk ink, this.at, this.high, int seed, {required bool larch, required bool snowy, required bool near})
    : _trunk = ink.plain(Tone.trunk) {
    final dice = Dice(seed);
    final n = larch ? (near ? 12 : 8) : (near ? 9 : 6);
    final girth = high * (larch ? .15 : .17);
    final tone = larch ? Tone.larch : Tone.spruce;
    for (var i = n; i > 0; i--) {
      final t = i / n;
      final wide = girth * math.pow(t, .8) * (larch && t > .85 ? .8 : 1);
      final low = high * (1 - .92 * t);
      final tall = high * .92 / n;
      final apex = Vec(at.x, at.y, at.z + low + tall * (larch ? 1.35 : 1.7));
      final (turn, tips) = (dice.from(0, 1), near ? 8 : 6);
      final rim = [
        for (var k = 0; k < tips * 2; k++)
          if (((k + turn) * math.pi / tips, wide * dice.from(.85, 1.12)) case (final angle, final out))
            Vec(
              at.x + math.cos(angle) * out * (k.isEven ? 1 : (larch ? .42 : .62)),
              at.y + math.sin(angle) * out * (k.isEven ? 1 : (larch ? .42 : .62)),
              at.z + low + (k.isEven ? dice.from(-.12, .05) : dice.from(.2, .34)) * tall,
            ),
      ];
      _tiers.add(_Tier(ink, apex, rim, tone, snowy));
    }
    wide = girth * 1.12;
  }

  @override
  final Vec at;
  @override
  final double high;
  @override
  late final double wide;

  final int _trunk;
  final _tiers = <_Tier>[];

  @override
  void draw(Eye eye, Pen pen) {
    final way = at - eye.at;
    if (eye.fore.dot(way) < wide + Eye.near || !eye.sees(at + Vec(0, 0, high / 2), high * .6)) return;
    final foot = eye.lens / eye.fore.dot(way);
    final (x, y) = (eye.width / 2 + eye.right.dot(way) * foot, eye.middle - eye.up.dot(way) * foot);
    final (w, h) = (high * .014 * foot, high * .15 * foot);
    pen
      ..triangle(x - w, y, x + w, y, x + w, y - h, _trunk)
      ..triangle(x - w, y, x + w, y - h, x - w, y - h, _trunk);
    final away = math.atan2(way.y, way.x);
    for (final tier in _tiers) {
      tier.draw(eye, pen, away);
    }
  }
}

class _Tier {
  _Tier(HutInk ink, this.apex, this.rim, Tone tone, this.snowy) {
    for (var i = 0; i < rim.length; i++) {
      final (a, b) = (rim[i], rim[(i + 1) % rim.length]);
      final out = (a - apex).cross(b - apex).unit;
      _ink.add(ink.on(out, tone));
      _snow.add(ink.on(out, Tone.snow));
    }
    _first = math.atan2(rim.first.y - apex.y, rim.first.x - apex.x);
  }

  final Vec apex;
  final List<Vec> rim;
  final bool snowy;
  final _ink = <int>[];
  final _snow = <int>[];
  late final double _first;

  // Platz für Spitze und Rand im Bild, alle Kränze malen nacheinander
  static final _x = Float64List(17);
  static final _y = Float64List(17);

  void draw(Eye eye, Pen pen, double away) {
    final n = rim.length;
    for (var i = 0; i <= n; i++) {
      final way = (i < n ? rim[i] : apex) - eye.at;
      final by = eye.lens / eye.fore.dot(way);
      _x[i] = eye.width / 2 + eye.right.dot(way) * by;
      _y[i] = eye.middle - eye.up.dot(way) * by;
    }
    final far = ((away - _first) / (2 * math.pi) * n).floor();
    for (var j = 0; j <= n ~/ 2; j++) {
      _facet((far + j) % n, pen);
      if (j > 0 && j < n ~/ 2) _facet((far - j) % n, pen);
    }
  }

  void _facet(int i, Pen pen) {
    final n = rim.length;
    final k = (i + 1) % n;
    final (px, py, ax, ay, bx, by) = (_x[n], _y[n], _x[i], _y[i], _x[k], _y[k]);
    if ((ax - px) * (by - py) - (ay - py) * (bx - px) >= 0) return;
    pen.triangle(px, py, ax, ay, bx, by, _ink[i]);
    if (!snowy || i % 5 == 3) return;
    const from = .6;
    const to = .86;
    final (ux, uy, vx, vy) = (ax - px, ay - py, bx - px, by - py);
    final (ax1, ay1, bx1, by1) = (px + ux * from, py + uy * from, px + vx * from, py + vy * from);
    final (ax2, ay2, bx2, by2) = (px + ux * to, py + uy * to, px + vx * to, py + vy * to);
    pen
      ..triangle(ax1, ay1, ax2, ay2, bx2, by2, _snow[i])
      ..triangle(ax1, ay1, bx2, by2, bx1, by1, _snow[i]);
  }
}
