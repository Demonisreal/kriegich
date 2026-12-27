import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/hut/hut.dart';
import 'package:schritt/features/hut/hut_picture.dart';
import 'package:schritt/features/hut/hut_screen.dart';
import 'package:schritt/features/hut/hut_space.dart';
import 'package:schritt/features/hut/hut_view.dart';
import 'package:schritt/features/today/today.dart' show Today;
import 'package:schritt/src/rust/api/hut.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const _day = '2027-01-12';

void main() {
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(_day);
    await db.savePrefs(const SettingsCompanion(hutOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  Future<void> built(Map<String, int> days) => db.batch(
    (b) => b.insertAll(db.hutDays, [
      for (final MapEntry(key: day, value: hands) in days.entries)
        HutDaysCompanion.insert(day: day, hands: hands, updatedAt: DateTime.utc(2027)),
    ]),
  );

  Future<void> cook(String day) => db.customStatement(
    "INSERT INTO pots (id, day, name, servings, parts, updated_at) VALUES ('$day', '$day', 'Suppe', 2, '[]', '$day')",
  );

  // über einer anderen Seite, damit der Wechsel der Seiten mitläuft
  Future<void> open(WidgetTester tester, {DateTime? now, double scale = 1, Brightness look = Brightness.light}) async {
    tester.view
      ..physicalSize = const Size(360, 1300)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 28, bottom: 24);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final live = ValueNotifier<Today?>(null);
    addTearDown(live.dispose);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorKey: nav,
          theme: buildTheme(look),
          home: const SizedBox(),
        ),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => HutScreen(db: db, live: live, now: () => now ?? DateTime.utc(2027, 1, 12, 11)),
      ),
    );
    await tester.pump();
  }

  HutScene scene(WidgetTester tester) => tester.widget<HutPicture>(find.byType(HutPicture)).scene;

  testWidgets('erstes Öffnen am ruhigen Tag', (tester) async {
    await open(tester);
    await settle(tester);
    expect(find.text('Heute ist es ruhig hier. Im Fenster brennt Licht.'), findsOneWidget);
    expect(find.text('Die Laterne ist dran.'), findsOneWidget);
    expect(await run(tester, () => db.select(db.hutDays).get()), hasLength(1));
    expect(scene(tester), const HutScene(parts: {}, season: HutSeason.winter, night: false, lit: true));
  });

  testWidgets('neu Fertiges blendet erst ein, wenn die Seite da ist', (tester) async {
    await run(tester, () async {
      await built({'2027-01-10': 2, '2027-01-11': 0});
      await cook('2027-01-11');
      await cook(_day);
    });
    await open(tester);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump(const Duration(milliseconds: 60));
    expect(scene(tester).parts, isEmpty);
    expect(find.text('Die Laterne hängt.'), findsOneWidget);
    await settle(tester);
    expect(scene(tester).parts, {HutPart.lantern});
  });

  testWidgets('wählen schreibt den Tag der Wahl, Angefangenes bleibt', (tester) async {
    await run(tester, () => built({'2027-01-10': 3, '2027-01-11': 2}));
    await open(tester);
    await settle(tester);
    expect(find.text('Die Bank ist etwa zur Hälfte fertig.'), findsOneWidget);
    await tester.tap(find.text('Ofen'));
    await settle(tester);
    expect(find.text('Der Ofen ist dran.'), findsOneWidget);
    final pick = (await run(tester, () => db.select(db.hutPicks).get())).single;
    expect((pick.seq, pick.part, pick.atHands, pick.day), (1, 'stove', 5, _day));
    await tester.tap(find.text('Alle Teile'));
    await settle(tester);
    expect(find.text('Etwa zur Hälfte fertig'), findsOneWidget);
  });

  testWidgets('was währenddessen dazukommt, steht gleich da', (tester) async {
    await run(tester, () => built({'2027-01-10': 2, _day: 0}));
    await open(tester);
    await settle(tester);
    expect(scene(tester).lit, isTrue);
    await run(tester, () async {
      await cook(_day);
      db.markTablesUpdated([db.pots]);
    });
    await settle(tester);
    expect(find.text('Die Laterne hängt.'), findsOneWidget);
    expect(scene(tester).parts, {HutPart.lantern});
    expect(scene(tester).lit, isFalse);
  });

  testWidgets('Name bleibt gespeichert', (tester) async {
    await open(tester);
    await settle(tester);
    await tester.ensureVisible(find.text('Hütte benennen'));
    await tester.tap(find.text('Hütte benennen'));
    await settle(tester);
    await tester.tap(find.text('Seeblick'));
    await tester.pump();
    await tester.tap(find.text('Speichern'));
    await settle(tester);
    expect((await run(tester, db.prefs)).hutName, 'Seeblick');
    expect(find.text('Seeblick'), findsOneWidget);
  });

  testWidgets('aus: das Bild bleibt, gezählt wird nichts, dahinter liegt der Schalter', (tester) async {
    await run(tester, () async {
      await built({'2027-01-10': 3});
      await cook(_day);
      await db.savePrefs(const SettingsCompanion(hutOn: Value(false)));
    });
    await open(tester);
    await settle(tester);
    expect(find.text('Aus'), findsOneWidget);
    expect(find.text(hutOff), findsOneWidget);
    expect(find.text('Wird gerade gebaut'), findsNothing);
    expect(scene(tester).parts, {HutPart.lantern});
    expect(await run(tester, () => db.select(db.hutDays).get()), hasLength(1));
    await takePicture(tester, 'huette-aus');
    await tester.tap(find.byType(Switch));
    await settle(tester);
    expect(find.text('Wird gerade gebaut'), findsOneWidget);
    expect(await run(tester, () => db.select(db.hutDays).get()), hasLength(2));
  });

  testWidgets('Laden scheitert: ein Satz und noch mal', (tester) async {
    await run(tester, () => db.customStatement('ALTER TABLE hut_days RENAME TO weg'));
    await open(tester);
    await settle(tester);
    expect(find.text('Noch mal versuchen'), findsOneWidget);
    await run(tester, () => db.customStatement('ALTER TABLE weg RENAME TO hut_days'));
    await tester.tap(find.text('Noch mal versuchen'));
    await settle(tester);
    expect(find.text('Noch mal versuchen'), findsNothing);
    expect(find.text('Die Laterne ist dran.'), findsOneWidget);
  });

  testWidgets('nachts brennt Licht, auch mitten im Laden zu ist erlaubt', (tester) async {
    await open(tester, now: DateTime.utc(2027, 7, 12, 22));
    await settle(tester);
    expect(tester.widget<HutView>(find.byType(HutView)).light, const HutLight(season: HutSeason.summer, night: true));
    await tester.tap(find.byType(BackButton));
    await settle(tester);

    await open(tester);
    await tester.pump(const Duration(milliseconds: 30));
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(HutScreen), findsNothing);
  });

  for (final look in Brightness.values) {
    testWidgets('360 breit, 200 %, ${look.name}', (tester) async {
      await run(tester, () => built({'2027-01-10': 3, '2027-01-11': 2}));
      await open(tester, scale: 2, look: look);
      await settle(tester);
      expect(tester.takeException(), isNull);
      await takePicture(tester, 'huette-echt-200-${look.name}');
    });
    testWidgets('360 breit, ${look.name}', (tester) async {
      await run(tester, () => built({'2027-01-10': 3, '2027-01-11': 2}));
      await open(tester, look: look);
      await settle(tester);
      await takePicture(tester, 'huette-echt-${look.name}');
    });
  }
}
