import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/scene/eye.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/solid.dart';

void main() {
  test('eine Wiese, die bis unter die Kamera reicht, hat vorn keine Lücke', () {
    final eye = Eye(
      turn: .4,
      tilt: .3,
      far: 10,
      aim: const Vec(0, 0, 1),
      lens: 400,
      width: 400,
      height: 300,
      middle: 150,
    );
    final pen = Pen();
    Sheet([
      Face(const [Vec(-60, -60, 0), Vec(60, -60, 0), Vec(60, 60, 0), Vec(-60, 60, 0)], 0xFF95A872),
    ]).draw(eye, pen);
    bool covered(double x, double y) {
      for (var i = 0; i < pen.corners; i += 3) {
        final [ax, ay, bx, by, cx, cy] = pen.at.sublist(i * 2, i * 2 + 6);
        final sides = [
          (bx - ax) * (y - ay) - (by - ay) * (x - ax),
          (cx - bx) * (y - by) - (cy - by) * (x - bx),
          (ax - cx) * (y - cy) - (ay - cy) * (x - cx),
        ];
        if (sides.every((s) => s >= 0) || sides.every((s) => s <= 0)) return true;
      }
      return false;
    }

    // der Horizont liegt bei 26, bis 60 Meter Tiefe ist ab 60 alles Wiese
    for (var y = 60.0; y <= 300; y += 20) {
      for (var x = 1.0; x < 400; x += 21) {
        expect(covered(x, y), isTrue, reason: '$x, $y');
      }
    }
    expect(covered(200, 10), isFalse);
  });

  test('was ganz hinter der Kamera liegt, wird nicht gemalt', () {
    final eye = Eye(
      turn: 0,
      tilt: 0,
      far: 10,
      aim: const Vec(0, 0, 1),
      lens: 400,
      width: 400,
      height: 300,
      middle: 150,
    );
    final pen = Pen();
    Faces([
      Face(const [Vec(-1, -20, 0), Vec(1, -20, 0), Vec(1, -20, 2)], 0xFF000000),
    ]).draw(eye, pen, 0, 1);
    expect(pen.corners, 0);
  });
}
