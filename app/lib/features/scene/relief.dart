import 'dart:math' as math;
import 'dart:typed_data';

import 'eye.dart';
import 'pen.dart';
import 'solid.dart';

extension Spotting on Eye {
  /// Wo [at] im Bild liegt.
  (double, double) spot(Vec at) {
    final way = at - this.at;
    final size = lens / fore.dot(way);
    return (width / 2 + right.dot(way) * size, middle - up.dot(way) * size);
  }
}

/// Gelände aus einem Höhenraster auf einem Sockel. Ungerade Zeilen sind um eine halbe Weite nach rechts versetzt.
class Relief implements Drawn {
  Relief({
    required this.wide,
    required this.high,
    required this.cell,
    required this.row,
    required this.heights,
    required this.floor,
    required int Function(int a, int b, int c, Vec out) ink,
    required int Function(Vec out) wall,
    this.edge,
  }) : _ink = Int32List((wide - 1) * (high - 1) * 2),
       _front = Uint8List((wide - 1) * (high - 1) * 2),
       _sx = Float32List(wide * high),
       _sy = Float32List(wide * high) {
    for (final z in heights) {
      if (z > _peak) _peak = z;
    }
    for (var t = 0; t < _ink.length; t++) {
      final (a, b, c) = _corners(t);
      final at = knot(a);
      _ink[t] = ink(a, b, c, (knot(b) - at).cross(knot(c) - at).unit);
    }
    Faces side(Iterable<int> knots, Vec out) {
      final along = [...knots];
      Vec low(int k) => Vec(knot(k).x, knot(k).y, floor);
      return Faces([
        for (var i = 1; i < along.length; i++)
          Face([low(along[i - 1]), low(along[i]), knot(along[i]), knot(along[i - 1])], wall(out)),
      ]);
    }

    final (last, back) = (wide - 1, (high - 1) * wide);
    _walls = [
      side([for (var i = 0; i < wide; i++) i], const Vec(0, -1)),
      side([for (var j = 0; j < high; j++) j * wide + last], const Vec(1, 0)),
      side([for (var i = last; i >= 0; i--) back + i], const Vec(0, 1)),
      side([for (var j = high - 1; j >= 0; j--) j * wide], const Vec(-1, 0)),
    ];
  }

  final int wide;
  final int high;

  /// Abstand der Punkte in einer Zeile.
  final double cell;

  /// Abstand der Zeilen.
  final double row;

  /// Zeile für Zeile von vorn nach hinten.
  final Float32List heights;

  /// Unterkante des Sockels.
  final double floor;

  /// Farbe der Linie, wo ein Grat vor viel Tiefe steht.
  final int? edge;

  final Int32List _ink;
  final Uint8List _front;
  final Float32List _sx;
  final Float32List _sy;
  var _peak = double.negativeInfinity;
  late final List<Faces> _walls;

  static const _edgeWide = .5;

  int get _strip => (wide - 1) * 2;

  double get left => cell / 2;
  double get right => (wide - 1) * cell;
  double get back => (high - 1) * row;

  // die halbe Weite am Rand ist gekappt, sonst wäre er gezackt
  @pragma('vm:prefer-inline')
  double _x(int i, int j) => math.min(math.max(i + (j & 1) / 2, .5), wide - 1) * cell;

  Vec knot(int k) => Vec(_x(k % wide, k ~/ wide), (k ~/ wide) * row, heights[k]);

  // je Zelle erst das linke, dann das rechte Dreieck
  (int, int, int) _corners(int t) {
    final j = t ~/ _strip;
    final sw = j * wide + t % _strip ~/ 2;
    final (se, nw, ne) = (sw + 1, sw + wide, sw + wide + 1);
    return switch ((j.isEven, t.isEven)) {
      (true, true) => (sw, se, nw),
      (true, false) => (se, ne, nw),
      (false, true) => (sw, ne, nw),
      (false, false) => (sw, se, ne),
    };
  }

