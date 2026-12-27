import 'dart:ui' show Tristate;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/learn.dart';
import 'package:schritt/features/learn/learn_screen.dart';
import 'package:schritt/features/learn/packs.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

// der Titel steht auf dem Foto des Tages, das jeden Tag ein anderes ist
final belowHead = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate((w) => w is Text && w.style?.color != Colors.white),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;
  late ValueNotifier<Today?> live;
  final [space, animals, _] = learnPacks;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    live = ValueNotifier(null);
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(learnOn: Value(true)));
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone())));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double tall = 2400,
  }) async {
    tester.view.physicalSize = Size(360, tall);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: LearnScreen(db: db, live: live),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<void> quietDay(WidgetTester tester) => ask(tester, () async {
    await db.setGoal(1, day);
    await db.saveTask(
      TasksCompanion(
        title: const Value('Lüften'),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(daysBefore(day, 5)),
      ),
      const [],
    );
    await db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day);
    live.value = await loadToday(db, day);
  });

  const title = 'Sonnenlicht ist acht Minuten alt';

  testWidgets('Thema aussuchen, lesen, morgen das nächste, Rückgängig', (tester) async {
    await show(tester);
    expect(find.text('Such dir eins aus. Wechseln geht jederzeit.'), findsOneWidget);
    await tap(tester, find.text('Weltraum'));
    expect(find.text(title), findsOneWidget);
    expect(find.text('Von Claude geschrieben. Kann Fehler enthalten.'), findsOneWidget);
    expect(find.text('Quelle: Sonne – Wikipedia'), findsOneWidget);
    expect(find.text('de.wikipedia.org/wiki/Sonne'), findsOneWidget);
    expect(find.text('Früher gelesen'), findsNothing);
    await tap(tester, find.text('Gelesen'));
    expect(find.text('Für heute war es das. Morgen kommt das nächste.'), findsOneWidget);
    expect(find.text('Gelesen'), findsNothing);
    expect(find.text(title), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text('Gelesen'), findsOneWidget);
  });

  testWidgets('wenig Antrieb: kurz, „Ganz lesen“ zeigt alles', (tester) async {
    await ask(tester, () async {
      await db.startTopic(space);
      await db.saveDayLog(day, const DayLogDraft(mood: 2, drive: 1));
    });
    await show(tester);
    expect(find.text(space.morsels.first.short), findsOneWidget);
    await tap(tester, find.text('Ganz lesen'));
    expect(find.text(space.morsels.first.short), findsNothing);
    expect(find.text(space.morsels.first.body.split('\n\n').last), findsOneWidget);
  });

  testWidgets('ruhiger Tag: nichts, „Trotzdem lesen“ geht', (tester) async {
    await ask(tester, () => db.startTopic(space));
    await quietDay(tester);
    await show(tester);
    expect(find.text('Heute nichts Neues. Es läuft dir nicht weg.'), findsOneWidget);
    expect(find.text(title), findsNothing);
    expect((await ask(tester, () => learnStatus(db, day, live.value))).text, 'Heute nichts Neues');
    await tap(tester, find.text('Trotzdem lesen'));
    expect(find.text(title), findsOneWidget);
  });

  testWidgets('„Stimmt nicht“ bringt das nächste, Rückgängig das alte', (tester) async {
    await ask(tester, () => db.startTopic(space));
    await show(tester);
    await tap(tester, find.text('Stimmt nicht'));
    expect(find.text(title), findsNothing);
    expect(find.text(space.morsels[1].title), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text(title), findsOneWidget);
  });

  testWidgets('Thema wechseln und Rückgängig', (tester) async {
    await ask(tester, () => db.startTopic(space));
    await show(tester);
    await tap(tester, find.text('Thema wechseln'));
    final row = find.ancestor(of: find.text('Weltraum').last, matching: find.byType(Semantics));
    expect(tester.getSemantics(row.first).flagsCollection.isSelected, Tristate.isTrue);
    await tap(tester, find.text('Tiere'));
    expect(find.text('Kraken haben drei Herzen'), findsOneWidget);
    await tap(tester, find.text('Rückgängig'));
    expect(find.text(title), findsOneWidget);
  });

  testWidgets('Thema durch, dann alles durch', (tester) async {
    await ask(tester, () async {
      await db.startTopic(space);
      await db.customStatement("UPDATE morsels SET read_day = '${daysBefore(day, 2)}'");
    });
    await show(tester);
    expect(find.text('Das war alles zu diesem Thema. Such dir das nächste.'), findsOneWidget);
    expect(find.text('Alles gelesen'), findsOneWidget);
    await ask(tester, () async {
      for (final pack in learnPacks) {
        await db.startTopic(pack);
      }
      await db.customStatement("UPDATE morsels SET read_day = '${daysBefore(day, 2)}'");
    });
    await show(tester);
    expect(find.textContaining('Das war alles, was dabei ist.'), findsOneWidget);
  });

  testWidgets('Früher gelesen: ohne Zähler, neueste oben, öffnet den ganzen Text', (tester) async {
    await ask(tester, () async {
      await db.startTopic(animals);
      await db.customStatement("UPDATE morsels SET read_day = '${daysBefore(day, 2)}' WHERE id = 'tiere-01'");
      await db.customStatement("UPDATE morsels SET read_day = '${daysBefore(day, 1)}' WHERE id = 'tiere-02'");
    });
    await show(tester);
    await tap(tester, find.text('Früher gelesen'));
    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).map((t) => (t.title! as Text).data);
    expect(tiles, ['Bienen beschreiben den Weg mit einem Tanz', 'Kraken haben drei Herzen']);
    await tap(tester, find.text('Kraken haben drei Herzen'));
    expect(find.text(animals.morsels.first.body.split('\n\n').first), findsOneWidget);
  });

  testWidgets('Speichern scheitert: Satz, das Stück bleibt ungelesen', (tester) async {
    await ask(tester, () async {
      await db.startTopic(space);
      await db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON morsels BEGIN SELECT RAISE(ABORT, 'voll'); END");
    });
    await show(tester);
    await tap(tester, find.text('Gelesen'));
    expect(find.text(notSaved), findsOneWidget);
    expect(find.text('Gelesen'), findsOneWidget);
  });

  testWidgets('keine Knöpfe für Themen von Claude', (tester) async {
    await show(tester);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('Server'), findsNothing);
    expect(find.textContaining('Eigen'), findsNothing);
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('$name: Kontrast, Tippflächen, Namen', (tester) async {
      final handle = tester.ensureSemantics();
      Future<void> check(String shot) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(belowHead));
        await takePicture(tester, 'neues-$shot-$name');
      }

      await show(tester, scale: scale, look: look, tall: scale == 1 ? 900 : 1500);
      await check('themen');
      await ask(tester, () => db.startTopic(space));
      await show(tester, scale: scale, look: look, tall: scale == 1 ? 1500 : 5000);
      await check('stueck');
      await tap(tester, find.text('Gelesen'));
      await tap(tester, find.text('Früher gelesen'));
      await check('fruehere');
      handle.dispose();
    });
  }
}
