import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/scene/eye.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/features/scene/solid.dart';
import 'package:schritt/features/scene/turn_view.dart';
import 'package:schritt/theme.dart';

const _start = 20 * math.pi / 180;

List<Drawn> _block(int ink) => [
  Sheet([
    Face(const [Vec(-1, 0, 0), Vec(1, 0, 0), Vec(1, 0, 2), Vec(-1, 0, 2)], ink),
  ]),
];

class _Page extends StatefulWidget {
  const _Page({required this.scene, this.label, this.over});

  final List<Drawn>? scene;
  final String? label;
  final Widget? over;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with SingleTickerProviderStateMixin {
  late final turning = Turning(
    vsync: this,
    start: _start,
    words: (side) => 'Blick $side.',
    eyeAt: (turn, tilt) =>
        Eye(turn: turn, tilt: tilt, far: 10, aim: const Vec(0, 0, 1), lens: 400, width: 400, height: 300, middle: 150),
  );

  @override
  void dispose() {
    turning.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListView(
      children: [
        TurnView(
          turning: turning,
          scene: widget.scene,
          sky: const Color(0xFFB8C6CC),
          label: widget.label,
          over: widget.over,
        ),
        TurnButtons(turning),
        const SizedBox(height: 1200, child: Text('darunter')),
      ],
    ),
  );
}

void main() {
  final block = _block(0xFF6A4C38);

  Future<Turning> show(
    WidgetTester tester, {
    List<Drawn>? scene,
    bool still = false,
    bool awake = true,
    double scale = 1,
    Size size = const Size(400, 800),
    String? label = 'Ein Klotz.',
    Widget? over,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      ..systemGestureInsets = const FakeViewPadding(left: 30, right: 30);
    tester.platformDispatcher
      ..textScaleFactorTestValue = scale
      ..accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: still);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: TickerMode(
          enabled: awake,
          child: _Page(scene: scene, label: label, over: over),
        ),
      ),
    );
    return tester.state<_PageState>(find.byType(_Page)).turning;
  }

  int painted(WidgetTester tester) {
    final box = tester.renderObject<RenderRepaintBoundary>(
      find.descendant(of: find.byType(TurnView), matching: find.byType(RepaintBoundary)).last,
    );
    return box.debugSymmetricPaintCount + box.debugAsymmetricPaintCount;
  }

  double scrolled(WidgetTester tester) => tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;

  int runs(WidgetTester tester) => tester.binding.transientCallbackCount;

  testWidgets('waagerecht dreht das Bild, die Seite bleibt stehen', (tester) async {
    final turning = await show(tester, scene: block);
    final finger = await tester.startGesture(const Offset(200, 150));
    await finger.moveBy(const Offset(30, 0));
    final from = turning.turn;
    await finger.moveBy(const Offset(100, 0));
    // ein Viertel der Breite ist ein Viertel der halben Drehung, die Front folgt dem Finger
    expect(turning.turn - from, closeTo(-math.pi / 4, .001));
    // schräg weiter neigt die Kamera, gescrollt wird trotzdem nicht
    await finger.moveBy(const Offset(10, 60));
    expect(turning.tilt, greaterThan(turning.level + .1));
    await finger.moveBy(const Offset(0, 2000));
    expect(turning.tilt, turning.high);
    await finger.up();
    await tester.pumpAndSettle();
    expect(scrolled(tester), 0);
  });

  testWidgets('senkrecht auf dem Bild scrollt die Seite, gedreht wird nichts', (tester) async {
    final turning = await show(tester, scene: block);
    final before = painted(tester);
    await tester.dragFrom(const Offset(200, 250), const Offset(12, -180));
    await tester.pumpAndSettle();
    expect(scrolled(tester), greaterThan(100));
    expect((turning.turn, turning.tilt), (_start, turning.level));
    expect(painted(tester), before);
  });

  testWidgets('am Rand gehört der Finger der Zurück-Geste', (tester) async {
    final turning = await show(tester, scene: block);
    await tester.dragFrom(const Offset(12, 150), const Offset(200, 0));
    await tester.dragFrom(const Offset(390, 150), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(turning.turn, _start);
  });

  testWidgets('nach dem Wischen läuft es kurz nach und steht dann', (tester) async {
    final turning = await show(tester, scene: block);
    await tester.flingFrom(const Offset(300, 150), const Offset(-120, 0), 3000);
    final let = turning.turn;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(turning.turn, greaterThan(let));
    final frames = await tester.pumpAndSettle(const Duration(milliseconds: 50));
    // 60 ms sind schon um, höchstens sieben Zehntelsekunden insgesamt
    expect(frames, lessThanOrEqualTo(14));
    expect(turning.turn - let, inExclusiveRange(.3, 1.2));
    final before = painted(tester);
    await tester.pump(const Duration(seconds: 2));
    expect((painted(tester), runs(tester)), (before, 0));
  });

  testWidgets('eine Berührung hält den Nachlauf an', (tester) async {
    final turning = await show(tester, scene: block);
    await tester.flingFrom(const Offset(300, 150), const Offset(-120, 0), 3000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final finger = await tester.startGesture(const Offset(200, 150));
    final held = turning.turn;
    await tester.pump(const Duration(milliseconds: 100));
    expect((turning.turn, runs(tester)), (held, 0));
    await finger.up();
  });

  testWidgets('Knöpfe: je Tipp zur nächsten Richtung, danach zurück zum Anfang', (tester) async {
    final turning = await show(tester, scene: block);
    expect(find.text('Zurückdrehen').hitTestable(), findsNothing);
    final below = tester.getTopLeft(find.text('darunter'));

    await tester.tap(find.text('Drehen'));
    await tester.pumpAndSettle();
    expect(turning.turn, closeTo(math.pi / 4, .001));
    // drei schnelle Tipps zählen alle, auch wenn die Bewegung noch läuft
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('Drehen'));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pumpAndSettle();
    expect(turning.turn, closeTo(math.pi, .001));
    expect(tester.getTopLeft(find.text('darunter')), below);

    turning.by(4 * math.pi + .5, .2);
    await tester.pump();
    final from = turning.turn;
    await tester.tap(find.text('Zurückdrehen'));
    await tester.pumpAndSettle();
    expect((turning.turn - from).abs(), lessThan(math.pi + .001));
    expect(math.cos(turning.turn - _start), closeTo(1, .0001));
    expect(turning.tilt, turning.level);
    expect(find.text('Zurückdrehen').hitTestable(), findsNothing);
  });

  testWidgets('reduzierte Bewegung: kein Nachlauf, Knöpfe und neue Szene springen', (tester) async {
    final turning = await show(tester, scene: block, still: true);
    await tester.flingFrom(const Offset(300, 150), const Offset(-120, 0), 3000);
    final let = turning.turn;
    await tester.pump(const Duration(milliseconds: 50));
    expect((turning.turn, runs(tester)), (let, 0));
    await tester.tap(find.text('Zurückdrehen'));
    expect(math.cos(turning.turn - _start), closeTo(1, .0001));
    await show(tester, scene: _block(0xFF8F9699), still: true);
    expect(find.descendant(of: find.byType(TurnView), matching: find.byType(CustomPaint)), findsOneWidget);
  });

  testWidgets('bis die Szene da ist steht der Himmel, dann blendet sie ein', (tester) async {
    Finder layers() => find.descendant(of: find.byType(TurnView), matching: find.byType(RepaintBoundary));
    final turning = await show(tester);
    expect(find.descendant(of: find.byType(TurnView), matching: find.byType(CustomPaint)), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    turning.by(1, 0);
    await show(tester, scene: block);
    expect(layers(), findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(layers(), findsOneWidget);
    // was gedreht war, bleibt gedreht
    expect(turning.turn, _start + 1);
  });

  testWidgets('im Hintergrund und auf verdeckten Seiten wird nichts gezeichnet', (tester) async {
    final turning = await show(tester, scene: block);
    await tester.flingFrom(const Offset(300, 150), const Offset(-120, 0), 3000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.binding.framesEnabled, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    turning.fling(5);
    await show(tester, scene: block, awake: false);
    final (before, at) = (painted(tester), turning.turn);
    await tester.pump(const Duration(milliseconds: 100));
    expect((painted(tester), turning.turn), (before, at));
  });

  testWidgets('TalkBack: Satz mit Richtung, der Knopf sagt die neue an', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, scene: block);
    expect(tester.getSemantics(find.bySemanticsLabel('Ein Klotz. Blick 0.')), isSemantics(isImage: true));
    expect(find.bySemanticsLabel('Zurückdrehen'), findsNothing);
    await tester.tap(find.text('Drehen'));
    await tester.pumpAndSettle();
    expect(tester.takeAnnouncements().map((a) => a.message), ['Blick 1.']);
    expect(find.bySemanticsLabel('Ein Klotz. Blick 1.'), findsOneWidget);
    expect(find.bySemanticsLabel('Zurückdrehen'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('Ebene über der Szene: füllt das Bild, der Finger dreht auch darauf', (tester) async {
    final handle = tester.ensureSemantics();
    const over = Align(alignment: Alignment.topLeft, child: Text('Schild'));
    final turning = await show(tester, scene: block, over: over);
    expect(tester.getSize(find.byWidget(over)), tester.getSize(find.byType(TurnView)));
    expect(tester.semantics.simulatedAccessibilityTraversal().take(2).map((node) => node.label), [
      'Ein Klotz. Blick 0.',
      'Schild',
    ]);
    await tester.dragFrom(tester.getCenter(find.byWidget(over)), const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(turning.turn, isNot(_start));

    // eine neue Szene blendet unter ihr über, sie selbst bleibt stehen
    final sign = tester.element(find.text('Schild'));
    await show(tester, scene: _block(0xFF8F9699), over: over);
    expect(tester.element(find.text('Schild')), same(sign));
    await tester.pumpAndSettle();
    expect(tester.element(find.text('Schild')), same(sign));
    handle.dispose();
  });

  testWidgets('ohne Satz: das Bild bleibt stumm, gedreht wird trotzdem', (tester) async {
    final handle = tester.ensureSemantics();
    final turning = await show(tester, scene: block, label: null);
    expect(tester.semantics.simulatedAccessibilityTraversal().map((node) => node.label), ['Drehen', 'darunter']);
    await tester.dragFrom(const Offset(200, 150), const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(turning.turn, isNot(_start));
    handle.dispose();
  });

  testWidgets('200 % Schrift auf 320 passt', (tester) async {
    await show(tester, scene: block, scale: 2, size: const Size(320, 700));
    expect(tester.takeException(), isNull);
  });
}
