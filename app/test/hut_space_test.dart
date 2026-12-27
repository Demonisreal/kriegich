import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/animation.dart' show AlwaysStoppedAnimation;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/hut/hut.dart';
import 'package:schritt/features/hut/hut_around.dart';
import 'package:schritt/features/hut/hut_colors.dart';
import 'package:schritt/features/hut/hut_solid.dart';
import 'package:schritt/features/hut/hut_space.dart';
import 'package:schritt/features/hut/hut_yard.dart';
import 'package:schritt/features/scene/eye.dart';
import 'package:schritt/features/scene/grove.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/scene_painter.dart';
import 'package:schritt/features/scene/solid.dart';
import 'package:schritt/src/rust/api/hut.dart' show HutSeason;

import 'depth.dart';

final _every = HutPart.values.toSet();

class _Block extends Body {
  _Block(Body like, int ink) : at = like.at, wide = like.wide, high = like.high {
    final yard = Yard(HutInk(HutSeason.summer, night: false, lit: false));
    final reach = wide * math.sqrt1_2;
    yard.box(at - Vec(reach, reach), at + Vec(reach, reach, high), Tone.log);
    faces = [for (final face in yard.faces) Face(face.at, ink)];
  }

  @override
  final Vec at;
  @override
  final double wide;
  @override
  final double high;
  late final List<Face> faces;

  @override
  void draw(Eye eye, Pen pen) {
    final flat = Faces(faces);
    for (final (i, face) in faces.indexed) {
      if (face.out.dot(eye.at) > face.off) flat.draw(eye, pen, i, i + 1);
    }
  }
}

(Yard, Yard) _yards(HutSeason season) {
  final ink = HutInk(season, night: false, lit: false);
  final (house, trees) = (Yard(ink), Yard(ink));
  HutHouse(house, _every, season).build();
  HutLand(ink, season).plant(trees);
  return (house, trees);
}

Future<List<int>> _shot(List<Drawn> scene, double turn) async {
  const size = ui.Size(412, 309);
  final recorder = ui.PictureRecorder();
  ScenePainter(
    scene: scene,
    eye: AlwaysStoppedAnimation(hutEye(degrees(turn))),
    sky: const ui.Color(0xFFFF00FF),
  ).paint(ui.Canvas(recorder), size);
  final image = recorder.endRecording().toImageSync(412, 309);
  final bytes = (await image.toByteData())!;
  image.dispose();
  return bytes.buffer.asUint32List();
}

void main() {
  test('Reihenfolge stimmt aus zufälligen Winkeln', () {
    final dice = math.Random(7);
    for (final season in const [HutSeason.summer, HutSeason.winter]) {
      final (yard, trees) = _yards(season);
      final faces = [
        for (final (i, face) in [...yard.faces, ...trees.faces].indexed) Face(face.at, 0xFF000000 + i + 1),
      ];
      // für Bäume, Blumen und Rauch steht je ein Klotz in ihrer Größe
      final blocks = [
        for (final (i, body) in [...yard.bodies, ...trees.bodies].indexed) _Block(body, 0xFF800000 + i),
      ];
      final grove = Grove(faces, blocks);
      final all = [...faces, for (final block in blocks) ...block.faces];
      var (bad, clear) = (0, 0);
      for (var i = 0; i < 60; i++) {
        final eye = hutEye(dice.nextDouble() * 2 * math.pi, .05 + dice.nextDouble() * .55);
        final (b, c) = wrongDepth(all, grove, eye, dice, 120);
        bad += b;
        clear += c;
      }
      expect(clear, greaterThan(500));
      expect(bad, 0, reason: season.name);
      // ohne Baum muss die Gegenprobe anschlagen, sonst prüft sie nichts
      expect(wrongDepth(faces, Sheet(faces), hutEye(2.4), dice, 200).$1, greaterThan(5));
    }
  });

  testWidgets('kein Baum verdeckt mehr als ein Zehntel der Hütte, egal von wo', (tester) async {
    await tester.runAsync(() async {
      final (house, trees) = _yards(HutSeason.summer);
      final alone = [Grove(house.faces, house.bodies)];
      final among = [
        Grove([...house.faces, ...trees.faces], [...house.bodies, ...trees.bodies]),
      ];
      for (var turn = 0.0; turn < 360; turn += 5) {
        final (bare, full) = (await _shot(alone, turn), await _shot(among, turn));
        var (hut, hidden) = (0, 0);
        for (var i = 0; i < bare.length; i++) {
          if (bare[i] == bare.first) continue;
          hut++;
          if (bare[i] != full[i]) hidden++;
        }
        expect(hut, greaterThan(15000));
        expect(hidden / hut, lessThan(.1), reason: 'bei $turn°');
      }
    });
  });

  testWidgets('jedes Teil ist im Bild, der Holzstapel auch von hinten', (tester) async {
    await tester.runAsync(() async {
      Future<int> changed(HutPart part, double turn) async {
        Future<List<int>> of(Set<HutPart> parts) =>
            _shot(hutSpace(HutScene(parts: parts, season: HutSeason.summer, night: false)), turn);
        final (bare, full) = (await of({}), await of({part}));
        return [
          for (var i = 0; i < bare.length; i++)
            if (bare[i] != full[i]) i,
        ].length;
      }

      for (final part in HutPart.values) {
        expect(await changed(part, 20), greaterThan(80), reason: part.id);
      }
      expect(await changed(HutPart.woodpile, 180), greaterThan(1000));
    });
  });

  test('gleich ist eine Szene nur mit denselben Teilen und demselben Licht', () {
    HutScene scene(Set<HutPart> parts, [HutSeason season = HutSeason.summer, bool night = false, bool lit = false]) =>
        HutScene(parts: parts, season: season, night: night, lit: lit);
    final now = scene({HutPart.bench, HutPart.stove});
    expect(now, scene({HutPart.stove, HutPart.bench}));
    expect(now.hashCode, scene({HutPart.stove, HutPart.bench}).hashCode);
    for (final other in [
      scene({HutPart.stove}),
      scene(now.parts, HutSeason.autumn),
      scene(now.parts, HutSeason.summer, true),
      scene(now.parts, HutSeason.summer, false, true),
    ]) {
      expect(now, isNot(other));
    }
  });
}
