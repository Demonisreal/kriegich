import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/climb/steps_notice.dart';
import 'package:schritt/features/pulse/labels.dart' show askNoMore;
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_daily.dart';
import 'fakes.dart';
import 'pictures.dart';

const day = '2026-12-08';

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late DatedDb db;
  late FakeHealth health;
  late FakeDaily source;
  late Daily daily;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(pulseOn: Value(false), climbOn: Value(true)));
    DateTime now() => berlin(day, 14, 20);
    health = FakeHealth();
    source = FakeDaily()..rights = {};
    daily = Daily(db, source, Watch(db, health, now: now), now: now);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      storage,
      (_) async => null,
    );
  });
  tearDown(() => db.close());

  Future<void> calm(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> read() => daily.takeSteps(firstPick: day, save: (_) async {});

  Future<void> open(WidgetTester tester, {double scale = 1, Brightness look = Brightness.light}) async {
    tester.view
      ..physicalSize = const Size(360, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (context, child) => RepaintBoundary(
          key: pictureFrame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: StepsNotice(daily, onRead: read),
          ),
        ),
      ),
    );
    await tester.runAsync(read);
    await calm(tester);
  }

  Future<void> tap(WidgetTester tester, String name) async {
    await tester.tap(find.text(name));
    await calm(tester);
  }

  testWidgets('nie gefragt, einmal nein, zweimal nein, dann nur noch in Android', (tester) async {
    await open(tester);
    expect(find.text(stepsInvite), findsOneWidget);
    await takePicture(tester, 'schritte-frage');
    await tap(tester, 'Schritte erlauben');
    expect(find.text('Kriegich darf deine Schritte noch nicht lesen. $stepsDenied'), findsOneWidget);
    await tap(tester, 'Erlauben');
    expect(find.text(askNoMore), findsOneWidget);
    expect(source.asked, [
      {DailyKind.steps},
      {DailyKind.steps},
    ]);
    await tap(tester, 'In Android öffnen');
    expect(health.calls, ['settings']);
  });

  testWidgets('nach dem Ja wird gleich gelesen; ohne Schritte steht das da, mit welchen nichts mehr', (tester) async {
    source.grants = {DailyKind.steps};
    await open(tester);
    await tap(tester, 'Schritte erlauben');
    expect(source.stepSpans, hasLength(1));
    expect(find.text(stepsEmpty), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
    source.watchSteps = [const TallyDay(day: day, count: 5200)];
    await open(tester);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('Health Connect fehlt, ist alt oder antwortet nicht', (tester) async {
    source.phone = HealthState.missing;
    await open(tester);
    expect(find.text(stepsNowhere), findsOneWidget);
    source.phone = HealthState.outdated;
    await open(tester);
    await tap(tester, 'Im Play Store öffnen');
    expect(health.calls, ['store']);
    source
      ..phone = HealthState.ready
      ..rights = {DailyKind.steps}
      ..deaf = true;
    await open(tester);
    expect(find.text(stepsFailed), findsOneWidget);
    source.deaf = false;
    await tap(tester, 'Noch mal versuchen');
    expect(find.text(stepsEmpty), findsOneWidget);
  });

  testWidgets('bei 200 % und dunkel läuft nichts über', (tester) async {
    await open(tester, scale: 2, look: Brightness.dark);
    expect(tester.takeException(), isNull);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await takePicture(tester, 'schritte-frage-200');
  });
}
