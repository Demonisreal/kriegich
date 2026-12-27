import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/light/light_screen.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

// die Seite zeigt die Uhrzeit des Handys, also rechnet auch der Wecker in dessen Zone
final zone = DateTime.now().timeZoneName == 'UTC' ? 'UTC' : 'Europe/Berlin';

void main() {
  late AppDb db;
  late FakeWaker waker;
  final now = DateTime(2026, 12, 26, 12);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(timeZone: Value(zone)));
    waker = FakeWaker();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> open(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    tester.view
      ..physicalSize = Size(360, scale > 1 ? 1300 : 780)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 28, bottom: 24);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: LightScreen(db: db, waker: waker, now: () => now),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> alarm(WidgetTester tester, int min) => tester.runAsync(() async {
    await db
        .into(db.wakeTargets)
        .insert(WakeTargetsCompanion.insert(id: 'kanne', name: 'Kanne', threshold: 0.7, updatedAt: now));
    await db.saveAlarm(
      AlarmsCompanion(targetId: const Value('kanne'), timeMin: Value(min), weekdays: const Value(127)),
    );
  });

  const example = 'Ein Beispiel, du hast keinen Wecker an.';

  testWidgets('die Zeiten folgen dem nächsten Wecker, gestellt wird nichts', (tester) async {
    await alarm(tester, 6 * 60 + 15);
    await open(tester);
    expect(find.text(example), findsNothing);
    for (final time in ['05:55', '06:05', '06:15', 'Losgehen', '20:00']) {
      expect(find.text(time), findsOneWidget, reason: time);
    }
    expect(find.text('Geschaltet wird hier nichts.'), findsOneWidget);
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);
    expect(waker.armed, isEmpty);
  });

  testWidgets('ohne Wecker ein Beispiel um 07:00', (tester) async {
    await open(tester);
    expect(find.text(example), findsOneWidget);
    expect(find.text('07:00'), findsOneWidget);
    expect(waker.asked, isEmpty);
  });

  testWidgets('Wecker im Ganzen aus gilt wie keiner', (tester) async {
    await alarm(tester, 6 * 60 + 15);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(wakeOn: Value(false))));
    await open(tester);
    expect(find.text(example), findsOneWidget);
    expect(find.text('06:15'), findsNothing);
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('Seite: ${look.name}, ${(scale * 100).round()} %', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, scale: scale, look: look);
      expect(find.bySemanticsLabel('06:40\nDas Licht fängt an, ganz schwach.'), findsOneWidget);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await tester.runAsync(
        () => precacheImage(const AssetImage('assets/heads/01.webp'), tester.element(find.byType(LightScreen))),
      );
      await takePicture(tester, 'licht-${look.name}-$scale');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
