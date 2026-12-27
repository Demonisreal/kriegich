import 'dart:async';

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/hut/hut.dart';
import 'package:schritt/features/hut/hut_picture.dart';
import 'package:schritt/features/hut/hut_space.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/turn_view.dart';
import 'package:schritt/src/rust/api/hut.dart' show HutSeason;

void main() {
  final every = HutPart.values.toSet();
  final said = <bool>[];
  late Turning turning;
  setUp(said.clear);

  Future<void> show(
    WidgetTester tester,
    HutScene scene, {
    HutRaise? raise,
    double turn = 20,
    bool still = false,
    bool settle = true,
  }) async {
    if (find.byType(HutPicture).evaluate().isEmpty) {
      tester.view
        ..physicalSize = const Size(412, 309)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      turning = Turning(vsync: tester, eyeAt: hutEye, words: hutSeen, start: degrees(turn), level: hutTilt);
      addTearDown(turning.dispose);
    }
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: const Size(412, 309), disableAnimations: still),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: HutPicture(
            scene,
            turning: turning,
            onDrawn: said.add,
            raise: raise ?? (scene) async => hutSpace(scene),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  HutScene scene(Set<HutPart> parts, [HutSeason season = HutSeason.summer, bool night = false, bool lit = false]) =>
      HutScene(parts: parts, season: season, night: night, lit: lit);

  Finder layers() => find.descendant(of: find.byType(HutPicture), matching: find.byType(CustomPaint));

  for (final (name, look, turn) in [
    ('fruehling', scene(every, HutSeason.spring), 20.0),
    ('sommer-hinten', scene(every), 200.0),
    ('herbst-rechts', scene(every, HutSeason.autumn), 75.0),
    ('winter', scene(every, HutSeason.winter), 20.0),
    ('winter-nacht', scene(every, HutSeason.winter, true), 340.0),
    ('leer-ruhig', scene({}, HutSeason.summer, false, true), 20.0),
  ]) {
    testWidgets('Bild $name', (tester) async {
      await show(tester, look, turn: turn);
      await expectLater(find.byType(HutPicture), matchesGoldenFile('goldens/hut/$name.png'));
    });
  }

  testWidgets('gebaut wird nebenher, bis dahin steht nur der Himmel', (tester) async {
    await show(tester, scene({HutPart.bench}), raise: hutSpaceAside);
    expect(layers(), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    for (var i = 0; i < 100 && said.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(layers(), findsOneWidget);
    expect(said, [true]);
  });

  testWidgets('dieselben Werte noch einmal bauen und zeichnen nichts', (tester) async {
    int painted() {
      final box = tester.renderObject<RenderRepaintBoundary>(
        find.ancestor(of: layers(), matching: find.byType(RepaintBoundary)).first,
      );
      return box.debugSymmetricPaintCount + box.debugAsymmetricPaintCount;
    }

    await show(tester, scene({HutPart.bench}));
    final before = painted();
    for (var i = 0; i < 5; i++) {
      await show(tester, scene({HutPart.bench}));
    }
    expect((painted(), said.length), (before, 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('ein neues Teil blendet einmal ein und steht dann', (tester) async {
    await show(tester, scene({HutPart.lantern}));
    turning.by(1, 0);
    await show(tester, scene({HutPart.lantern, HutPart.bench}), settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(layers(), findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(layers(), findsOneWidget);
    expect(turning.turn, degrees(20) + 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('mit reduzierter Bewegung steht das Teil gleich da', (tester) async {
    await show(tester, scene({}), still: true);
    await show(tester, scene({HutPart.lantern}), still: true, settle: false);
    await tester.pump();
    expect(layers(), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('kommt ein älterer Bau später an, bleibt der neuere stehen', (tester) async {
    final builds = <Completer<List<Drawn>>>[];
    Future<List<Drawn>> raise(HutScene _) => (builds..add(Completer())).last.future;
    List<Drawn>? shown() => tester.widget<TurnView>(find.byType(TurnView)).scene;
    await show(tester, scene({}), raise: raise);
    await show(tester, scene({HutPart.bench}), raise: raise);
    final (old, fresh) = (<Drawn>[], <Drawn>[]);
    builds[1].complete(fresh);
    await tester.pump();
    builds[0].complete(old);
    await tester.pumpAndSettle();
    expect(shown(), same(fresh));
  });

  testWidgets('scheitert der Bau, bleibt der Himmel oder das letzte Bild', (tester) async {
    final handle = tester.ensureSemantics();
    Future<List<Drawn>> broken(HutScene _) async => throw StateError('kaputt');
    await show(tester, scene({}), raise: broken);
    expect(layers(), findsNothing);
    expect(said, [false]);
    expect(find.bySemanticsLabel(RegExp('Deine Hütte')), findsNothing);

    await show(tester, scene({HutPart.bench}));
    expect(layers(), findsOneWidget);
    await show(tester, scene({HutPart.bench, HutPart.stove}), raise: broken);
    expect(layers(), findsOneWidget);
    expect(said, [false, true]);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });

  test('ein Satz für TalkBack, dahinter von wo', () {
    String spoken(Set<HutPart> parts, [HutSeason season = HutSeason.winter, bool night = false]) =>
        hutSpoken(parts, season, night: night);
    expect(spoken({}), 'Deine Hütte im Winter. Vier Wände und ein Dach.');
    expect(spoken({HutPart.stove}), 'Deine Hütte im Winter. Fertig ist der Ofen.');
    expect(spoken({HutPart.shutters}), 'Deine Hütte im Winter. Fertig sind die Fensterläden.');
    expect(
      spoken({HutPart.stove, HutPart.lantern, HutPart.woodpile}, HutSeason.spring, true),
      'Deine Hütte im Frühling, es ist Nacht. Fertig sind Laterne, Holzstapel und Ofen.',
    );
    expect(
      [for (var side = 0; side < 8; side++) hutSeen(side)],
      [
        'Du siehst sie von vorn.', 'Du siehst sie von vorn rechts.', 'Du siehst sie von rechts.', //
        'Du siehst sie von hinten rechts.', 'Du siehst sie von hinten.', 'Du siehst sie von hinten links.',
        'Du siehst sie von links.', 'Du siehst sie von vorn links.',
      ],
    );
  });
}
