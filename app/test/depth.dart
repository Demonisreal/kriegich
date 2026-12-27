import 'dart:math' as math;

import 'package:schritt/features/scene/eye.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/solid.dart';

// Gegenprobe je Bildpunkt: Was der Zeichner zuletzt malt, muss das sein, was ein Sehstrahl zuerst trifft
(int, int) wrongDepth(List<Face> faces, Drawn drawn, Eye eye, math.Random dice, int points) {
  final pen = Pen()..clear();
  drawn.draw(eye, pen);
  int painted(double x, double y) {
    for (var i = pen.corners - 3; i >= 0; i -= 3) {
      final [ax, ay, bx, by, cx, cy] = pen.at.sublist(i * 2, i * 2 + 6);
      final (p, q, r) = (
        (bx - ax) * (y - ay) - (by - ay) * (x - ax),
        (cx - bx) * (y - by) - (cy - by) * (x - bx),
        (ax - cx) * (y - cy) - (ay - cy) * (x - cx),
      );
      if ((p >= 0 && q >= 0 && r >= 0) || (p <= 0 && q <= 0 && r <= 0)) return pen.ink[i] & 0xFFFFFFFF;
    }
    return 0;
  }

  int hit(double x, double y) {
    final ray = eye.fore + eye.right * ((x - eye.width / 2) / eye.lens) + eye.up * ((eye.middle - y) / eye.lens);
    var (nearest, ink) = (double.infinity, 0);
    for (final face in faces) {
      final toward = face.out.dot(ray);
      if (toward >= 0) continue;
      final far = (face.off - face.out.dot(eye.at)) / toward;
      if (far < Eye.near || far > nearest + 1e-3) continue;
      final p = eye.at + ray * far;
      var inside = true;
      for (var i = 0; inside && i < face.at.length; i++) {
        final (a, b) = (face.at[i], face.at[(i + 1) % face.at.length]);
        inside = (b - a).cross(p - a).dot(face.out) >= 0;
      }
      if (inside) (nearest, ink) = (math.min(far, nearest), face.ink);
    }
    return ink;
  }

  var (bad, clear) = (0, 0);
  for (var i = 0; i < points; i++) {
    final (x, y) = (dice.nextDouble() * eye.width, dice.nextDouble() * eye.height);
    final seen = hit(x, y);
    // genau auf Kanten entscheidet die Rundung, die zählen nicht
    final edge = [(.04, 0), (-.04, 0), (0, .04), (0, -.04)].any((d) => hit(x + d.$1, y + d.$2) != seen);
    if (edge || seen == 0) continue;
    clear++;
    if (painted(x, y) != seen) bad++;
  }
  return (bad, clear);
}
