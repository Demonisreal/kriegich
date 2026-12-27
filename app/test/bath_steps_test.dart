import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/bath.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/bath/bath_screen.dart';
import 'package:schritt/features/bath/round_screen.dart';
import 'package:schritt/features/bath/steps_screen.dart';
import 'package:schritt/features/shell/suggestions.dart' show PickChip;
import 'package:schritt/src/rust/api/bath.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  var pace = Duration.zero;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), bathOn: const Value(true)));
  });
  tearDown(() => db.close());

  Future<List<String>> names([BathPart? part]) async => [
    for (final s in await db.openBathSteps())
      if (part == null || s.part == part) s.name,
  ];

  Future<BathStepRow> step(String name) async => (await db.openBathSteps()).firstWhere((s) => s.name == name);

  group('Daten', () {
    test('ein neuer Schritt steht am Ende seines Teils, nur bei „Lang“', () async {
      await db.openBathSteps();
      await db.addBathStep(BathPart.shower, 'Rasieren');
      final all = await names();
      expect(all.sublist(5, 8), ['Abtrocknen', 'Rasieren', 'Zahnzwischenräume']);
      final made = await step('Rasieren');
      expect((made.secs, made.inLong, made.inShort, made.inTwo), (60, true, false, false));
    });

    test('auch in einem Teil ohne Schritte bleibt die Reihenfolge der Teile', () async {
      for (final s in await db.openBathSteps()) {
        if (s.part == BathPart.teeth) await db.dropBathStep(s.id);
      }
      await db.addBathStep(BathPart.teeth, 'Zahnseide');
      expect((await names()).sublist(5, 8), ['Abtrocknen', 'Zahnseide', 'Gesicht waschen']);
    });

    test('höher und tiefer tauschen nur im eigenen Teil', () async {
      await db.moveBathStep((await step('Haare waschen')).id, up: true);
      expect((await names()).take(2), ['Haare waschen', 'Wasser an und abbrausen']);
      await db.moveBathStep((await step('Haare waschen')).id, up: true);
      expect((await names()).first, 'Haare waschen');
      await db.moveBathStep((await step('Abtrocknen')).id, up: false);
      expect(await names(BathPart.shower), hasLength(6));
      expect((await names())[5], 'Abtrocknen');
    });

    test('verschieben geht auch bei gleichen Plätzen, wie nach einem Abgleich', () async {
      await db.openBathSteps();
      await db.customStatement('UPDATE bath_steps SET position = 1');
      final before = await names(BathPart.skin);
      await db.moveBathStep((await step(before[1])).id, up: true);
      expect(await names(BathPart.skin), [before[1], before[0], before[2]]);
    });

    test('Rückgängig legt den Schritt an seinen alten Platz, auch wenn inzwischen einer dazukam', () async {
      final before = await names(BathPart.shower);
      final undo = await db.dropBathStep((await step('Haare waschen')).id);
      expect(await names(), isNot(contains('Haare waschen')));
      await db.addBathStep(BathPart.shower, 'Peeling');
      await undo();
      expect(await names(BathPart.shower), [...before, 'Peeling']);
    });

    test('alles gelöscht: die Schritte ab Werk kommen nicht wieder', () async {
      for (final s in await db.openBathSteps()) {
        await db.dropBathStep(s.id);
      }
      expect(await names(), isEmpty);
      await db.addBathStep(BathPart.hair, 'Bart pflegen');
      expect(await names(), ['Bart pflegen']);
    });
  });

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2600),
  }) async {
    tester.view.physicalSize = size;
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
          home: const Scaffold(body: Text('drunter')),
        ),
      ),
    );
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => page));
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    pace += const Duration(seconds: 1);
    await tester.tap(f);
    await settled(tester, db);
  }

  BathStepsScreen steps() => BathStepsScreen(db: db, elapsed: () => pace);
  BathScreen bath() => BathScreen(db: db, elapsed: () => pace);

  group('Seite', () {
    testWidgets('von der Bad-Runde aus: vier Teile, je Zeile Dauer und Längen', (tester) async {
      await show(tester, bath());
      await tap(tester, find.text('Schritte ändern'));
      for (final part in ['Duschen', 'Zähne', 'Haut', 'Haare']) {
        expect(find.text(part), findsOneWidget);
      }
      expect(find.text('3\u00a0Minuten, bei Lang'), findsOneWidget);
      expect(find.text('2\u00a0Minuten, bei Lang, Kurz und Ganz\u00a0kurz'), findsOneWidget);
      expect(find.text('20\u00a0Sekunden, bei Lang und Kurz'), findsOneWidget);
    });

    testWidgets('Dauer in halben Minuten, schnelle Tipps zählen alle', (tester) async {
      await show(tester, steps());
      await tap(tester, find.text('Einseifen'));
      final more = find.byTooltip('Einseifen 30 Sekunden länger');
      for (var i = 0; i < 3; i++) {
        await tester.tap(more);
        await tester.pump();
      }
      await settled(tester, db);
      expect((await ask(tester, () => step('Einseifen'))).secs, 270);
      expect(find.text('4½\u00a0Minuten, bei Lang'), findsOneWidget);
    });

    testWidgets('20 Sekunden stehen da, wie sie sind, von dort geht es auf eine Minute', (tester) async {
      await show(tester, steps());
      await tap(tester, find.text('Deo'));
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: find.byTooltip('Deo 30 Sekunden kürzer'), matching: find.byType(IconButton)).first,
            )
            .onPressed,
        isNull,
      );
      await tap(tester, find.byTooltip('Deo 30 Sekunden länger'));
      expect((await ask(tester, () => step('Deo'))).secs, 60);
    });

    testWidgets('bleibt eine Länge ohne Schritt, sagt es ein Satz hier und bei der Runde', (tester) async {
      await show(tester, bath());
      await tap(tester, find.text('Schritte ändern'));
      expect(find.textContaining('gerade kein Schritt'), findsNothing);
      await tap(tester, find.text('Zähne putzen'));
      await tap(tester, find.widgetWithText(PickChip, 'Ganz kurz'));
      expect(find.text('Für „Ganz\u00a0kurz“ bleibt gerade kein Schritt.'), findsOneWidget);
      expect(find.text('2\u00a0Minuten, bei Lang und Kurz'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(find.text('Dafür bleibt gerade kein Schritt.'), findsOneWidget);
      await tap(tester, find.text('Ganz kurz'));
      expect(find.byType(RoundScreen), findsNothing);
    });

    testWidgets('Vorschlag und eigener Schritt, das Feld ohne Cursor', (tester) async {
      await show(tester, steps());
      await tap(tester, find.bySemanticsLabel('Neuer Schritt bei Zähne'));
      await tap(tester, find.text('Mundspülung'));
      expect(tester.widget<TextField>(find.byType(TextField)).showCursor, isFalse);
      await tester.enterText(find.byType(TextField), 'Schiene reinigen');
      await settled(tester, db);
      await tap(tester, find.text('Anlegen'));
      expect(await ask(tester, () => names(BathPart.teeth)), [
        'Zahnzwischenräume',
        'Zähne putzen',
        'Mundspülung',
        'Schiene reinigen',
      ]);
      expect(find.text('Schiene reinigen'), findsOneWidget);
    });

    testWidgets('Höher bleibt unter dem Finger, der zweite Tipp trifft wieder Höher', (tester) async {
      await show(tester, steps(), size: const Size(360, 700));
      await tap(tester, find.text('Kurz einseifen'));
      final higher = find.bySemanticsLabel('Kurz einseifen höher');
      await tester.ensureVisible(higher);
      await tester.pumpAndSettle();
      final at = tester.getCenter(higher);
      for (var i = 0; i < 2; i++) {
        pace += const Duration(seconds: 1);
        await tester.tapAt(at);
        await settled(tester, db);
        expect((tester.getCenter(higher) - at).distance, lessThan(1));
      }
      expect((await ask(tester, () => names(BathPart.shower)))[2], 'Kurz einseifen');
    });

    testWidgets('am Rand des Teils sind Höher und Tiefer aus', (tester) async {
      await show(tester, steps());
      await tap(tester, find.text('Föhnen'));
      bool on(String word) => tester
          .widget<OutlinedButton>(find.ancestor(of: find.text(word), matching: find.byType(OutlinedButton)))
          .enabled;
      expect((on('Höher'), on('Tiefer')), (false, true));
    });

    testWidgets('Löschen und Rückgängig', (tester) async {
      await show(tester, steps());
      await tap(tester, find.text('Eincremen'));
      await tap(tester, find.text('Löschen'));
      expect(find.text('Eincremen gelöscht.'), findsOneWidget);
      expect(find.text('Eincremen'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, () => names(BathPart.skin)), ['Gesicht waschen', 'Eincremen', 'Deo']);
      expect(find.text('Eincremen'), findsOneWidget);
    });

    testWidgets('Schreiben scheitert: Satz, und die Zeile zeigt wieder den alten Stand', (tester) async {
      await show(tester, steps());
      await tap(tester, find.text('Einseifen'));
      await ask(
        tester,
        () => db.customStatement("CREATE TRIGGER zu BEFORE UPDATE ON bath_steps BEGIN SELECT RAISE(ABORT, 'zu'); END"),
      );
      await tap(tester, find.byTooltip('Einseifen 30 Sekunden länger'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('3\u00a0Minuten, bei Lang'), findsOneWidget);
    });

    testWidgets('eine beendete Runde läuft nach dem Ändern mit ihren Schritten weiter', (tester) async {
      await show(tester, bath());
      await tap(tester, find.textContaining('Kurz, etwa'));
      await tap(tester, find.text('Weiter'));
      await tap(tester, find.text('Aufhören'));
      await tap(tester, find.text('Schritte ändern'));
      await ask(tester, () async {
        for (final s in await db.openBathSteps()) {
          await db.dropBathStep(s.id);
        }
      });
      await settled(tester, db);
      await tap(tester, find.text('Weitermachen'));
      expect(find.text('Schritt 2 von 7'), findsOneWidget);
      expect(find.text('Kurz einseifen'), findsOneWidget);
      await tap(tester, find.text('Weiter'));
      await tap(tester, find.text('Reicht für heute'));
      expect(await ask(tester, () async => db.bathDone(await db.today())), isTrue);
      // „Nachkaufen“ steht auf der Seite unter den Schritten
      await tap(tester, find.text('Etwas ist leer'));
      expect(find.byType(BathStepsScreen), findsNothing);
      expect(find.text('Nachkaufen').hitTestable(), findsOneWidget);
    });

    testWidgets('Laden scheitert: Satz und noch mal versuchen', (tester) async {
      await ask(tester, () => db.customStatement('ALTER TABLE bath_steps RENAME TO weg'));
      await show(tester, steps());
      expect(find.textContaining('Das ließ sich gerade nicht laden'), findsOneWidget);
      await ask(tester, () => db.customStatement('ALTER TABLE weg RENAME TO bath_steps'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Einseifen'), findsOneWidget);
    });
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('200', Brightness.light, 2.0),
  ]) {
    testWidgets('$name: Kontrast, Tippflächen, Namen, nichts läuft über', (tester) async {
      final handle = tester.ensureSemantics();
      Future<void> check(String shot) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'schritte-$shot-$name');
      }

      await ask(tester, () async {
        await db.openBathSteps();
        await db.addBathStep(BathPart.shower, 'Haarkur einwirken lassen und ausspülen');
        for (final s in await db.openBathSteps()) {
          if (s.part == BathPart.hair) await db.dropBathStep(s.id);
        }
      });
      await show(tester, steps(), scale: scale, look: look, size: Size(360, scale == 1 ? 1500 : 3000));
      await check('zu');
      await tap(tester, find.text('Haarkur einwirken lassen und ausspülen'));
      await tap(tester, find.text('Zähne putzen'));
      await tap(tester, find.widgetWithText(PickChip, 'Ganz kurz').last);
      await tap(tester, find.bySemanticsLabel('Neuer Schritt bei Haut'));
      tester.view.physicalSize = Size(360, scale == 1 ? 2400 : 4800);
      await settled(tester, db);
      await check('offen');
      tester.view.physicalSize = const Size(360, 780);
      await settled(tester, db);
      await tap(tester, find.text('Löschen').first);
      await check('geloescht');
      handle.dispose();
    });
  }
}
