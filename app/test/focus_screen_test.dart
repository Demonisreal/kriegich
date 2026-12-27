import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart' show Area;
import 'package:schritt/features/proof/focus_screen.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/theme.dart';

import 'pictures.dart';

void main() {
  final start = DateTime(2026, 3, 10, 14, 22);
  late DateTime now;
  late GlobalKey<NavigatorState> nav;
  final done = <String>[];
  var broken = false;

  setUpAll(() => loadFonts(always: true));
  setUp(() {
    now = start;
    nav = GlobalKey();
    done.clear();
    broken = false;
  });

  Future<void> life(WidgetTester tester, AppLifecycleState state) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      const StringCodec().encodeMessage('$state'),
      (_) {},
    );
    await tester.pump();
  }

  Future<void> open(
    WidgetTester tester, {
    int minutes = 10,
    double scale = 1,
    Brightness look = Brightness.light,
    String title = '10 Minuten rausgehen',
  }) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    if (tester.binding.lifecycleState == null) await life(tester, AppLifecycleState.resumed);
    Future<void> put(String what) async {
      if (broken) throw StateError('voll');
      done.add(what);
    }

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => FocusScreen(
                  title: title,
                  cover: const AreaCover(Area.koerper, size: 96),
                  startedAt: start,
                  minutes: minutes,
                  onTick: () => put('abgehakt'),
                  onStop: () => put('abgebrochen'),
                  now: () => now,
                ),
              ),
            ),
            child: const Text('auf'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await tester.pumpAndSettle();
  }

  Future<void> pass(WidgetTester tester, Duration time) async {
    now = now.add(time);
    await tester.pump(time);
    await tester.pumpAndSettle();
  }

  final screen = find.byType(FocusScreen);
  double bar(WidgetTester tester) =>
      tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value!;

  testWidgets('zeigt Restzeit und Ende, die Zahl springt einmal je Minute', (tester) async {
    await open(tester);
    expect(find.text('noch etwa 10 Minuten'), findsOneWidget);
    expect(find.text('bis 14:32'), findsOneWidget);
    expect(bar(tester), 0);
    await pass(tester, const Duration(seconds: 59));
    expect(find.text('noch etwa 10 Minuten'), findsOneWidget);
    await pass(tester, const Duration(seconds: 1));
    expect(find.text('noch etwa 9 Minuten'), findsOneWidget);
    expect(bar(tester), closeTo(0.1, 0.001));
    for (var i = 0; i < 8; i++) {
      await pass(tester, const Duration(minutes: 1));
    }
    expect(find.text('noch etwa 1 Minute'), findsOneWidget);
    expect(screen, findsOneWidget);
  });

  testWidgets('ist die Zeit um, geht er zu und schreibt selbst nichts', (tester) async {
    await open(tester, minutes: 1);
    await pass(tester, const Duration(minutes: 1));
    expect(screen, findsNothing);
    expect(done, isEmpty);
  });

  testWidgets('beim Öffnen schon um: geht gleich wieder zu', (tester) async {
    now = start.add(const Duration(minutes: 11));
    await open(tester);
    expect(screen, findsNothing);
    expect(done, isEmpty);
  });

  testWidgets('„Jetzt abhaken“ und „Timer abbrechen“ schreiben einmal und schließen', (tester) async {
    for (final (word, what) in [('Jetzt abhaken', 'abgehakt'), ('Timer abbrechen', 'abgebrochen')]) {
      await open(tester);
      await tester.tap(find.text(word));
      await tester.tap(find.text(word), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(done.last, what);
      expect(screen, findsNothing);
    }
    expect(done, hasLength(2));
  });

  testWidgets('Zurück lässt den Timer laufen', (tester) async {
    await open(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(screen, findsNothing);
    expect(done, isEmpty);
  });

  testWidgets('scheitert das Schreiben, bleibt er offen und sagt es', (tester) async {
    broken = true;
    await open(tester);
    await tester.tap(find.text('Jetzt abhaken'));
    await tester.pump();
    expect(find.text(notSaved), findsOneWidget);
    expect(screen, findsOneWidget);
    broken = false;
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jetzt abhaken'));
    await tester.pumpAndSettle();
    expect(done, ['abgehakt']);
  });

  group('Der Wecker klingelt dazwischen', () {
    testWidgets('und ist vor dem Ende aus: die Restzeit stimmt sofort', (tester) async {
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      await life(tester, AppLifecycleState.hidden);
      await life(tester, AppLifecycleState.paused);
      // Dart steht im Hintergrund vielleicht still, die Uhr nicht
      now = now.add(const Duration(minutes: 4, seconds: 30));
      await life(tester, AppLifecycleState.hidden);
      await life(tester, AppLifecycleState.inactive);
      await life(tester, AppLifecycleState.resumed);
      expect(find.text('noch etwa 6 Minuten'), findsOneWidget);
      await pass(tester, const Duration(seconds: 30));
      expect(find.text('noch etwa 5 Minuten'), findsOneWidget);
    });

    testWidgets('und klingelt übers Ende: verdeckt passiert nichts, danach geht er zu', (tester) async {
      await open(tester);
      await life(tester, AppLifecycleState.inactive);
      await life(tester, AppLifecycleState.hidden);
      now = now.add(const Duration(minutes: 12));
      await tester.pump(const Duration(minutes: 12));
      // verdeckt wird nicht gezeichnet, darum hier der Stapel statt des Bildes
      expect(nav.currentState!.canPop(), isTrue);
      await life(tester, AppLifecycleState.inactive);
      await life(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(screen, findsNothing);
      expect(done, isEmpty);
    });
  });

  testWidgets('liegt beim Ende ein Blatt darüber, bleibt das offen, und darunter ist er schon zu', (tester) async {
    await open(tester);
    showModalBottomSheet<void>(
      context: nav.currentContext!,
      useRootNavigator: true,
      builder: (_) => const SizedBox(height: 200, child: Text('Blatt')),
    ).ignore();
    await tester.pumpAndSettle();
    await pass(tester, const Duration(minutes: 11));
    expect(find.text('Blatt'), findsOneWidget);
    expect(screen, findsNothing);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('auf').hitTestable(), findsOneWidget);
  });

  testWidgets('liegt eine Seite darüber, schließt er nicht die, sondern danach sich selbst', (tester) async {
    await open(tester);
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Hilfe')))).ignore();
    await tester.pumpAndSettle();
    await pass(tester, const Duration(minutes: 11));
    expect(find.text('Hilfe'), findsOneWidget);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('auf'), findsOneWidget);
    expect(screen, findsNothing);
  });

  testWidgets('eine zurückgestellte Uhr zeigt nie mehr als die ganze Zeit', (tester) async {
    now = start.subtract(const Duration(hours: 1));
    await open(tester);
    expect(find.text('noch etwa 10 Minuten'), findsOneWidget);
    expect(bar(tester), 0);
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('passt auf 360 dp, ${look.name} $scale', (tester) async {
      final handle = tester.ensureSemantics();
      now = start.add(const Duration(minutes: 3, seconds: 20));
      await open(tester, look: look, scale: scale);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await takePicture(tester, 'fokus-${look.name}-$scale');
      handle.dispose();
    });
  }
}
