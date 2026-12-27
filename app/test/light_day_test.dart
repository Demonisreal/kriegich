import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/activities_screen.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/shell/suggestions.dart' show activityIdeas;
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/tasks/task_sym.dart';
import 'package:schritt/features/today/calm.dart';
import 'package:schritt/features/today/player.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/symbols.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const away = 'Für heute ist alles andere weggeräumt.';
const gone = 'Für heute ist alles weggeräumt.';
const empty = 'Heute steht nichts an.';

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    // mit der breiten Ersatzschrift läge bei 200 % die Hälfte unter dem Rand
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
    day = await db.today();
    await db.setGoal(1, day);
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 100 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
    // nach dem Umräumen nimmt „Heute“ kurz keinen Tipp an
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<String> plain(String title, {String? start, RepeatKind kind = RepeatKind.daily}) => db.saveTask(
    TasksCompanion(title: Value(title), repeatKind: Value(kind), startDay: Value(start ?? day)),
    const [],
  );

  Future<void> tasks(WidgetTester tester, List<String> titles) => tester.runAsync(() async {
    for (final t in titles) {
      await plain(t);
    }
  });

  Future<void> quiet(WidgetTester tester) => tester.runAsync(() => tokenActions(db, day).quietToday());

  // die Zählung ist von gestern, sonst läge sie für die Testuhr in der Zukunft
  Future<String> pills({String name = 'Metoprolol', double count = 5, List<int> slots = const [8 * 60]}) async {
    await db.setMedsOn(true, daysBefore(day, 1));
    final id = await db.saveMed(
      MedsCompanion(
        name: Value(name),
        dose: const Value('50 mg'),
        perIntake: const Value(1),
        warnDays: const Value(7),
        startDay: Value(day),
      ),
      slots,
    );
    await db
        .into(db.medCounts)
        .insert(
          MedCountsCompanion.insert(
            id: newId(),
            medId: id,
            amount: count,
            countedAt: berlin(daysBefore(day, 1), 12),
            updatedAt: DateTime.now(),
          ),
        );
    return id;
  }

  Future<void> show(
    WidgetTester tester, {
    FakeCalendars? calendars,
    int hour = 12,
    Brightness look = Brightness.light,
    double scale = 1,
    Size size = const Size(412, 1800),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final notifier = FakeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: calendars ?? FakeCalendars(),
          unlocker: FakeUnlocker(),
          replanner: Replanner(
            db,
            notifier,
            FakeCalendars(),
            waker: FakeWaker(),
            vision: FakeVision(),
            dir: Directory.systemTemp,
          ),
          now: () => berlin(day, hour),
          boegen: () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.byType(SectionBar)));
    await settle(tester);
  }

  Finder entry(String title) => find.widgetWithText(TrackRow, title);
  List<String> openTitles(WidgetTester tester) => [
    for (final r in tester.widgetList<TrackRow>(find.byType(TrackRow)))
      if (!r.struck && r.sym != Sym.pill) r.title,
  ];
  List<String> doneTitles(WidgetTester tester) => [
    for (final r in tester.widgetList<TrackRow>(find.byType(TrackRow)))
      if (r.struck) r.title,
  ];
  String? playing(WidgetTester tester) => tester.widget<MiniPlayer>(find.byType(MiniPlayer)).next?.task.title;
  Finder ring(String title) => find.descendant(of: entry(title), matching: find.byType(CheckRing));
  Future<Set<String>> hints(WidgetTester tester) async => (await tester.runAsync(() => db.dismissedHints(day)))!;

  void iconsBeside(WidgetTester tester, Map<String, IconData> buttons) {
    for (final MapEntry(key: word, value: icon) in buttons.entries) {
      final button = find.ancestor(of: find.text(word), matching: find.byWidgetPredicate((w) => w is TextButton));
      expect(
        find.descendant(of: button, matching: find.byIcon(icon)),
        findsOneWidget,
        reason: word,
      );
    }
  }

  // Schreiben in die Merker scheitert, bis der Trigger wieder weg ist
  Future<void> blockWrites(WidgetTester tester, String table, {String on = 'INSERT'}) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Ruhige Ansicht', () {
    testWidgets('nach „Heute geht nichts“ ist die Liste weg, Medikament und Hilfe bleiben', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(pills);
      await show(tester);
      expect(find.byType(MiniPlayer), findsOneWidget);
      expect(find.text('Aufgaben'), findsNWidgets(2));
      await quiet(tester);
      await until(tester, () => seen(find.text(away)));
      expect(openTitles(tester), isEmpty);
      expect(find.byType(MiniPlayer), findsNothing);
      expect(find.text('Heute ist Ruhe'), findsOneWidget);
      expect(find.textContaining('Ziel', findRichText: true), findsNothing);
      // nur noch das Wort in der Leiste
      expect(find.text('Aufgaben'), findsOneWidget);
      expect(find.text('Hilfe'), findsOneWidget);
      expect(find.text('Nur eine Sache'), findsNothing);
      iconsBeside(tester, {'Doch etwas machen': Icons.unfold_more_rounded});

      expect(find.text('Metoprolol reicht noch 5 Tage'), findsOneWidget);
      expect(find.text('Rezept holen'), findsNothing);
      await tap(tester, ring('Metoprolol'));
      await until(tester, () => seen(find.text('Genommen: Metoprolol')));
    });

    testWidgets('„Doch etwas machen“ gilt bis zum Abend, „Wieder einklappen“ nimmt es zurück', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await quiet(tester);
      await show(tester);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => openTitles(tester).length == 2);
      expect(find.text(away), findsNothing);
      expect(playing(tester), openTitles(tester).first);
      expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);
      iconsBeside(tester, {'Wieder einklappen': Icons.unfold_less_rounded});
      expect(
        tester.getTopLeft(find.text('Wieder einklappen')).dy,
        greaterThan(tester.getBottomLeft(find.byType(TrackRow).last).dy),
      );

      await show(tester);
      expect(openTitles(tester), hasLength(2));
      // Ruhetag, Token und Stille bleiben, wie sie waren
      final standing = (await tester.runAsync(() => loadToday(db, day)))!.standing!;
      expect(standing.quietToday, isTrue);
      expect(await hints(tester), {'calm-open'});

      await tap(tester, find.text('Wieder einklappen'));
      await until(tester, () => seen(find.text(gone)));
      expect(await hints(tester), isEmpty);
    });

    testWidgets('schon Erledigtes steht nach dem Aufklappen noch da', (tester) async {
      await tester.runAsync(() async {
        await db.setGoal(3, day);
        await db.complete(await plain('Lüften'), day, 'Europe/Berlin');
        await plain('Duschen');
        await plain('Post');
      });
      await quiet(tester);
      await show(tester);
      expect(find.byType(TrackRow), findsNothing);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(entry('Lüften')));
      expect(doneTitles(tester), ['Lüften']);
    });

    for (final (name, kind, before) in [
      ('Pause', TokenKind.pause, 0),
      ('Ruhetag', TokenKind.rest, 0),
      ('Ruhetag, gestern geplant', TokenKind.rest, 1),
    ]) {
      testWidgets('gilt auch bei: $name', (tester) async {
        final start = daysBefore(day, 12);
        await tester.runAsync(() async {
          await db.setGoal(1, start);
          final id = await plain('Lüften', start: start);
          for (var d = start; d != day; d = nextDay(d)) {
            await db.complete(id, d, 'Europe/Berlin');
          }
          await db.addTokenEvent(kind, forDay: day, onDay: daysBefore(day, before));
          await pills();
        });
        await show(tester);
        expect(find.text(away), findsOneWidget);
        expect(find.text('Heute ist Ruhe'), findsOneWidget);
        final pause = kind == TokenKind.pause;
        expect(find.text('Heute ist Pause.'), pause ? findsOneWidget : findsNothing);
        expect(find.text('Heute ist Ruhetag.'), findsNothing);
        expect(find.byType(MiniPlayer), findsNothing);
        await tap(tester, ring('Metoprolol'));
        await until(tester, () => seen(find.text('Genommen: Metoprolol')));
        expect((await tester.runAsync(() => loadToday(db, day)))!.standing!.today, DayStatus.reached);
        expect(find.text(away), findsOneWidget);
        expect(find.text('Rezept holen'), findsNothing);
        // im Kopf steht dann wieder das Ziel statt der Ruhe
        await tap(tester, find.text('Doch etwas machen'));
        await until(tester, () => seen(entry('Lüften')));
        expect(find.text('Heute ist Ruhe'), findsNothing);
      });
    }

    for (final first in [true, false]) {
      testWidgets('die Tablette öffnet die Liste nicht, ${first ? 'vorher' : 'nachher'} genommen', (tester) async {
        await tasks(tester, ['Lüften', 'Duschen']);
        final med = (await tester.runAsync(pills))!;
        Future<void> take() => tester.runAsync(() => db.take(med, day, 8 * 60, 1));
        if (first) await take();
        await quiet(tester);
        await show(tester);
        if (!first) await take();
        await until(tester, () => tester.widget<TrackRow>(entry('Metoprolol')).struck);
        expect((await tester.runAsync(() => loadToday(db, day)))!.standing!.today, DayStatus.reached);
        expect(find.text(away), findsOneWidget);
        expect(find.text('Heute ist Ruhe'), findsOneWidget);
        expect(find.byType(MiniPlayer), findsNothing);
        expect(find.text('Rezept holen'), findsNothing);

        final id = (await tester.runAsync(db.liveTasks))!.first.id;
        await tester.runAsync(() => db.complete(id, day, 'Europe/Berlin'));
        await until(tester, () => openTitles(tester).length == 1);
        expect(find.byType(MiniPlayer), findsOneWidget);
        expect(find.text('Rezept holen'), findsOneWidget);
      });
    }

    testWidgets('auch ohne Erinnerungen, und ohne Medikamente ohne Überschrift', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(remindersOn: Value(false))));
      await tasks(tester, ['Lüften']);
      await quiet(tester);
      await show(tester);
      expect(find.text(gone), findsOneWidget);
      expect(find.text('Medikamente'), findsNothing);
      expect(find.text('Aufgaben'), findsOneWidget);
    });

    testWidgets('ist das Ziel schon erreicht, bleibt die Liste', (tester) async {
      await tester.runAsync(() async => db.complete(await plain('Lüften'), day, 'Europe/Berlin'));
      await tasks(tester, ['Duschen']);
      await quiet(tester);
      await show(tester);
      expect(openTitles(tester), ['Duschen']);
      expect(find.text(away), findsNothing);
      expect(find.text('Wieder einklappen'), findsNothing);
      expect(find.textContaining('geschafft', findRichText: true), findsOneWidget);
    });

    testWidgets('ohne offene Aufgabe gibt es nichts wegzuräumen', (tester) async {
      await tester.runAsync(() => plain('Post', start: nextDay(day)));
      await quiet(tester);
      await show(tester);
      expect(find.text(empty), findsOneWidget);
      expect(find.text(away), findsNothing);
    });

    testWidgets('die Terminzeile bleibt, „Fragen aufschreiben?“ nicht', (tester) async {
      final cal = FakeCalendars()
        ..cals.add(const Cal(id: 'g', name: 'Mika', account: 'mika@example.com', writable: true, local: false))
        ..stored.add(
          CalEvent(id: '1', calendarId: 'g', title: 'Zahnarzt', start: berlin(day, 15), end: berlin(day, 16)),
        );
      await tester.runAsync(
        () => db.savePrefs(
          const SettingsCompanion(
            calendarOn: Value(true),
            readCalendarIds: Value('["g"]'),
            calKeywords: Value('Zahnarzt'),
          ),
        ),
      );
      await tasks(tester, ['Lüften']);
      await show(tester, calendars: cal);
      await until(tester, () => seen(find.text('Fragen aufschreiben?')));
      await quiet(tester);
      await until(tester, () => seen(find.text(away)));
      expect(find.textContaining('Zahnarzt', findRichText: true), findsOneWidget);
      expect(find.text('Fragen aufschreiben?'), findsNothing);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(entry('Lüften')));
      expect(find.text('Fragen aufschreiben?'), findsNothing);
    });

    testWidgets('scheitert das Aufklappen, steht es da und der nächste Tipp geht', (tester) async {
      await tasks(tester, ['Lüften']);
      await quiet(tester);
      await show(tester);
      await blockWrites(tester, 'hints_dismissed');
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(find.text(gone), findsOneWidget);
      await unblock(tester);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(entry('Lüften')));
    });

    testWidgets('Doppeltipp auf „Doch etwas machen“ öffnet keine Aufgabe', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await quiet(tester);
      await show(tester);
      final finger = tester.getCenter(find.text('Doch etwas machen'));
      await tester.tapAt(finger);
      for (var i = 0; i < 100 && !seen(entry('Lüften')); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(tester.getRect(find.byType(TrackRow).first).contains(finger), isTrue, reason: 'sonst prüft es nichts');
      await tester.tapAt(finger);
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tapAt(finger);
      await until(tester, () => seen(find.byType(EditorScreen)));
    });

    testWidgets('„+ Aufgabe“ geht auch gleich nach dem Umräumen', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await quiet(tester);
      await show(tester);
      await tester.tap(find.text('Doch etwas machen'));
      for (var i = 0; i < 100 && !seen(entry('Lüften')); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await tester.tap(find.widgetWithText(FilledButton, 'Aufgabe'));
      await settle(tester);
      expect(find.byType(EditorScreen), findsOneWidget);
    });
  });

  group('Abhaken', () {
    final button = find.descendant(of: find.byType(MiniPlayer), matching: find.byType(IconButton));

    // ohne settle, sonst ist die Sperre schon vorbei
    Future<void> quickly(WidgetTester tester, bool Function() there) async {
      for (var i = 0; i < 100 && !there(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(there(), isTrue);
    }

    testWidgets('Doppeltipp am Mini-Player nimmt die nächste Aufgabe nicht mit', (tester) async {
      await tester.runAsync(() => db.setGoal(3, day));
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester);
      final [a, b, _] = openTitles(tester);
      await tester.tap(button);
      await quickly(tester, () => playing(tester) == b);
      await tester.tap(button);
      await settle(tester);
      expect(doneTitles(tester), [a]);
      expect(playing(tester), b);
    });

    testWidgets('ein Teilschritt nach dem anderen, ohne eine Sekunde zu warten', (tester) async {
      await tester.runAsync(
        () => db.saveTask(
          TasksCompanion(title: const Value('Bad'), repeatKind: const Value(RepeatKind.daily), startDay: Value(day)),
          [
            for (final step in ['Spiegel', 'Becken', 'Boden']) StepDraft(step),
          ],
        ),
      );
      await show(tester);
      String? step() => tester.widget<MiniPlayer>(find.byType(MiniPlayer)).next?.current?.title;
      expect(step(), 'Spiegel');
      final since = Stopwatch()..start();
      await tester.tap(button);
      await quickly(tester, () => step() == 'Becken');
      await tester.tap(button);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(step(), 'Becken');
      while (since.elapsedMilliseconds < 400) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      await tester.tap(button);
      await quickly(tester, () => step() == 'Boden');
    });

    for (final (name, table, finger, there) in [
      ('am Haken', 'completions', () => ring('Lüften'), 'Erledigt: Lüften'),
      ('am Mini-Player', 'completions', () => button, 'Erledigt: Lüften'),
      ('am Medikament', 'intakes', () => ring('Metoprolol'), 'Genommen: Metoprolol'),
    ]) {
      testWidgets('ein Schreibfehler $name steht da, der nächste Tipp geht gleich', (tester) async {
        await tasks(tester, ['Lüften']);
        await tester.runAsync(pills);
        await show(tester);
        await blockWrites(tester, table);
        await tester.tap(finger());
        await quickly(tester, () => seen(find.text(notSaved)));
        await unblock(tester);
        await tester.tap(finger());
        await quickly(tester, () => seen(find.text(there)));
      });
    }

    Future<int> taken(WidgetTester tester) async =>
        (await tester.runAsync(() => (db.select(db.intakes)..where((t) => t.deletedAt.isNull())).get()))!.length;

    for (final (gap, slots) in [
      (100, [8 * 60]),
      (450, [8 * 60]),
      (450, [8 * 60, 20 * 60]),
    ]) {
      testWidgets('ein zweiter Tipp nach $gap ms ändert am Medikament nichts, ${slots.length} am Tag', (tester) async {
        await tester.runAsync(() => pills(slots: slots));
        await show(tester);
        await tester.tap(ring('Metoprolol'));
        await quickly(tester, () => find.textContaining('Genommen: ').evaluate().isNotEmpty);
        await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: gap)));
        await tester.pump(Duration(milliseconds: gap));
        await tester.tap(ring('Metoprolol'));
        await settle(tester);
        expect(await taken(tester), 1);
      });
    }

    testWidgets('Zurücknehmen geht nach zwei Sekunden, ein Schreibfehler dabei steht da', (tester) async {
      await tester.runAsync(pills);
      await show(tester);
      await tester.tap(ring('Metoprolol'));
      await quickly(tester, () => seen(find.text('Genommen: Metoprolol')));
      // solange neu geladen wird, zählt kein weiterer Tipp
      await until(tester, () => seen(find.textContaining('für heute genommen')));
      await settle(tester);
      // die Sperre misst echte Zeit
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2100)));
      await tester.pump(const Duration(seconds: 2));
      await blockWrites(tester, 'intakes', on: 'UPDATE');
      await tester.tap(ring('Metoprolol'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(await taken(tester), 1);
      await unblock(tester);
      await tester.tap(ring('Metoprolol'));
      await until(tester, () => !seen(find.textContaining('für heute genommen')));
      expect(await taken(tester), 0);
    });
  });

  group('Nur eine Sache', () {
    void same(WidgetTester tester) => expect(openTitles(tester), [playing(tester)]);

    testWidgets('erst ab zwei offenen Aufgaben', (tester) async {
      await tasks(tester, ['Lüften']);
      await show(tester);
      expect(find.text('Nur eine Sache'), findsNothing);
      await tasks(tester, ['Duschen']);
      await until(tester, () => seen(find.text('Nur eine Sache')));
      expect(
        tester.getBottomLeft(find.text('Nur eine Sache')).dy,
        lessThan(tester.getTopLeft(find.byType(TrackRow).first).dy),
      );
    });

    testWidgets('Liste und Mini-Player zeigen immer dieselbe, „Alle zeigen“ lässt keinen Merker übrig', (tester) async {
      await tester.runAsync(() => db.setGoal(2, day));
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester);
      final all = openTitles(tester);
      final [a, b, c] = all;
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => openTitles(tester).length == 1);
      expect(openTitles(tester), [a]);
      same(tester);
      expect(find.text('Nur eine Sache'), findsNothing);
      expect(find.textContaining('Ziel 0/2 · Eine Sache reicht', findRichText: true), findsOneWidget);
      iconsBeside(tester, {'Etwas anderes': Icons.shuffle_rounded, 'Alle zeigen': Icons.unfold_more_rounded});

      for (final next in [b, c, a]) {
        await tap(tester, find.text('Etwas anderes'));
        await until(tester, () => openTitles(tester).single == next);
        same(tester);
      }
      await tap(tester, find.text('Etwas anderes'));
      await until(tester, () => openTitles(tester).single == b);
      expect(await hints(tester), hasLength(3));

      await show(tester);
      expect(openTitles(tester), [b]);

      await tap(tester, find.text('Alle zeigen'));
      await until(tester, () => openTitles(tester).length == 3);
      expect(openTitles(tester), all);
      expect(playing(tester), a);
      expect(await hints(tester), isEmpty);
    });

    testWidgets('Abhaken geht zur nächsten, Erledigtes bleibt und lässt sich zurücknehmen', (tester) async {
      await tester.runAsync(() => db.setGoal(3, day));
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester);
      final [a, b, c] = openTitles(tester);
      await tap(tester, find.text('Nur eine Sache'));
      await tap(tester, find.text('Etwas anderes'));
      await until(tester, () => openTitles(tester).single == b);
      await tap(tester, ring(b));
      await until(tester, () => openTitles(tester).single == c);
      same(tester);
      expect(doneTitles(tester), [b]);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => openTitles(tester).single == b);

      // die Sperre am Haken läuft nach der echten Uhr
      Future<void> rest(int ms) => tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await rest(1000);
      await tap(tester, ring(b));
      await until(tester, () => openTitles(tester).single == c);
      await rest(350);
      await tap(tester, ring(c));
      await until(tester, () => openTitles(tester).single == a);
      // nur Übersprungenes ist übrig, weggeräumt ist nichts mehr
      expect(find.text('Etwas anderes'), findsNothing);
      expect(find.text('Alle zeigen'), findsNothing);
      expect(find.textContaining('Eine Sache reicht', findRichText: true), findsNothing);
      await rest(350);
      await tap(tester, ring(a));
      await until(tester, () => seen(find.text('Für heute geschafft.')));
      expect(doneTitles(tester), hasLength(3));
      expect(find.text('Alle zeigen'), findsNothing);
    });

    testWidgets('„Alle zeigen“ steht da, solange noch etwas wartet, auch nur die Haushaltszeile', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await db.setGoal(3, day);
        await addChore(db, await db.addRoom('Bad'), (title: 'Dusche putzen', every: 7, minutes: 5));
        await plain('Lüften');
        await db.dismissHint(day, 'one-thing');
      });
      await show(tester);
      final chore = find.byKey(const ValueKey('chore'));
      expect(chore, findsNothing);
      expect(find.text('Etwas anderes'), findsNothing);
      await tap(tester, find.text('Alle zeigen'));
      await until(tester, () => seen(chore));

      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(false)));
        await db.dismissHint(day, 'one-thing');
      });
      await show(tester);
      expect(openTitles(tester), ['Lüften']);
      expect(find.text('Alle zeigen'), findsNothing);
      // kommt eine dazu, gibt es wieder einen Weg zurück
      await tasks(tester, ['Duschen']);
      await until(tester, () => seen(find.text('Alle zeigen')));
      expect(openTitles(tester), hasLength(1));
    });

    testWidgets('auch „Rezept holen“ und „Als Aufgabe anlegen“ sagen, wo die neue Aufgabe steht', (tester) async {
      final cal = FakeCalendars()
        ..cals.add(const Cal(id: 'g', name: 'Mika', account: 'mika@example.com', writable: true, local: false))
        ..stored.add(
          CalEvent(id: '1', calendarId: 'g', title: 'Zahnarzt', start: berlin(day, 15), end: berlin(day, 16)),
        );
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(
            calendarOn: Value(true),
            readCalendarIds: Value('["g"]'),
            calKeywords: Value('Zahnarzt'),
          ),
        );
        await db.setGoal(3, day);
        await pills();
      });
      await tasks(tester, ['Lüften', 'Duschen']);
      await show(tester, calendars: cal);
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => openTitles(tester).length == 1);
      for (final (button, title) in [
        ('Rezept holen', 'Rezept holen: Metoprolol'),
        ('Als Aufgabe anlegen', 'Fragen für Zahnarzt aufschreiben'),
      ]) {
        await tap(tester, find.text(button));
        await until(tester, () => seen(find.text('Angelegt: $title. Sie steht unter „Alle zeigen“.')));
      }
    });

    testWidgets('verschwindet der Knopf beim Abhaken, öffnet ein Doppeltipp am Haken nichts', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await show(tester);
      final finger = tester.getCenter(find.byType(CheckRing).first);
      await tester.tapAt(finger);
      for (var i = 0; i < 100 && seen(find.text('Nur eine Sache')); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(find.text('Nur eine Sache'), findsNothing);
      await tester.tapAt(finger - const Offset(40, 0));
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
      expect(doneTitles(tester), hasLength(1));
    });

    testWidgets('Haushaltszeile und „Voller Tag“ warten, Medikamente bleiben', (tester) async {
      final cal = FakeCalendars()
        ..cals.add(const Cal(id: 'g', name: 'Mika', account: 'mika@example.com', writable: true, local: false))
        ..stored.add(CalEvent(id: '1', calendarId: 'g', title: 'Arbeit', start: berlin(day, 6), end: berlin(day, 17)));
      await tester.runAsync(() async {
        await db.savePrefs(
          const SettingsCompanion(householdOn: Value(true), calendarOn: Value(true), readCalendarIds: Value('["g"]')),
        );
        await db.setGoal(3, day);
        await addChore(db, await db.addRoom('Bad'), (title: 'Dusche putzen', every: 7, minutes: 5));
        await pills();
      });
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester, calendars: cal);
      final chore = find.byKey(const ValueKey('chore'));
      final full = find.text('Voller Tag. Heute reicht eine Sache?');
      await until(tester, () => seen(full) && seen(chore));
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => !seen(full));
      expect(chore, findsNothing);
      expect(entry('Metoprolol'), findsOneWidget);
      expect(find.text('Aufgaben'), findsNWidgets(2));
      await tap(tester, find.text('Alle zeigen'));
      await until(tester, () => seen(full) && seen(chore));
    });

    testWidgets('die ruhige Ansicht geht vor, nach dem Aufklappen gilt es weiter', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await show(tester);
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => openTitles(tester).length == 1);
      await quiet(tester);
      await until(tester, () => seen(find.text(gone)));
      expect(find.text('Alle zeigen'), findsNothing);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => openTitles(tester).length == 1);
      same(tester);
      expect(find.text('Wieder einklappen'), findsOneWidget);
    });

    testWidgets('wer eine Aufgabe anlegt, die gerade nicht dasteht, erfährt es', (tester) async {
      Future<void> add(String title) async {
        await tap(tester, find.widgetWithText(FilledButton, 'Aufgabe'));
        await until(tester, () => seen(find.byType(EditorScreen)));
        await tester.enterText(find.byType(TextField).first, title);
        await tap(tester, find.text('Speichern'));
        await until(tester, () => !seen(find.byType(EditorScreen)));
      }

      await tasks(tester, ['Lüften', 'Duschen']);
      await show(tester);
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => openTitles(tester).length == 1);
      await add('Zettel');
      await until(tester, () => seen(find.text('Gespeichert. Sie steht unter „Alle zeigen“.')));
      await quiet(tester);
      await until(tester, () => seen(find.text(gone)));
      await add('Zange');
      await until(tester, () => seen(find.text('Gespeichert. Für heute ist sie weggeräumt.')));
    });

    testWidgets('gilt nur für den App-Tag', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() async {
        await db.dismissHint(daysBefore(day, 1), 'one-thing');
        await db.dismissHint(daysBefore(day, 1), 'calm-open');
      });
      await show(tester);
      expect(openTitles(tester), hasLength(2));
    });

    testWidgets('Doppeltipp auf „Etwas anderes“ überspringt keine ungesehene, ein Schreibfehler sperrt nicht', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester);
      final [a, b, _] = openTitles(tester);
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => openTitles(tester).length == 1);
      expect(find.bySemanticsLabel('Etwas anderes statt $a'), findsOneWidget);
      await blockWrites(tester, 'hints_dismissed');
      await tap(tester, find.text('Etwas anderes'));
      await until(tester, () => seen(find.text(notSaved)));
      await unblock(tester);
      await tester.tap(find.text('Etwas anderes'));
      for (var i = 0; i < 100 && openTitles(tester).single != b; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('Etwas anderes'));
      await settle(tester);
      expect(openTitles(tester), [b]);
      semantics.dispose();
    });
  });

  group('Idee für leere Tage', () {
    Finder ideaLine() => find.textContaining('Vielleicht „');

    setUp(() async {
      await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
      // sonst stünde da der Anfang ohne Aufgaben
      await plain('Müll', start: nextDay(day));
    });

    testWidgets('steht unter „Heute steht nichts an.“, auch mit Medikament, und öffnet die Aktivitäten', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await db.deleteActivity(await db.addActivity('Klettern'));
        await db.addActivity('Angeln');
        await pills(count: 90);
      });
      await show(tester);
      expect(find.text('Vielleicht „Angeln“?'), findsOneWidget);
      expect(tester.getTopLeft(ideaLine()).dy, greaterThan(tester.getBottomLeft(find.text(empty)).dy));
      iconsBeside(tester, {'Ansehen': Icons.arrow_forward_rounded, 'Nein danke': Icons.close_rounded});
      await tap(tester, find.text('Ansehen'));
      await until(tester, () => seen(find.byType(ActivitiesScreen)));
      await tester.runAsync(() async => db.deleteActivity((await db.liveActivities()).single.id));
      await tap(tester, find.byType(BackButton));
      await until(tester, () => !seen(find.text('Vielleicht „Angeln“?')));
      final offered = tester.widget<Text>(ideaLine()).data!;
      expect(activityIdeas, contains(offered.replaceAll(RegExp('Vielleicht „|“\\?'), '')));
    });

    test('mehrere eigene wechseln sich ab', () async {
      final names = {'Angeln', 'Malen'};
      for (final n in names) {
        await db.addActivity(n);
      }
      expect({
        for (final d in [day, daysBefore(day, 1)]) (await loadToday(db, d)).idea,
      }, names);
    });

    testWidgets('„Nein danke“ gilt für heute', (tester) async {
      await show(tester);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(ideaLine()));
      expect(find.text(empty), findsOneWidget);
      expect(await hints(tester), {'idea-row'});
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(ideaLine()));
    });

    testWidgets('fehlt mit offener und mit erledigter Aufgabe', (tester) async {
      final id = (await tester.runAsync(() => plain('Lüften')))!;
      await show(tester);
      expect(ideaLine(), findsNothing);
      await tester.runAsync(() => db.complete(id, day, 'Europe/Berlin'));
      await until(tester, () => seen(find.text('Für heute geschafft.')));
      expect(ideaLine(), findsNothing);
    });

    testWidgets('fehlt neben der Haushaltszeile, nach „Heute nicht“ steht sie da', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await addChore(db, await db.addRoom('Bad'), (title: 'Dusche putzen', every: 7, minutes: 5));
      });
      await show(tester);
      expect(ideaLine(), findsNothing);
      await tap(tester, find.text('Heute nicht'));
      await until(tester, () => seen(ideaLine()));
    });

    testWidgets('eine höhere Frage geht vor, danach rückt die Idee nach', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(moodOn: Value(true))));
      await show(tester, hour: 19);
      expect(find.text('Wie war dein Tag?'), findsOneWidget);
      expect(ideaLine(), findsNothing);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => seen(ideaLine()));
      expect(find.text('Nein danke'), findsOneWidget);
    });

    testWidgets('fehlt mit Aktivitäten aus, an einem ruhigen Tag und ganz ohne Aufgaben', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(activitiesOn: Value(false))));
      await show(tester);
      expect(find.text(empty), findsOneWidget);
      expect(ideaLine(), findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(activitiesOn: Value(true))));
      await until(tester, () => seen(ideaLine()));
      await tester.runAsync(() async => db.deleteTask((await db.liveTasks()).single.id));
      await until(tester, () => seen(find.text('Noch keine Aufgaben.')));
      expect(ideaLine(), findsNothing);
      await tester.runAsync(() => plain('Müll', start: nextDay(day)));
      await until(tester, () => seen(ideaLine()));
      await quiet(tester);
      await until(tester, () => !seen(ideaLine()));
      expect(find.text(empty), findsOneWidget);
    });
  });

  group('Rezept holen', () {
    const title = 'Rezept holen: Metoprolol';
    Finder order() => find.text('Rezept holen');

    Future<void> finish(String id, DateTime at, {String? on}) => db
        .into(db.completions)
        .insert(
          CompletionsCompanion.insert(
            id: newId(),
            taskId: id,
            localDay: on ?? day,
            timeZone: 'Europe/Berlin',
            doneAt: at,
          ),
        );
    Future<bool> offered() async => (await loadToday(db, day, now: () => berlin(day, 12))).meds.single.canOrder;

    testWidgets('legt die Aufgabe für heute an, ohne Kalender und Erinnerung; Rückgängig holt den Knopf zurück', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.runAsync(pills);
      await show(tester);
      iconsBeside(tester, {'Rezept holen': Icons.add_rounded});
      expect(find.bySemanticsLabel('Rezept holen für Metoprolol'), findsOneWidget);
      await tap(tester, order());
      await until(tester, () => seen(entry(title)));
      expect(find.text('Angelegt: $title'), findsOneWidget);
      expect(order(), findsNothing);
      expect(find.text('Metoprolol reicht noch 5 Tage'), findsOneWidget);
      final task = (await tester.runAsync(db.liveTasks))!.single;
      expect((task.title, task.area, task.repeatKind), (title, Area.koerper, RepeatKind.once));
      expect((task.startDay, task.timeMin), (day, null));
      expect((task.calendarSync, task.reminderLevel), (false, Reminder.off));
      expect(taskSym(task.title), Sym.doctor);

      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(order()));
      expect(entry(title), findsNothing);
      semantics.dispose();
    });

    testWidgets('ist das Ziel heute schon erreicht, ist sie morgen dran und der Tag bleibt geschafft', (tester) async {
      await tester.runAsync(() async {
        await db.setGoal(2, day);
        await pills();
        for (final t in ['Lüften', 'Duschen']) {
          await db.complete(await plain(t), day, 'Europe/Berlin');
        }
      });
      await show(tester);
      await tap(tester, order());
      await until(tester, () => seen(find.text('Für morgen angelegt: $title')));
      expect(order(), findsNothing);
      expect(entry(title), findsNothing);
      expect(find.textContaining('geschafft', findRichText: true), findsWidgets);
      final task = (await tester.runAsync(db.liveTasks))!.firstWhere((t) => t.title == title);
      expect(task.startDay, nextDay(day));
    });

    test('abgehakt bleibt der Knopf weg, bis neu gezählt wird und es wieder knapp ist', () async {
      final med = await pills();
      expect(await offered(), isTrue);
      final id = await plain(title, kind: RepeatKind.once);
      expect(await offered(), isFalse);
      await finish(id, berlin(day, 9));
      expect(await offered(), isFalse);
      await db
          .into(db.medCounts)
          .insert(
            MedCountsCompanion.insert(
              id: newId(),
              medId: med,
              amount: 6,
              countedAt: berlin(day, 10),
              updatedAt: DateTime.now(),
            ),
          );
      expect(await offered(), isTrue);
    });

    test('erst gezählt, dann abgehakt: das Abhaken gilt 14 Tage', () async {
      await pills();
      await db.update(db.medCounts).write(MedCountsCompanion(countedAt: Value(berlin(daysBefore(day, 20), 12))));
      final id = await plain(title, start: daysBefore(day, 20), kind: RepeatKind.once);
      await finish(id, berlin(daysBefore(day, 14), 9), on: daysBefore(day, 14));
      expect(await offered(), isFalse);
      final before = daysBefore(day, 15);
      await db
          .update(db.completions)
          .write(CompletionsCompanion(localDay: Value(before), doneAt: Value(berlin(before, 9))));
      expect(await offered(), isTrue);
    });

    test('fehlt mit genug Vorrat, umbenannt steht er wieder da', () async {
      final med = await pills(count: 90);
      expect(await offered(), isFalse);
      await db.customStatement('UPDATE med_counts SET amount = 5');
      await plain(title, kind: RepeatKind.once);
      expect(await offered(), isFalse);
      await db.saveMed(MedsCompanion(id: Value(med), name: const Value('Zoloft')), [8 * 60]);
      expect(await offered(), isTrue);
    });

    testWidgets('fehlt an einem ruhigen Tag auch ohne offene Aufgabe', (tester) async {
      await tester.runAsync(pills);
      await quiet(tester);
      await show(tester);
      expect(find.text('Metoprolol reicht noch 5 Tage'), findsOneWidget);
      expect(order(), findsNothing);
    });

    testWidgets('zwei schnelle Tipps legen eine an, nach einem Schreibfehler geht der Knopf wieder', (tester) async {
      await tester.runAsync(pills);
      await show(tester);
      await blockWrites(tester, 'tasks');
      await tap(tester, order());
      await until(tester, () => seen(find.text(notSaved)));
      await unblock(tester);
      final finger = tester.getCenter(order());
      await tester.tapAt(finger);
      await tester.tapAt(finger);
      await until(tester, () => seen(entry(title)));
      expect((await tester.runAsync(db.liveTasks))!, hasLength(1));
    });
  });

  test('clearHints räumt nur den Anfang an diesem Tag weg', () async {
    await db.dismissHint(nextDay(day), 'skip:a');
    for (final what in ['skip:a', 'skip:b', 'one-thing']) {
      await db.dismissHint(day, what);
    }
    await db.clearHints(day, 'skip:');
    expect(await db.dismissedHints(day), {'one-thing'});
    expect(await db.dismissedHints(nextDay(day)), {'skip:a'});
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 1500)),
  ]) {
    testWidgets('kein Überlauf und 48er Tippflächen, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await takePicture(tester, '${name}_$kind');
      }

      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
        await db.setGoal(2, day);
        await pills();
        await plain('Müll', start: nextDay(day));
        await db.addActivity('Eine Runde um den Block mit Musik');
      });
      await show(tester, look: look, scale: scale, size: size);
      await check('leer_idee_rezept');
      await tasks(tester, ['Lüften', 'Duschen', 'Spülmaschine ausräumen']);
      await until(tester, () => seen(find.text('Nur eine Sache')));
      await check('liste');
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => seen(find.text('Alle zeigen')));
      await check('eine_sache');
      await quiet(tester);
      await until(tester, () => seen(find.byType(CalmList)));
      await check('ruhig');
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(find.text('Wieder einklappen')));
      await tester.ensureVisible(find.text('Wieder einklappen'));
      await tester.pumpAndSettle();
      await check('ruhig_offen');
      semantics.dispose();
    });
  }
}
