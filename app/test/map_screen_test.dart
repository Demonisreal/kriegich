import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/map/map_painter.dart';
import 'package:schritt/features/map/map_screen.dart';
import 'package:schritt/features/map/ways.dart';
import 'package:schritt/src/rust/api/walks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/walk/walk.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'walker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late FakeWalker walker;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(mapOn: Value(true)));
    walker = FakeWalker();
  });
  tearDown(() => db.close());

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settled(tester, db);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<Ways> show(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    double height = 4200,
  }) async {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final ways = Ways(db, walker);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: MapScreen(ways: ways),
        ),
      ),
    );
    await until(tester, () => ways.loaded || ways.failed);
    await tester.pumpAndSettle();
    return ways;
  }

  // sonst meldet der Test den Wartezeitgeber für den Empfang
  Future<void> leave(WidgetTester tester, Ways ways) async {
    await tester.pumpWidget(const SizedBox());
    ways.dispose();
    await settled(tester, db);
  }

  Future<void> add(WidgetTester tester, String id, List<(double, double)> along, DateTime at) =>
      tester.runAsync(() async => db.addWalk(id, (await readWalk(rows: trackAlong(along, at: at)))!));

  Finder button(String text) => find.ancestor(of: find.text(text), matching: find.bySubtype<ButtonStyleButton>());

  bool tappable(WidgetTester tester, String text) => tester.widget<ButtonStyleButton>(button(text)).onPressed != null;

  testWidgets('leer: ein Satz, ein Knopf, keine Zahl', (tester) async {
    final ways = await show(tester);
    expect(find.text('Hier erscheinen deine Wege. Der erste darf ganz kurz sein.'), findsOneWidget);
    expect(find.text('Ohne Straßendaten siehst du nur deine eigenen Linien.'), findsOneWidget);
    expect(find.text('Es beginnt sofort und läuft, bis du „Fertig“ tippst.'), findsOneWidget);
    expect(find.byType(WaysBoard), findsNothing);
    expect(find.text('Frühere Wege'), findsNothing);
    expect(find.text('Straßen entfernen'), findsNothing);
    expect(find.text('Alle Wege löschen'), findsNothing);
    await takePicture(tester, 'wege-leer');
    await leave(tester, ways);
  });

  testWidgets('losgehen, Fertig, neue Straße, löschen und zurück', (tester) async {
    walker.net = sampleStreets();
    final ways = await show(tester);
    await tap(tester, find.text('Weg merken'));
    await until(tester, () => seen(find.text('Kriegich merkt sich deinen Weg.')));
    expect(find.text('Weg merken'), findsNothing);
    walker
      ..track = trackAlong(ahornweg)
      ..spotted = true;
    await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(find.text('Neu dabei: Ahornweg.')));
    expect(find.text('Frühere Wege'), findsNothing);
    expect(find.text('Straßen: © OpenStreetMap-Mitwirkende'), findsOneWidget);
    await tap(tester, find.text('Diesen Weg löschen'));
    await until(tester, () => ways.walks.isEmpty);
    expect(find.text(goneText), findsOneWidget);
    expect(ways.sketch!.walked, isEmpty);
    await tap(tester, find.text('Rückgängig'));
    await until(tester, () => ways.walks.isNotEmpty);
    expect(ways.sketch!.walked, [0]);
    await leave(tester, ways);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('gelöscht steht der ganze Satz samt „Rückgängig“ da: ${(scale * 100).round()} %', (tester) async {
      await add(tester, 'a', ahornweg, DateTime(2026, 11, 3, 15));
      final ways = await show(tester, scale: scale, height: 2340);
      await tester.scrollUntilVisible(find.text('Löschen'), 200, scrollable: find.byType(Scrollable).first);
      await tap(tester, find.text('Löschen'));
      await until(tester, () => seen(find.text(goneText)));
      await tester.pumpAndSettle();
      expect(tester.renderObject<RenderParagraph>(find.text(goneText)).didExceedMaxLines, isFalse);
      expect(find.text('Rückgängig').hitTestable(), findsOneWidget);
      await takePicture(tester, 'wege-geloescht-$scale');
      await leave(tester, ways);
    });
  }

  testWidgets('Doppeltipp auf Losgehen und Fertig zählt einmal, dazwischen ist der Knopf aus', (tester) async {
    final ways = await show(tester);
    await tester.tap(find.text('Weg merken'));
    await tester.tap(find.text('Weg merken'), warnIfMissed: false);
    await until(tester, () => seen(find.text('Fertig')));
    expect(walker.calls.where((c) => c == 'start'), hasLength(1));
    walker
      ..track = trackAlong(ahornweg)
      ..hold = Completer();
    await tester.tap(find.text('Fertig'));
    await tester.pump();
    expect(tappable(tester, 'Fertig'), isFalse);
    await tester.tap(find.text('Fertig'), warnIfMissed: false);
    walker.hold!.complete();
    await until(tester, () => seen(find.text('Schön, dass du draußen warst.')));
    expect(walker.calls.where((c) => c == 'stop'), hasLength(1));
    expect(ways.walks, hasLength(1));
    await leave(tester, ways);
  });

  for (final (right, text, action, call) in [
    (WalkRight.denied, 'Ohne Standort kann ich keinen Weg merken.', 'In Android öffnen', 'openAppSettings'),
    (
      WalkRight.coarse,
      'Mit dem ungefähren Standort treffe ich die Straßen nicht. Erlaube den genauen.',
      'In Android öffnen',
      'openAppSettings',
    ),
    (WalkRight.off, 'Der Standort ist am Handy aus.', 'Einschalten', 'openLocation'),
  ]) {
    testWidgets('im Weg: ${right.name}, nach dem Zurückkommen ist der Satz weg', (tester) async {
      walker
        ..right = right
        ..answer = right;
      final ways = await show(tester);
      expect(find.text(text), findsNothing);
      await tap(tester, find.text('Weg merken'));
      await until(tester, () => seen(find.text(text)));
      expect(walker.now, isNull);
      await takePicture(tester, 'wege-${right.name}');
      await tap(tester, find.text(action));
      expect(walker.calls.last, call);
      walker.right = WalkRight.ready;
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await until(tester, () => !seen(find.text(text)));
      await leave(tester, ways);
    });
  }

  testWidgets('kein Empfang erst nach einer Weile, mit dem ersten Punkt wieder weg', (tester) async {
    const text = 'Ich finde dich gerade nicht. Draußen klappt es meist nach einer Minute.';
    final ways = await show(tester);
    await tap(tester, find.text('Weg merken'));
    await until(tester, () => seen(find.text('Fertig')));
    expect(find.text(text), findsNothing);
    await tester.pump(Ways.patience);
    await tester.pump();
    expect(find.text(text), findsOneWidget);
    await takePicture(tester, 'wege-kein-empfang');
    walker
      ..spotted = true
      ..told.add(null);
    await until(tester, () => !seen(find.text(text)));
    await leave(tester, ways);
  });

  testWidgets('Start oder Ende scheitert: Meldung, der Knopf geht wieder', (tester) async {
    walker.starts = false;
    final ways = await show(tester);
    await tap(tester, find.text('Weg merken'));
    await until(tester, () => seen(find.text(notSaved)));
    expect(tappable(tester, 'Weg merken'), isTrue);
    walker.starts = true;
    await tap(tester, find.text('Weg merken'));
    await until(tester, () => seen(find.text('Fertig')));
    walker.broken.add('stop');
    await tap(tester, find.text('Fertig'));
    await until(tester, () => seen(find.text(notSaved)));
    expect(tappable(tester, 'Fertig'), isTrue);
    await leave(tester, ways);
  });

  group('Straßen', () {
    testWidgets('laden, entfernen und beides zurück', (tester) async {
      final ways = await show(tester);
      walker.picked = sampleStreets();
      await tap(tester, find.text('Straßen laden'));
      await until(tester, () => seen(find.text('Die Straßen sind da.')));
      const tidy = 'Lösch die Datei jetzt aus den Downloads und am PC, sie zeigt deine Gegend.';
      expect(find.text(tidy), findsOneWidget);
      // die grauen Ecken stehen schon vor dem ersten Weg da
      expect(find.byType(WaysBoard), findsOneWidget);
      expect(find.text('Ohne Straßendaten siehst du nur deine eigenen Linien.'), findsNothing);
      await tap(tester, find.text('Straßen entfernen'));
      await until(tester, () => seen(find.text('Die Straßen sind weg.')));
      expect(find.text(tidy), findsNothing);
      expect(find.byType(WaysBoard), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.byType(WaysBoard)));
      expect(walker.net, sampleStreets());
      await leave(tester, ways);
    });

    testWidgets('falsche Datei, nichts gewählt, Speichern scheitert', (tester) async {
      walker.net = sampleStreets();
      final ways = await show(tester);
      await tap(tester, find.text('Straßen laden'));
      expect(find.byType(SnackBar), findsNothing);
      walker.picked = sampleStreets().sublist(3);
      await tap(tester, find.text('Straßen laden'));
      await until(tester, () => seen(find.text('Mit dieser Datei kann ich nichts anfangen.')));
      walker
        ..picked = sampleStreets()
        ..broken.add('saveStreets');
      await tap(tester, find.text('Straßen laden'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.byType(WaysBoard), findsOneWidget);
      await leave(tester, ways);
    });

    testWidgets('außerhalb der Datei steht die eigene Linie trotzdem da', (tester) async {
      walker.net = sampleStreets();
      walker.raw['a'] = trackAlong([(5.0, 5.0), (5.0, 5.002)]);
      final ways = await show(tester);
      expect(find.text('Hier habe ich keine Straßen. Deine Linie merke ich mir trotzdem.'), findsOneWidget);
      expect(ways.sketch!.own.counts, [2]);
      await leave(tester, ways);
    });
  });

  group('Frühere Wege', () {
    testWidgets('das Neueste oben, Uhrzeit nur bei zweien am Tag, Jahr nur bei einem anderen', (tester) async {
      final year = DateTime.now().year;
      await add(tester, 'a', ahornweg, DateTime(year - 1, 3, 4, 15));
      await add(tester, 'b', ahornweg, DateTime(year, 1, 5, 9, 5));
      await add(tester, 'c', ahornweg, DateTime(year, 1, 5, 17, 30));
      final ways = await show(tester);
      final rows = [
        for (final e
            in find.descendant(of: find.byKey(const ValueKey('früher')), matching: find.byType(Text)).evaluate())
          (e.widget as Text).data!,
      ]..removeWhere((t) => t == 'Löschen');
      expect(rows, [endsWith(', 17:30'), endsWith(', 09:05'), endsWith('4.3.${year - 1}')]);
      await leave(tester, ways);
    });

    testWidgets('lange Liste öffnet sich erst auf Wunsch', (tester) async {
      for (var i = 0; i < 14; i++) {
        await add(tester, 'w$i', ahornweg, DateTime(2026, 11, 1 + i, 15));
      }
      final ways = await show(tester, height: 6000);
      expect(find.text('Löschen'), findsNWidgets(10));
      await tap(tester, find.text('Alle 14 zeigen'));
      expect(find.text('Löschen'), findsNWidgets(14));
      await tap(tester, find.text('Weniger zeigen'));
      expect(find.text('Löschen'), findsNWidgets(10));
      await leave(tester, ways);
    });

    testWidgets('Doppeltipp auf Löschen nimmt nicht den nächsten mit, Schreibfehler lässt alles stehen', (
      tester,
    ) async {
      for (final (i, id) in ['a', 'b', 'c'].indexed) {
        await add(tester, id, ahornweg, DateTime(2026, 11, 1 + i, 15));
      }
      final ways = await show(tester);
      // rückt die nächste Zeile unter den Finger, zählt der zweite Tipp nicht
      await tester.tap(find.text('Löschen').first);
      await tester.tap(find.text('Löschen').at(1));
      await until(tester, () => ways.walks.length < 3);
      expect([for (final w in ways.walks) w.id], ['a', 'b']);
      await tester.runAsync(
        () => db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON walks BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tap(tester, find.text('Löschen').first);
      await until(tester, () => seen(find.text(notSaved)));
      expect(ways.walks, hasLength(2));
      await leave(tester, ways);
    });
  });

  testWidgets('Alle Wege löschen fragt vorher, danach ist nichts mehr da', (tester) async {
    await add(tester, 'a', ahornweg, berlin('2026-12-20', 15));
    walker.raw['b'] = trackAlong(amTeich);
    final ways = await show(tester);
    await tap(tester, find.text('Alle Wege löschen'));
    expect(find.text('Alle gemerkten Wege löschen?'), findsOneWidget);
    expect(find.text(wipeAsk), findsOneWidget);
    await tap(tester, find.text('Abbrechen'));
    walker.picked = sampleStreets();
    await tap(tester, find.text('Straßen laden'));
    await until(tester, () => ways.streets != null);
    await tap(tester, find.text('Alle Wege löschen'));
    expect(find.text('$wipeAsk Die Straßendatei bleibt.'), findsOneWidget);
    await takePicture(tester, 'wege-rueckfrage');
    await tap(tester, find.text('Abbrechen'));
    expect(ways.walks, hasLength(2));
    walker.raw['c'] = trackAlong(amTeich);
    walker.broken.add('drop');
    await tap(tester, find.text('Alle Wege löschen'));
    await tap(tester, find.text('Alle löschen'));
    await until(tester, () => seen(find.text(notSaved)));
    walker.broken.clear();
    await tap(tester, find.text('Alle Wege löschen'));
    await tap(tester, find.text('Alle löschen'));
    await until(tester, () => seen(find.text('Alle Wege sind gelöscht.')));
    expect(await tester.runAsync(() => db.select(db.walks).get()), isEmpty);
    expect(walker.raw, isEmpty);
    expect(find.text('Rückgängig'), findsNothing);
    expect(find.text('Frühere Wege'), findsNothing);
    await leave(tester, ways);
  });

  testWidgets('auch gelöschte Wege lassen sich ganz löschen, solange ihre Linie noch da ist', (tester) async {
    await add(tester, 'a', ahornweg, DateTime(2026, 11, 3, 15));
    await tester.runAsync(() => db.deleteWalk('a'));
    final ways = await show(tester);
    expect(ways.walks, isEmpty);
    await tap(tester, find.text('Alle Wege löschen'));
    await tap(tester, find.text('Alle löschen'));
    await until(tester, () => seen(find.text('Alle Wege sind gelöscht.')));
    expect(await tester.runAsync(() => db.select(db.walks).get()), isEmpty);
    expect(find.text('Alle Wege löschen'), findsNothing);
    await leave(tester, ways);
  });

  testWidgets('klemmt eine Aufnahme, steht es da und „Noch mal“ holt sie nach', (tester) async {
    walker.raw['a'] = trackAlong(ahornweg);
    walker.broken.add('read');
    final ways = await show(tester);
    expect(ways.failed, isTrue);
    expect(find.text('Schön, dass du draußen warst.'), findsNothing);
    walker.broken.clear();
    await tap(tester, find.text('Noch mal versuchen'));
    await until(tester, () => ways.walks.isNotEmpty);
    expect(ways.failed, isFalse);
    await leave(tester, ways);
  });

  testWidgets('Aus: Schalter, Löschen und „Straßen entfernen“, und er holt alles zurück', (tester) async {
    walker.net = sampleStreets();
    await add(tester, 'a', ahornweg, berlin('2026-12-20', 15));
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(mapOn: Value(false))));
    final ways = await show(tester);
    expect(find.text(mapOff), findsOneWidget);
    expect(find.text('Weg merken'), findsNothing);
    expect(find.text('Straßen laden'), findsNothing);
    expect(find.byType(WaysBoard), findsNothing);
    await takePicture(tester, 'wege-aus');
    await tap(tester, find.text('Straßen entfernen'));
    await until(tester, () => walker.net == null);
    expect(find.text('Straßen entfernen'), findsNothing);
    expect(find.text('Alle Wege löschen'), findsOneWidget);
    await tap(tester, find.byType(Switch));
    await until(tester, () => seen(find.byType(WaysBoard)));
    await leave(tester, ways);
  });

  testWidgets('ohne Linie: der Hinweis steht einmal da, auch neben einem neuen Weg', (tester) async {
    const short = [(0.01, 0.02), (0.01, 0.0202)];
    const alone = 'Die Aufnahme hat unterwegs aufgehört. Für eine Linie hat es nicht gereicht.';
    const beside = 'Eine andere Aufnahme hat unterwegs aufgehört. Für eine Linie hat es nicht gereicht.';
    walker.raw['a'] = trackAlong(short);
    var ways = await show(tester);
    await until(tester, () => seen(find.text(alone)));
    expect(find.text('Schön, dass du draußen warst.'), findsOneWidget);
    await until(tester, () => walker.raw.isEmpty);
    expect(find.text(alone), findsOneWidget);
    await takePicture(tester, 'wege-ohne-linie');
    await leave(tester, ways);
    walker.raw['b'] = trackAlong(short);
    walker.raw['c'] = [...trackAlong(ahornweg), 'ende'];
    ways = await show(tester);
    await until(tester, () => seen(find.text(beside)));
    expect(find.text(alone), findsNothing);
    expect(find.text('Diesen Weg löschen'), findsOneWidget);
    await takePicture(tester, 'wege-ohne-linie-daneben');
    await leave(tester, ways);
  });

  testWidgets('bei ausgeschaltetem Bereich gilt der Hinweis nicht als gesehen', (tester) async {
    walker.raw['a'] = trackAlong([(0.01, 0.02), (0.01, 0.0202)]);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(mapOn: Value(false))));
    final ways = await show(tester);
    await settled(tester, db);
    expect(ways.lineless, {Ending.broken});
    expect(walker.raw, isNotEmpty);
    await leave(tester, ways);
  });

  testWidgets('unter „Frühere Wege“ steht, welcher unvollständig ist', (tester) async {
    walker.raw['a'] = trackAlong(ahornweg, at: DateTime(2026, 11, 1, 15));
    walker.raw['b'] = [...trackAlong(ahornweg, at: DateTime(2026, 11, 2, 15)), 'ende'];
    walker.raw['c'] = [...trackAlong(ahornweg, at: DateTime(2026, 11, 3, 15)), 'ende'];
    final ways = await show(tester);
    expect(find.text('Löschen'), findsNWidgets(2));
    expect(find.descendant(of: find.byKey(const ValueKey('a')), matching: find.text('Unvollständig')), findsOneWidget);
    expect(find.text('Unvollständig'), findsOneWidget);
    await takePicture(tester, 'wege-unvollstaendig');
    await leave(tester, ways);
  });

  testWidgets('schreibt die Aufnahme gerade nicht mit, steht das da', (tester) async {
    final ways = await show(tester);
    await tap(tester, find.text('Weg merken'));
    await until(tester, () => seen(find.text('Kriegich merkt sich deinen Weg.')));
    walker
      ..spotted = true
      ..stuck = true
      ..told.add(null);
    const stuck = 'Das Speichern klappt gerade nicht. Vielleicht ist der Speicher voll.';
    await until(tester, () => seen(find.text(stuck)));
    expect(find.text('Kriegich merkt sich deinen Weg.'), findsNothing);
    expect(find.text('Dein Weg wird gerade nicht gemerkt.'), findsOneWidget);
    await takePicture(tester, 'wege-speichern-klemmt');
    walker
      ..stuck = false
      ..right = WalkRight.off
      ..told.add(null);
    await until(tester, () => seen(find.text('Der Standort ist am Handy aus.')));
    expect(find.text('Dein Weg wird gerade nicht gemerkt.'), findsOneWidget);
    await leave(tester, ways);
  });

  testWidgets('abgebrochene Aufnahme und eine, die keiner mehr lesen kann', (tester) async {
    walker.raw['a'] = trackAlong(ahornweg);
    walker.raw['alt'] = trackAlong(amTeich);
    walker.locked.add('alt');
    final ways = await show(tester);
    await until(tester, () => seen(find.text('Schön, dass du draußen warst.')));
    expect(find.text('Die Aufnahme hat unterwegs aufgehört. Bis dahin ist dein Weg da.'), findsOneWidget);
    expect(find.text('Eine Aufnahme kann ich nicht mehr lesen.'), findsOneWidget);
    await takePicture(tester, 'wege-abgebrochen');
    await tap(tester, find.text('Aufnahme löschen'));
    await until(tester, () => walker.raw.isEmpty);
    await until(tester, () => !seen(find.text('Eine Aufnahme kann ich nicht mehr lesen.')));
    expect(ways.walks, hasLength(1));
    await leave(tester, ways);
  });

  group('Zeichnung', () {
    testWidgets('„Näher“ und „Ganz zeigen“, herangeholt lässt sie sich schieben statt der Seite', (tester) async {
      await add(tester, 'a', ahornweg, berlin('2026-12-20', 15));
      final ways = await show(tester, height: 1800);
      final board = find.byType(InteractiveViewer);
      Matrix4 view() => tester.widget<InteractiveViewer>(board).transformationController!.value;
      double scrolled() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      expect(tappable(tester, 'Ganz zeigen'), isFalse);
      await tester.ensureVisible(board);
      await tester.pumpAndSettle();
      final from = scrolled();
      // unberührt gehört das Wischen der Seite
      await tester.drag(board, const Offset(0, 60));
      await tester.pumpAndSettle();
      expect((scrolled() != from, view().isIdentity()), (true, true));
      await tap(tester, find.text('Näher'));
      await tester.ensureVisible(board);
      await tester.pumpAndSettle();
      final at = scrolled();
      final moved = view().getTranslation().y;
      await tester.drag(board, const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(scrolled(), at);
      expect(view().getTranslation().y, isNot(moved));
      await tap(tester, find.text('Ganz zeigen'));
      expect(view().isIdentity(), isTrue);
      await leave(tester, ways);
    });

    testWidgets('TalkBack hört einen Satz, keine Koordinate', (tester) async {
      final semantics = tester.ensureSemantics();
      walker.net = sampleStreets();
      await add(tester, 'a', ahornweg, berlin('2026-12-20', 15));
      final ways = await show(tester);
      expect(find.bySemanticsLabel(RegExp('^Zeichnung deiner Wege')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Weg vom .* löschen$')), findsOneWidget);
      await leave(tester, ways);
      semantics.dispose();
    });

    test('gegangene Straßen stehen nur im kräftigen Pfad', () {
      final streets = Strokes(
        xy: Float32List.fromList([0, 0, 10, 0, 100, 0, 110, 0]),
        counts: Uint32List.fromList([2, 2]),
      );
      final lines = WayLines(
        Sketch(
          left: 0,
          top: 0,
          width: 300,
          height: 300,
          own: Strokes(xy: Float32List(0), counts: Uint32List(0)),
          onStreets: true,
          walked: Uint32List.fromList([1]),
        ),
        streets,
      );
      expect(lines.grey!.getBounds(), const Rect.fromLTRB(0, 0, 10, 0));
      expect(lines.walked!.getBounds(), const Rect.fromLTRB(100, 0, 110, 0));
    });

    testWidgets('grau, darüber die eigene Linie, zuoberst die gegangenen Straßen', (tester) async {
      walker.net = sampleStreets();
      await add(tester, 'a', ahornweg, berlin('2026-12-20', 15));
      final ways = await show(tester);
      final drawing = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is WaysPainter);
      final painter = tester.widget<CustomPaint>(drawing).painter! as WaysPainter;
      final WaysPainter(:been, :open, :lines) = painter;
      final thin = 1.2 / fitting(ways.sketch!, tester.getSize(drawing));
      PaintPatternPredicate line(Path? path, Color color, double width) => (what, args) {
        if (what != #drawPath || args[0] != path) return false;
        final pen = args[1] as Paint;
        return pen.color.toARGB32() == color.toARGB32() && (pen.strokeWidth / width - 1).abs() < 0.001;
      };
      expect(
        tester.renderObject(drawing),
        paints
          ..something(line(lines.grey, open, thin))
          ..something(line(lines.own, been, 2 * thin))
          ..something(line(lines.walked, been, 2 * thin)),
      );
      await leave(tester, ways);
    });

    for (final (look, p) in [(Brightness.light, Palette.light), (Brightness.dark, Palette.dark)]) {
      testWidgets('${look.name}: Gegangenes hebt sich ab, auch vom Nichtgegangenen', (tester) async {
        double against(Color a, Color b) {
          final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
          return x > y ? x / y : y / x;
        }

        walker.net = sampleStreets();
        final ways = await show(tester, look: look);
        final drawing = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is WaysPainter);
        final WaysPainter(:been, :open) = tester.widget<CustomPaint>(drawing).painter! as WaysPainter;
        expect(against(been, p.chip), greaterThan(3));
        expect(against(been, p.chip), greaterThan(1.35 * against(open, p.chip)));
        await leave(tester, ways);
      });
    }
  });

  for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
    testWidgets('${look.name}, Schrift ${scale}fach: nichts läuft über, Kontrast und Tippflächen', (tester) async {
      final semantics = tester.ensureSemantics();
      if (pictures == null) {
        // das Kopffoto wechselt täglich, geprüft wird es in day_cover_test und shell_test
        tester.binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (_) async => null);
      }
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        // der dünne Strich unter dem Link verwirrt die Messung, sie nimmt ihn als Schriftfarbe
        if (pictures == null && walker.net == null) await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, 'wege-$name-${look.name}-$scale');
      }

      final town = madeUpTown();
      Future<void> stroll(List<(int, int)> stops) async {
        await tap(tester, find.text('Weg merken'));
        await until(tester, () => seen(find.text('Fertig')));
        await check('unterwegs');
        walker.track = trackAlong(town.route(stops));
        await tap(tester, find.text('Fertig'));
        await until(tester, () => seen(find.text('Diesen Weg löschen')));
        await tester.pumpAndSettle();
      }

      await add(tester, 'a', town.route([(1, 1), (1, 2), (2, 2), (3, 2), (3, 3), (4, 3)]), DateTime(2026, 11, 3, 15));
      await add(tester, 'b', town.route([(5, 5), (6, 5), (6, 6), (6, 7), (7, 7)]), DateTime(2026, 11, 9, 9));
      final ways = await show(tester, look: look, scale: scale, height: 6600);
      await stroll([(3, 3), (3, 4), (3, 5), (4, 5), (5, 5)]);
      await check('linien');
      walker.picked = town.file;
      await tap(tester, find.text('Straßen laden'));
      await until(tester, () => ways.streets != null);
      await tester.pumpAndSettle();
      await check('seite');
      await stroll([(7, 7), (8, 7), (8, 8), (9, 8), (10, 8), (10, 9), (11, 9)]);
      expect(find.textContaining('Neu dabei: '), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      await check('danach');
      await tap(tester, find.text('Näher'));
      await check('nah');
      await leave(tester, ways);
      semantics.dispose();
    });
  }
}
