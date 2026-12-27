import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/makeover.dart';
import 'package:schritt/features/makeover/makeover.dart';
import 'package:schritt/features/makeover/makeover_screen.dart';
import 'package:schritt/features/makeover/when_sheet.dart';
import 'package:schritt/features/shell/suggestions.dart';
import 'package:schritt/features/tasks/labels.dart' show shortDay;
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

void main() {
  late DatedDb db;
  late List<RoomSketch> living;
  late List<RoomSketch> kitchen;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final rooms = await loadRooms();
    living = rooms.first.ideas;
    kitchen = rooms.firstWhere((r) => r.kind == 'kitchen').ideas;
  });
  setUp(() async {
    rootBundle.clear();
    // ein Dienstag
    db = await dbOn('2027-01-12');
    await db.savePrefs(const SettingsCompanion(makeoverOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<T> run<T>(WidgetTester tester, Future<T> Function() then) async => (await tester.runAsync(then)) as T;

  Future<void> show(
    WidgetTester tester, {
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 1400),
    Today? today,
    Future<List<SketchRoom>> Function() rooms = loadRooms,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: MakeoverScreen(db: db, live: ValueNotifier(today), rooms: rooms),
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

  Future<void> rest(WidgetTester tester) =>
      tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 420)));

  Finder chip(String label) => find.widgetWithText(PickChip, label);
  bool on(WidgetTester tester, String label) => tester.widget<PickChip>(chip(label)).selected;
  Finder inSheet(Finder f) => find.descendant(of: find.byType(WhenSheet), matching: f);
  // steht auf „Machen“ für TalkBack dabei
  String shown() =>
      (find.text('Machen').evaluate().single.widget as Text).semanticsLabel!.replaceFirst(RegExp(r' machen$'), '');
  Future<List<Task>> tasks(WidgetTester tester) => run(tester, db.liveTasks);

  testWidgets('ohne einen Tipp steht eine Idee für 0 € und ohne Bohren da', (tester) async {
    await show(tester);
    expect((on(tester, 'Wohnzimmer'), on(tester, '0\u00a0€')), (true, true));
    expect((on(tester, 'Ohne Bohren'), on(tester, 'Ohne Streichen')), (true, false));
    expect(find.textContaining('0\u00a0€ · etwa\u00a0'), findsOne);
    expect(find.text('Kleine Ideen für jeden Raum'), findsOne);
    await takePicture(tester, 'zimmer-hell');
  });

  testWidgets('„Andere Idee“ geht reihum, ein Doppeltipp nur eins weiter', (tester) async {
    await show(tester);
    final first = shown();
    final seen = {first};
    for (var i = 0; i < 20; i++) {
      await rest(tester);
      await tap(tester, find.text('Andere Idee'));
      if (shown() == first) break;
      seen.add(shown());
    }
    expect(shown(), first);
    expect(seen, hasLength(6));

    await rest(tester);
    await tester.tap(find.text('Andere Idee'));
    await tester.pump();
    final second = shown();
    await tester.tap(find.text('Andere Idee'));
    await tester.pump();
    expect((shown(), second == first), (second, false));
  });

  testWidgets('nach einer vollen Runde und „Machen“ kommt die nächste, keine wird übersprungen', (tester) async {
    await show(tester);
    Future<void> next() async {
      await rest(tester);
      await tap(tester, find.text('Andere Idee'));
    }

    final row = <String>[];
    for (var i = 0; i < 6; i++) {
      row.add(shown());
      await next();
    }
    await next();
    expect(shown(), row[1]);
    await tap(tester, find.text('Machen'));
    await tap(tester, find.text('Aufgabe anlegen'));
    expect(shown(), row[2]);
  });

  testWidgets('jeder Raum behält seine Idee, wenn man zurückkommt', (tester) async {
    await show(tester);
    await tap(tester, find.text('Andere Idee'));
    final living = shown();
    await tap(tester, chip('Küche'));
    expect(shown(), isNot(living));
    await tap(tester, chip('Wohnzimmer'));
    expect(shown(), living);
  });

  testWidgets('mit Bohren und mehr Geld kommt mehr dazu, Preise stehen als geschätzt da', (tester) async {
    await show(tester);
    await tap(tester, chip('Flur'));
    await tap(tester, chip('bis 50\u00a0€'));
    await tap(tester, chip('Ohne Bohren'));
    expect(on(tester, 'Ohne Bohren'), isFalse);
    for (var i = 0; i < 12 && shown() != 'Hakenleiste neben der Tür'; i++) {
      await rest(tester);
      await tap(tester, find.text('Andere Idee'));
    }
    expect(shown(), 'Hakenleiste neben der Tür');
    expect(find.text('Hakenleiste mit Schrauben und Dübeln für deine Wand besorgen'), findsOne);
    expect(find.text('etwa\u00a020\u00a0€'), findsOne);
    expect(find.text('Der Preis ist geschätzt.'), findsOne);
    await takePicture(tester, 'zimmer-kauf');
  });

  testWidgets('„Machen“ legt für heute an, „Rückgängig“ nimmt alles zurück', (tester) async {
    await show(tester);
    final idea = shown();
    await tap(tester, find.text('Machen'));
    expect((on(tester, 'Heute'), on(tester, 'Morgen')), (true, false));
    await takePicture(tester, 'zimmer-wann');
    await tap(tester, find.text('Aufgabe anlegen'));
    expect(find.byType(WhenSheet), findsNothing);
    expect(find.text('Angelegt: $idea'), findsOne);
    final task = (await tasks(tester)).single;
    expect((task.title, task.startDay), (idea, '2027-01-12'));
    expect(find.text('Eine Idee läuft'), findsOne);
    expect(find.text('Steht bei deinen Aufgaben: $idea'), findsOne);
    expect(shown(), isNot(idea));
    await takePicture(tester, 'zimmer-angelegt');

    await tap(tester, find.text('Rückgängig'));
    expect(await tasks(tester), isEmpty);
    expect(shown(), idea);
    expect(find.text('Kleine Ideen für jeden Raum'), findsOne);
  });

  testWidgets('doppelt getippt entsteht eine Aufgabe', (tester) async {
    await show(tester);
    await tester.tap(find.text('Machen'));
    await tester.tap(find.text('Machen'));
    await settled(tester, db);
    expect(find.byType(WhenSheet), findsOne);
    await tester.tap(find.text('Aufgabe anlegen'));
    await tester.tap(find.text('Aufgabe anlegen'), warnIfMissed: false);
    await settled(tester, db);
    expect(await tasks(tester), hasLength(1));
  });

  testWidgets('Wochenende und anderer Tag', (tester) async {
    await show(tester);
    await tap(tester, find.text('Machen'));
    await tap(tester, inSheet(chip('Am Wochenende')));
    expect((on(tester, 'Heute'), on(tester, 'Am Wochenende'), on(tester, 'Anderer Tag')), (false, true, false));
    await tap(tester, find.text('Anderer Tag'));
    await tap(tester, find.text('20'));
    await tap(tester, find.text('OK'));
    expect(on(tester, shortDay('2027-01-20')), isTrue);
    expect(on(tester, 'Am Wochenende'), isFalse);
    await tap(tester, inSheet(chip('Am Wochenende')));
    await tap(tester, find.text('Aufgabe anlegen'));
    expect((await tasks(tester)).single.startDay, '2027-01-16');
  });

  testWidgets('ab Freitag gibt es kein eigenes „Am Wochenende“', (tester) async {
    for (final (day, there) in [('2027-01-14', true), ('2027-01-15', false), ('2027-01-17', false)]) {
      db.day = day;
      await show(tester);
      await tap(tester, find.text('Machen'));
      expect(chip('Am Wochenende'), there ? findsOne : findsNothing, reason: day);
    }
  });

  testWidgets('wechselt der Tag, während das Blatt offen ist, gilt der neue', (tester) async {
    await show(tester);
    await tap(tester, find.text('Machen'));
    await tap(tester, inSheet(chip('Morgen')));
    db.day = '2027-01-13';
    await tap(tester, find.text('Aufgabe anlegen'));
    expect((await tasks(tester)).single.startDay, '2027-01-14');
  });

  testWidgets('ist das Tagesziel geschafft oder Ruhetag, ist „Morgen“ vorgewählt', (tester) async {
    await run(tester, () async {
      await db.setGoal(1, '2027-01-11');
      final wash = await db.saveTask(
        const TasksCompanion(
          title: Value('Wäsche'),
          repeatKind: Value(RepeatKind.daily),
          startDay: Value('2027-01-12'),
        ),
        const [],
      );
      await db.complete(wash, '2027-01-12', 'Europe/Berlin');
    });
    final reached = await run(tester, () => loadToday(db, '2027-01-12'));
    await show(tester, today: reached);
    await tap(tester, find.text('Machen'));
    expect((on(tester, 'Heute'), on(tester, 'Morgen')), (false, true));

    await run(tester, () => tokenActions(db, '2027-01-12').quietToday());
    final quiet = await run(tester, () => loadToday(db, '2027-01-12'));
    expect(quiet.standing!.quietToday, isTrue);
    await show(tester, today: quiet);
    expect(shown(), 'Decke übers Sofa');
    await tap(tester, find.text('Machen'));
    expect(on(tester, 'Morgen'), isTrue);
  });

  testWidgets('alles angelegt: ein Satz, und mit mehr Geld geht es weiter', (tester) async {
    await run(tester, () async {
      for (final i in living) {
        if (i.buys.isEmpty) await db.startSketch(i, day: '2027-01-12', minutes: 5);
      }
    });
    await show(tester);
    expect(find.text('Dafür passt gerade keine Idee.'), findsOne);
    expect(find.text('Machen'), findsNothing);
    await takePicture(tester, 'zimmer-nichts');
    await tap(tester, find.text('Alles zeigen'));
    expect(find.text('Machen'), findsOne);
    expect((on(tester, 'bis 50\u00a0€'), on(tester, 'Ohne Bohren')), (true, true));
    // eine offene Seite hielte die Datenbank fest, solange nichts gezeichnet wird
    await tester.pumpWidget(const SizedBox());
    await run(tester, () async {
      for (final i in living) {
        if (i.buys.isNotEmpty) await db.startSketch(i, day: '2027-01-12', minutes: 5);
      }
    });
    await show(tester);
    expect(find.text('Die Ideen für diesen Raum hast du alle schon angelegt.'), findsOne);
    expect(find.text('Alles zeigen'), findsNothing);
  });

  testWidgets('bleibt nur Bohren übrig, steht das da, und „Ohne Bohren“ bleibt an', (tester) async {
    await run(tester, () async {
      for (final i in kitchen) {
        if (!i.drill) await db.startSketch(i, day: '2027-01-12', minutes: 5);
      }
    });
    await show(tester);
    await tap(tester, chip('Küche'));
    expect(find.text('Hier gibt es nur noch Ideen mit Bohren oder Streichen.'), findsOne);
    expect(find.text('Alles zeigen'), findsNothing);
    expect(on(tester, 'Ohne Bohren'), isTrue);
  });

  testWidgets('Bereich aus: Satz und Schalter', (tester) async {
    await run(tester, () => db.savePrefs(const SettingsCompanion(makeoverOn: Value(false))));
    await show(tester);
    expect((find.text('Aus').evaluate().length, find.text('Machen').evaluate().length), (1, 0));
    expect(find.text(makeoverOff), findsOne);
    await takePicture(tester, 'zimmer-aus');
    await tap(tester, find.byType(SwitchListTile));
    expect(find.text('Machen'), findsOne);
  });

  testWidgets('lässt sich nichts laden, hilft „Noch mal versuchen“', (tester) async {
    var broken = true;
    await show(tester, rooms: () => broken ? Future.error(StateError('kaputt')) : loadRooms());
    expect(find.text('Machen'), findsNothing);
    broken = false;
    await tap(tester, find.text('Noch mal versuchen'));
    expect(find.text('Machen'), findsOne);
    expect(find.text('Noch mal versuchen'), findsNothing);
  });

  testWidgets('scheitert das Speichern, bleibt das Blatt offen und sagt es', (tester) async {
    await show(tester);
    await tap(tester, find.text('Machen'));
    await run(
      tester,
      () => db.customStatement(
        "CREATE TRIGGER zu BEFORE INSERT ON makeover_ideas BEGIN SELECT RAISE(ABORT, 'voll'); END",
      ),
    );
    await tap(tester, find.text('Aufgabe anlegen'));
    expect(inSheet(find.text(notSaved)), findsOne);
    expect(await tasks(tester), isEmpty);
    await run(tester, () => db.customStatement('DROP TRIGGER zu'));
    await tap(tester, find.text('Aufgabe anlegen'));
    expect(find.byType(WhenSheet), findsNothing);
    expect(await tasks(tester), hasLength(1));
  });

  testWidgets('Seite schon zu, wenn das Laden fertig wird', (tester) async {
    await show(tester);
    await tester.tap(find.text('Machen'));
    await tester.pumpWidget(const SizedBox());
    await settled(tester, db);
    expect(tester.takeException(), isNull);
  });

  for (final (look, scale) in [
    (Brightness.light, 1.0),
    (Brightness.dark, 1.0),
    (Brightness.light, 1.3),
    (Brightness.light, 2.0),
    (Brightness.dark, 2.0),
  ]) {
    testWidgets('schmal, ${look.name}, ${(scale * 100).round()} %: Kontrast, Tippflächen, nichts läuft über', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await show(tester, look: look, scale: scale, size: const Size(360, 4200));
      await tap(tester, chip('Wohnzimmer'));
      await tap(tester, chip('bis 50\u00a0€'));
      await rest(tester);
      // die längste Karte: acht Schritte und drei Käufe
      for (var i = 0; i < 12 && shown() != 'Eine Wand in deiner Farbe'; i++) {
        await tap(tester, find.text('Andere Idee'));
        await rest(tester);
      }
      expect(shown(), 'Eine Wand in deiner Farbe');
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, 'zimmer-lang-${look.name}-$scale');
      await tap(tester, find.text('Machen'));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await takePicture(tester, 'zimmer-wann-${look.name}-$scale');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
