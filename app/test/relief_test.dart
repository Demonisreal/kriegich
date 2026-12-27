import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/scene/eye.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/relief.dart';
import 'package:schritt/features/scene/solid.dart';

import 'depth.dart';

void main() {
  test('Reihenfolge stimmt im Gelände aus zufälligen Winkeln', () {
    const n = 24;
    const row = .87;
    final dice = math.Random(3);
    final heights = Float32List.fromList([for (var i = 0; i < n * n; i++) dice.nextDouble() * 3]);
    var next = 0;
    int side(Vec out) => 0xFF800000 + (out.x == 0 ? out.y.round() + 1 : out.x.round() + 4);
    final threes = <(int, int, int)>[];
    final land = Relief(
      wide: n,
      high: n,
      cell: 1,
      row: row,
      heights: heights,
      floor: -1,
      ink: (a, b, c, _) {
        threes.add((a, b, c));
        return 0xFF000000 + ++next;
      },
      wall: side,
    );
    final faces = [
      for (final (i, (a, b, c)) in threes.indexed) Face([land.knot(a), land.knot(b), land.knot(c)], 0xFF000001 + i),
      for (final (first, step) in const [(0, 1), (n - 1, n), (n * n - 1, -1), (n * n - n, -n)])
        for (var k = 0; k < n - 1; k++)
          if ((land.knot(first + k * step), land.knot(first + (k + 1) * step)) case (final a, final b))
            if (Vec(b.y - a.y, a.x - b.x).unit case final out)
              Face([Vec(a.x, a.y, -1), Vec(b.x, b.y, -1), b, a], side(out)),
    ];
    expect(faces.take(threes.length).every((f) => f.out.z > 0), isTrue);
    var (bad, clear, walls) = (0, 0, 0);
    for (var i = 0; i < 80; i++) {
      final eye = Eye(
        turn: dice.nextDouble() * 2 * math.pi,
        tilt: .15 + dice.nextDouble() * .8,
        // auch mitten über dem Gelände
        far: 9 + dice.nextDouble() * 30,
        aim: const Vec(12, 10, 3),
        lens: 400,
        width: 412,
        height: 309,
        middle: 155,
      );
      final (b, c) = wrongDepth(faces, land, eye, dice, 80);
      bad += b;
      clear += c;
      final pen = Pen();
      land.draw(eye, pen);
      if (pen.ink.take(pen.corners).any((ink) => ink & 0xFFFFFF >= 0x800000)) walls++;
    }
    debugPrint('Gelände: $bad von $clear Punkten falsch, Sockel in $walls Bildern');
    expect(clear, greaterThan(500));
    expect(walls, greaterThan(20));
    expect(bad, 0);
  });
}
