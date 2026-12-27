import 'dart:math' as math;

import 'eye.dart';
import 'pen.dart';
import 'solid.dart';

/// BSP-Baum: einmal je Szene gebaut, liefert er für jeden Standpunkt die genaue Reihenfolge von hinten nach vorn.
class Grove implements Drawn {
  Grove(List<Face> faces, [List<Body> bodies = const []]) {
    final sorted = <Face>[];
    _root = _grow([for (final f in faces) _Thing.face(f), for (final b in bodies) _Thing.body(b)], sorted);
    _faces = Faces(sorted);
  }

  _Node? _root;
  late final Faces _faces;

  @override
  void draw(Eye eye, Pen pen) => _walk(_root, eye, pen);

  void _walk(_Node? node, Eye eye, Pen pen) {
    if (node == null) return;
    if (node.body case final body?) {
      body.draw(eye, pen);
      return;
    }
    final side = node.up.dot(eye.at) - node.off;
    _walk(side > 0 ? node.behind : node.front, eye, pen);
    if (side > 0) {
      _faces.draw(eye, pen, node.from, node.turned);
    } else if (side < 0) {
      _faces.draw(eye, pen, node.turned, node.to);
    }
    _walk(side > 0 ? node.front : node.behind, eye, pen);
  }
}

class _Node {
  _Node(this.up, this.off);

  _Node.leaf(this.body) : up = const Vec(0, 0), off = 0;

  final Vec up;
  final double off;
  Body? body;
  _Node? front;
  _Node? behind;

  // from bis turned zeigen nach vorn, turned bis to nach hinten
  var from = 0;
  var turned = 0;
  var to = 0;
}

class _Thing {
  _Thing.face(Face this.face) : body = null, low = _least(face.at, math.min), high = _least(face.at, math.max);

  _Thing.body(Body this.body)
    : face = null,
      low = body.at - Vec(body.wide, body.wide),
      high = body.at + Vec(body.wide, body.wide, body.high);

  final Face? face;
  final Body? body;
  final Vec low;
  final Vec high;

  _Side side(Vec up, double off) {
    if (face case final face?) return _side(face.at, up, off);
    final half = (high - low) * .5;
    final reach = up.x.abs() * half.x + up.y.abs() * half.y + up.z.abs() * half.z;
    final from = up.dot(low + half) - off;
    return from > reach - tight
        ? _Side.front
        : from < tight - reach
        ? _Side.behind
        : _Side.across;
  }
}

Vec _least(List<Vec> at, double Function(double, double) of) =>
    at.reduce((a, b) => Vec(of(a.x, b.x), of(a.y, b.y), of(a.z, b.z)));

const _axes = [Vec(1, 0), Vec(0, 1), Vec(0, 0, 1)];

_Node? _grow(List<_Thing> things, List<Face> sorted) {
  if (things.isEmpty) return null;
  if (things case [_Thing(:final body?)]) return _Node.leaf(body);

  var (Vec up, double off, double cost) = (const Vec(0, 0), 0.0, double.infinity);
  // Lücken zuerst: eine Ebene, die nichts zerschneidet
  for (final axis in _axes) {
    final along = [...things]..sort((a, b) => axis.dot(a.low).compareTo(axis.dot(b.low)));
    var reach = axis.dot(along.first.high);
    for (var i = 1; i < along.length; i++) {
      if (axis.dot(along[i].low) >= reach - tight && (along.length - 2 * i).abs() < cost) {
        (up, off, cost) = (axis, reach, (along.length - 2 * i).abs().toDouble());
      }
      reach = math.max(reach, axis.dot(along[i].high));
    }
  }
  final faces = [for (final t in things) ?t.face];
  final gap = cost;
  final step = math.max(1, faces.length ~/ 24);
  for (var i = 0; gap > things.length * .7 && i < faces.length; i += step) {
    final by = faces[i];
    var (front, behind, split) = (0, 0, 0);
    for (final t in things) {
      switch (t.side(by.out, by.off)) {
        case _Side.front:
          front++;
        case _Side.behind:
          behind++;
        case _Side.across:
          // Bäume lassen sich nicht zerschneiden, dann lieber jede andere Ebene
          split += t.body == null ? 6 : 100000;
        case _Side.on:
      }
    }
    final price = (front - behind).abs() + split.toDouble();
    if (price < cost) (up, off, cost) = (by.out, by.off, price);
  }
  if (cost.isInfinite) return _apart(things, sorted);

  if (cost == gap) {
    final (low, high) = (<_Thing>[], <_Thing>[]);
    for (final t in things) {
      (up.dot(t.high) <= off + tight ? low : high).add(t);
    }
    if (low.isNotEmpty && high.isNotEmpty) {
      return _Node(up, off)
        ..behind = _grow(low, sorted)
        ..front = _grow(high, sorted);
    }
  }

  final node = _Node(up, off);
  final (front, behind) = (<_Thing>[], <_Thing>[]);
  final (facing, turned) = (<Face>[], <Face>[]);
  for (final t in things) {
    final face = t.face;
    if (face == null) {
      (up.dot((t.low + t.high) * .5) > off ? front : behind).add(t);
      continue;
    }
    switch (_side(face.at, up, off)) {
      case _Side.on:
        (face.out.dot(up) > 0 ? facing : turned).add(face);
      case _Side.front:
        front.add(t);
      case _Side.behind:
        behind.add(t);
      case _Side.across:
        if (face.cut(up, off) case final part?) front.add(_Thing.face(part));
        if (face.cut(up * -1, -off) case final part?) behind.add(_Thing.face(part));
    }
  }
  node.from = sorted.length;
  sorted.addAll(facing);
  node.turned = sorted.length;
  sorted.addAll(turned);
  node.to = sorted.length;
  return node
    ..behind = _grow(behind, sorted)
    ..front = _grow(front, sorted);
}

// zwei Körper ohne Lücke dazwischen: Mittelsenkrechte
_Node _apart(List<_Thing> things, List<Face> sorted) {
  final (a, b) = (things.first.body!.at, things.last.body!.at);
  final up = Vec(b.x - a.x, b.y - a.y).unit;
  final off = up.dot((a + b) * .5);
  return _Node(up, off)
    ..behind = _grow([
      for (final t in things)
        if (up.dot(t.body!.at) <= off) t,
    ], sorted)
    ..front = _grow([
      for (final t in things)
        if (up.dot(t.body!.at) > off) t,
    ], sorted);
}

enum _Side { front, behind, on, across }

_Side _side(List<Vec> at, Vec up, double off) {
  var (front, behind) = (false, false);
  for (final p in at) {
    final d = up.dot(p) - off;
    if (d > tight) front = true;
    if (d < -tight) behind = true;
  }
  return switch ((front, behind)) {
    (true, true) => _Side.across,
    (true, false) => _Side.front,
    (false, true) => _Side.behind,
    _ => _Side.on,
  };
}
