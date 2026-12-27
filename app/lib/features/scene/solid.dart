import 'dart:math' as math;

const tight = 2e-4;

/// x nach rechts, y nach hinten, z nach oben, alles in Metern.
class Vec {
  const Vec(this.x, this.y, [this.z = 0]);

  final double x;
  final double y;
  final double z;

  Vec operator +(Vec o) => Vec(x + o.x, y + o.y, z + o.z);
  Vec operator -(Vec o) => Vec(x - o.x, y - o.y, z - o.z);
  Vec operator *(double by) => Vec(x * by, y * by, z * by);

  double dot(Vec o) => x * o.x + y * o.y + z * o.z;
  Vec cross(Vec o) => Vec(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  double get length => math.sqrt(dot(this));
  Vec get unit => this * (1 / length);
}

/// Ebenes, konvexes Vieleck, von außen gesehen gegen den Uhrzeiger.
class Face {
  Face(this.at, this.ink) : out = _outward(at) {
    off = out.dot(at.first);
  }

  Face._part(this.at, Face whole) : ink = whole.ink, out = whole.out, off = whole.off;

  final List<Vec> at;
  final int ink;
  final Vec out;
  late final double off;

  Face? cut(Vec up, double off) {
    final part = above(at, up, off);
    return part.isEmpty ? null : Face._part(part, this);
  }
}

Vec _outward(List<Vec> at) {
  var sum = const Vec(0, 0);
  for (var i = 2; i < at.length; i++) {
    sum += (at[i - 1] - at.first).cross(at[i] - at.first);
  }
  return sum.unit;
}

/// Der Teil eines konvexen Vielecks, der auf der Seite [up] der Ebene liegt.
List<Vec> above(List<Vec> at, Vec up, double off) {
  final kept = <Vec>[];
  for (var i = 0; i < at.length; i++) {
    final (a, b) = (at[i], at[(i + 1) % at.length]);
    final (da, db) = (up.dot(a) - off, up.dot(b) - off);
    if (da >= -tight) kept.add(a);
    if ((da > tight && db < -tight) || (da < -tight && db > tight)) kept.add(a + (b - a) * (da / (da - db)));
  }
  return kept.length < 3 ? const [] : kept;
}

/// Schnitt zweier konvexer Flächen im Grundriss, [shape] behält seine Höhe.
List<Vec> within(List<Vec> shape, List<Vec> border) {
  var left = shape;
  for (var i = 0; i < border.length && left.isNotEmpty; i++) {
    final way = border[(i + 1) % border.length] - border[i];
    final long = math.sqrt(way.x * way.x + way.y * way.y);
    if (long < tight) continue;
    final inward = Vec(-way.y / long, way.x / long);
    left = above(left, inward, inward.x * border[i].x + inward.y * border[i].y);
  }
  return left;
}