  /// Höhe zwischen den Punkten, nur in der gekappten halben Zelle am Rand ungefähr.
  double heightAt(double x, double y) {
    final j = (y / row).floor().clamp(0, high - 2);
    final v = y / row - j;
    // schräg gemessen wird aus den versetzten Zeilen ein gerades Raster
    final p = x / cell - (j.isEven ? v : 1 - v) / 2;
    final i = p.floor().clamp(0, wide - 2);
    final f = p - i;
    final sw = j * wide + i;
    final (a, b) = (heights[sw], heights[sw + 1]);
    final (c, d) = (heights[sw + wide], heights[sw + wide + 1]);
    if (j.isEven) return f + v <= 1 ? a + (b - a) * f + (c - a) * v : d + (c - d) * (1 - f) + (b - d) * (1 - v);
    return f >= v ? a + (b - a) * f + (d - b) * v : a + (d - c) * f + (c - a) * v;
  }

  bool _over(double x, double y) => x >= left && x <= right && y >= 0 && y <= back;

  /// Ob von [from] aus etwas vor [spot] liegt. Was nur knapp hinter einem Grat liegt, gilt noch als zu sehen.
  bool hides(Vec spot, Vec from) {
    final way = from - spot;
    final step = cell / 2 / math.sqrt(way.x * way.x + way.y * way.y);
    for (var s = step; s < 1; s += step) {
      final (x, y, z) = (spot.x + way.x * s, spot.y + way.y * s, spot.z + way.z * s + cell * .42);
      if (z > _peak || !_over(x, y)) return false;
      if (heightAt(x, y) > z) return true;
    }
    return false;
  }

  // sonst bekäme jede kleine Kuppe einen Strich
  bool _standsOut(int a, int b, Vec from) {
    final at = (knot(a) + knot(b)) * .5;
    final way = at - from;
    final step = cell / math.sqrt(way.x * way.x + way.y * way.y);
    for (var k = 1; k <= 8; k++) {
      final (x, y) = (at.x + way.x * step * k, at.y + way.y * step * k);
      if (!_over(x, y)) return true;
      if (heightAt(x, y) > at.z + way.z * step * k) return false;
    }
    return true;
  }

  /// Was das Bild von [eye] aus einnimmt.
  ({double left, double top, double right, double bottom}) reach(Eye eye) {
    _project(eye);
    var (l, t, r, b) = (_sx[0], _sy[0], _sx[0], _sy[0]);
    void grow(double x, double y) {
      l = math.min(l, x);
      r = math.max(r, x);
      t = math.min(t, y);
      b = math.max(b, y);
    }

    for (var k = 0; k < _sx.length; k++) {
      grow(_sx[k], _sy[k]);
    }
    for (final (x, y) in [(left, 0.0), (right, 0.0), (left, back), (right, back)]) {
      final at = eye.spot(Vec(x, y, floor));
      grow(at.$1, at.$2);
    }
    return (left: l, top: t, right: r, bottom: b);
  }

  @override
  void draw(Eye eye, Pen pen) {
    _project(eye);
    _turnToward();
    // Zeile für Zeile auf das Auge zu, von beiden Seiten; der Sockel steht vor allem
    final own = (eye.at.y / row).floor().clamp(-1, high - 1);
    for (var j = 0; j < own; j++) {
      _drawStrip(j, eye.at, pen);
    }
    for (var j = high - 2; j >= math.max(own, 0); j--) {
      _drawStrip(j, eye.at, pen);
    }
    final outside = [eye.at.y < 0, eye.at.x > right, eye.at.y > back, eye.at.x < left];
    for (final (i, wall) in _walls.indexed) {
      if (outside[i]) wall.draw(eye, pen, 0, wall.length);
    }
  }

