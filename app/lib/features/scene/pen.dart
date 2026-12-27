import 'dart:typed_data';

import 'eye.dart';
import 'solid.dart';

/// Sammelt fertige Dreiecke in der Reihenfolge, in der sie gemalt werden.
class Pen {
  var at = Float32List(3 << 14);
  var ink = Int32List(3 << 13);
  var corners = 0;

  void clear() => corners = 0;

  @pragma('vm:prefer-inline')
  void triangle(double ax, double ay, double bx, double by, double cx, double cy, int color) {
    if (corners + 3 > ink.length) _grow();
    final i = corners * 2;
    at[i] = ax;
    at[i + 1] = ay;
    at[i + 2] = bx;
    at[i + 3] = by;
    at[i + 4] = cx;
    at[i + 5] = cy;
    ink[corners] = color;
    ink[corners + 1] = color;
    ink[corners + 2] = color;
    corners += 3;
  }

  void _grow() {
    at = Float32List(at.length * 2)..setAll(0, at);
    ink = Int32List(ink.length * 2)..setAll(0, ink);
  }
}

abstract interface class Drawn {
  void draw(Eye eye, Pen pen);
}

/// Etwas, das als Ganzes einsortiert wird und seine Teile selbst ordnet.
abstract class Body implements Drawn {
  Vec get at;
  double get wide;
  double get high;
}

/// Flächen als flache Zahlenreihen, damit je Bild nichts angelegt wird.
class Faces {
  Faces(List<Face> faces)
    : _start = Int32List(faces.length + 1),
      _ink = Int32List(faces.length),
      _at = Float64List(faces.fold(0, (n, f) => n + f.at.length * 3)) {
    var n = 0;
    for (final (i, face) in faces.indexed) {
      _ink[i] = face.ink;
      for (final p in face.at) {
        _at[n++] = p.x;
        _at[n++] = p.y;
        _at[n++] = p.z;
      }
      _start[i + 1] = n;
    }
  }

  final Int32List _start;
  final Int32List _ink;
  final Float64List _at;

  int get length => _ink.length;

  void draw(Eye eye, Pen pen, int from, int to) {
    final (at, right, up, fore) = (eye.at, eye.right, eye.up, eye.fore);
    final (ex, ey, ez) = (at.x, at.y, at.z);
    final (rx, ry) = (right.x, right.y);
    final (ux, uy, uz) = (up.x, up.y, up.z);
    final (fx, fy, fz) = (fore.x, fore.y, fore.z);
    final (lens, cx, cy) = (eye.lens, eye.width / 2, eye.middle);
    face:
    for (var i = from; i < to; i++) {
      var (ax, ay, bx, by) = (0.0, 0.0, 0.0, 0.0);
      final (first, end) = (_start[i], _start[i + 1]);
      final before = pen.corners;
      for (var k = first; k < end; k += 3) {
        final (x, y, z) = (_at[k] - ex, _at[k + 1] - ey, _at[k + 2] - ez);
        final deep = x * fx + y * fy + z * fz;
        if (deep < Eye.near) {
          pen.corners = before;
          _cut(eye, pen, i);
          continue face;
        }
        final size = lens / deep;
        final sx = cx + (x * rx + y * ry) * size;
        final sy = cy - (x * ux + y * uy + z * uz) * size;
        if (k == first) {
          ax = sx;
          ay = sy;
        } else if (k > first + 3) {
          pen.triangle(ax, ay, bx, by, sx, sy, _ink[i]);
        }
        bx = sx;
        by = sy;
      }
    }
  }

  // Fläche reicht hinter die Kamera: gemalt wird nur, was davor liegt
  void _cut(Eye eye, Pen pen, int i) {
    final kept = <(double, double)>[];
    void keep(Vec way) {
      final size = eye.lens / eye.fore.dot(way);
      kept.add((eye.width / 2 + eye.right.dot(way) * size, eye.middle - eye.up.dot(way) * size));
    }

    Vec way(int k) => Vec(_at[k], _at[k + 1], _at[k + 2]) - eye.at;
    final (first, end) = (_start[i], _start[i + 1]);
    var last = way(end - 3);
    var lastDeep = eye.fore.dot(last) - Eye.near;
    for (var k = first; k < end; k += 3) {
      final now = way(k);
      final deep = eye.fore.dot(now) - Eye.near;
      if (deep * lastDeep < 0) keep(last + (now - last) * (lastDeep / (lastDeep - deep)));
      if (deep >= 0) keep(now);
      last = now;
      lastDeep = deep;
    }
    for (var k = 2; k < kept.length; k++) {
      final ((ax, ay), (bx, by), (cx, cy)) = (kept.first, kept[k - 1], kept[k]);
      pen.triangle(ax, ay, bx, by, cx, cy, _ink[i]);
    }
  }
}

/// Flächen in fester Reihenfolge, für alles, was hinter oder unter der Szene liegt.
class Sheet implements Drawn {
  factory Sheet(List<Face> faces) {
    var (low, high) = (faces.first.at.first, faces.first.at.first);
    for (final face in faces) {
      for (final p in face.at) {
        low = Vec(p.x < low.x ? p.x : low.x, p.y < low.y ? p.y : low.y, p.z < low.z ? p.z : low.z);
        high = Vec(p.x > high.x ? p.x : high.x, p.y > high.y ? p.y : high.y, p.z > high.z ? p.z : high.z);
      }
    }
    return Sheet._(Faces(faces), (low + high) * .5, (high - low).length / 2);
  }

  Sheet._(this._faces, this._at, this._wide);

  final Faces _faces;
  final Vec _at;
  final double _wide;

  @override
  void draw(Eye eye, Pen pen) {
    if (eye.sees(_at, _wide)) _faces.draw(eye, pen, 0, _faces.length);
  }
}

/// Flache Form, die sich um die Hochachse immer zum Betrachter dreht.
class Cutout extends Body {
  Cutout(this.at, this.shapes) {
    for (final (shape, _) in shapes) {
      for (final (x, z) in shape) {
        if (x.abs() > wide) wide = x.abs();
        if (z > high) high = z;
      }
    }
  }

  @override
  final Vec at;
  final List<(List<(double, double)>, int)> shapes;
  @override
  double wide = 0;
  @override
  double high = 0;

  @override
  void draw(Eye eye, Pen pen) {
    final way = at - eye.at;
    final deep = eye.fore.dot(way);
    if (deep < Eye.near) return;
    final by = eye.lens / deep;
    final x0 = eye.width / 2 + eye.right.dot(way) * by;
    final y0 = eye.middle - eye.up.dot(way) * by;
    for (final (shape, ink) in shapes) {
      final (ax, az) = shape.first;
      for (var i = 2; i < shape.length; i++) {
        final ((bx, bz), (cx, cz)) = (shape[i - 1], shape[i]);
        pen.triangle(x0 + ax * by, y0 - az * by, x0 + bx * by, y0 - bz * by, x0 + cx * by, y0 - cz * by, ink);
      }
    }
  }
}