  // Zwei Nachbarn trennt ihre gemeinsame Kante, zuerst kommt der, der vom Auge aus dahinter liegt
  void _drawStrip(int j, Vec from, Pen pen) {
    final share = from.y / row - j;
    var start = 0;
    for (var k = 0; k < _strip; k++) {
      if (k < _strip - 1) {
        final (near, far) = _between(j, k);
        final (a, b) = (_x(near - j * wide, j), _x(far - (j + 1) * wide, j + 1));
        if (from.x <= a + (b - a) * share) continue;
      }
      for (var n = k; n >= start; n--) {
        _triangle(j, n, from, pen);
      }
      start = k + 1;
    }
  }

  // Kante zwischen dem k-ten Dreieck der Zeile und dem nächsten, vorderer Punkt zuerst
  @pragma('vm:prefer-inline')
  (int, int) _between(int j, int k) {
    final sw = j * wide + (k >> 1);
    if (k.isOdd) return (sw + 1, sw + 1 + wide);
    return j.isEven ? (sw + 1, sw + wide) : (sw, sw + wide + 1);
  }

  void _triangle(int j, int k, Vec from, Pen pen) {
    final t = j * _strip + k;
    if (_front[t] == 0) return;
    final (a, b, c) = _corners(t);
    pen.triangle(_sx[a], _sy[a], _sx[b], _sy[b], _sx[c], _sy[c], _ink[t]);
    if (k > 0 && _front[t - 1] == 0) {
      final (near, far) = _between(j, k - 1);
      _crest(near, far, from, pen);
    }
    if (k < _strip - 1 && _front[t + 1] == 0) {
      final (near, far) = _between(j, k);
      _crest(near, far, from, pen);
    }
    // die dritte Kante liegt auf der Zeile davor oder dahinter
    final ahead = j.isEven == k.isEven;
    final beside = ahead ? t - _strip : t + _strip;
    if (beside >= 0 && beside < _front.length && _front[beside] == 0) {
      final west = (ahead ? j : j + 1) * wide + (k >> 1);
      _crest(west, west + 1, from, pen);
    }
  }

  void _crest(int a, int b, Vec from, Pen pen) {
    final edge = this.edge;
    if (edge == null || !_standsOut(a, b, from)) return;
    final (ax, ay, bx, by) = (_sx[a], _sy[a], _sx[b], _sy[b]);
    final long = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
    if (long == 0) return;
    final (u, v) = ((ay - by) / long * _edgeWide / 2, (bx - ax) / long * _edgeWide / 2);
    pen
      ..triangle(ax + u, ay + v, bx + u, by + v, bx - u, by - v, edge)
      ..triangle(ax + u, ay + v, bx - u, by - v, ax - u, ay - v, edge);
  }

  void _turnToward() {
    for (var t = 0; t < _front.length; t++) {
      final (a, b, c) = _corners(t);
      final (ax, ay) = (_sx[a], _sy[a]);
      // NaN steht für hinter der Kamera und fällt hier mit den Rückseiten heraus
      _front[t] = (_sx[b] - ax) * (_sy[c] - ay) - (_sy[b] - ay) * (_sx[c] - ax) < 0 ? 1 : 0;
    }
  }

  void _project(Eye eye) {
    final (at, right, up, fore) = (eye.at, eye.right, eye.up, eye.fore);
    final (lens, cx, cy) = (eye.lens, eye.width / 2, eye.middle);
    var k = 0;
    for (var j = 0; j < high; j++) {
      final y = j * row - at.y;
      for (var i = 0; i < wide; i++, k++) {
        final x = _x(i, j) - at.x;
        final z = heights[k] - at.z;
        final deep = x * fore.x + y * fore.y + z * fore.z;
        if (deep < Eye.near) {
          _sx[k] = double.nan;
          continue;
        }
        _sx[k] = cx + (x * right.x + y * right.y) * lens / deep;
        _sy[k] = cy - (x * up.x + y * up.y + z * up.z) * lens / deep;
      }
    }
  }
}
