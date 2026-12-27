import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/labels.dart' show sessionQuestion, weekRowText;
import 'package:schritt/features/history/sleep_diary.dart' show nightQuestion;
import 'package:schritt/features/shell/section_bar.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/signs/my_plan_screen.dart' show MyPlanScreen;
import 'package:schritt/features/signs/signs.dart' show myPlan;
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const hello = 'Schön, dass du da bist. Heute reicht eine Sache.';
const eased = 'Für heute reicht eine Sache.';
const kept = 'Dein Ziel bleibt, wie es ist.';

void main() {
  late AppDb db;
  late String day;
  // einmal vorab, beim Lesen aus Dateien bräuchte jedes Neuladen Sekunden
  late final List<Bogen> forms;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    forms = await loadQuestionnaires(dir: Directory('test/assets/questionnaires'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true)));
    day = await db.today();
    await db.setGoal(3, day);
  });
  tearDown(() => db.close());

  Future<void> trace(int back) => db.saveWeight(daysBefore(day, back), 80000);
  Future<bool> due([String? on]) async => (await loadToday(db, on ?? day)).comebackDue;

  // was debugPrint schreibt, solange then läuft
  Future<List<String>> logged(Future<void> Function() then) async {
    final lines = <String>[];
    final before = debugPrint;
    debugPrint = (line, {wrapWidth}) => lines.add(line ?? '');
    try {
      await then();
    } finally {
      debugPrint = before;
    }
    return lines;
  }

  group('Wann die Zeile kommt', () {
    test('nach sieben leeren Tagen, nach sechs nicht, ohne jeden Eintrag nie', () async {
      expect(await due(), isFalse);
      await trace(8);
      expect(await due(), isTrue);
      await trace(7);
      expect(await due(), isFalse);
      expect(await due(nextDay(day)), isTrue);
    });

    test('ein Eintrag von heute lässt sie stehen', () async {
      await trace(8);
      await trace(0);
      expect(await due(), isTrue);
    });

    test('Nächte der Uhr füllen die Lücke nicht, ein Ruhetag schon', () async {
      await trace(20);
      for (final back in [1, 3, 5]) {
        await db
            .into(db.sleep)
            .insert(
              SleepCompanion.insert(
                id: newId(),
                day: daysBefore(day, back),
                minutes: 400,
                source: const Value(SleepSource.watch),
                watchMin: const Value(400),
                updatedAt: DateTime.now(),
              ),
            );
      }
      expect(await due(), isTrue);
      final rest = daysBefore(day, 4);
      await db.addTokenEvent(TokenKind.rest, forDay: rest, onDay: rest);
      expect(await due(), isFalse);
      expect((await due(daysBefore(rest, -7)), await due(daysBefore(rest, -8))), (false, true));
    });

    test('gestern gerettet, heute eingetragen: sie bleibt', () async {
      await trace(12);
      await db.addTokenEvent(TokenKind.rescue, forDay: daysBefore(day, 1), onDay: day);
      expect(await due(), isTrue);
    });

    test('nach einer Antwort erst nach der nächsten Pause wieder', () async {
      await trace(12);
      await db.setBackDay(daysBefore(day, 1));
      expect(await due(), isFalse);
      await db.setBackDay(daysBefore(day, 7));
      expect(await due(), isFalse);
      await db.setBackDay(daysBefore(day, 8));
      expect(await due(), isTrue);
      await db.setBackDay(day);
      expect(await due(), isFalse);
    });

    test('auch über erledigte Aufgaben', () async {
      final id = await db.saveTask(
        TasksCompanion(
          title: const Value('Lüften'),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(daysBefore(day, 20)),
        ),
        const [],
      );
      await db.complete(id, daysBefore(day, 8), 'Europe/Berlin');
      expect(await due(), isTrue);
      await db.complete(id, day, 'Europe/Berlin');
      expect(await due(), isTrue);
      await db.complete(id, daysBefore(day, 2), 'Europe/Berlin');
      expect(await due(), isFalse);
    });

    test('lassen sich die Spuren nicht lesen, lädt „Heute“ ohne die Zeile', () async {
      await trace(8);
      // loadToday selbst braucht diese Tabelle nicht
      await db.customStatement('ALTER TABLE anxiety_log RENAME TO weg');
      final lines = await logged(() async => expect(await due(), isFalse));
      expect(lines.single, startsWith('Wiedereinstieg nicht geprüft: SqliteException'));
      expect(lines.single, isNot(contains('20')));
    });

    test('nach den Spuren fragt es nur, wenn die Antwort noch offen ist', () async {
      await db.customStatement('ALTER TABLE anxiety_log RENAME TO weg');
      await trace(8);
      await db.setBackDay(day);
      expect(await logged(due), isEmpty);
      await db.setBackDay(null);
      expect(await logged(due), hasLength(1));
      final id = await db.saveTask(
        TasksCompanion(
          title: const Value('Lüften'),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(daysBefore(day, 20)),
        ),
        const [],
      );
      await db.complete(id, daysBefore(day, 1), 'Europe/Berlin');
      expect(await logged(due), isEmpty);
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> until(WidgetTester tester, bool Function() there, [String? why]) async {
    for (var i = 0; i < 100 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue, reason: why);
  }

  // ohne settle, sonst ist die Sperre nach dem Umräumen schon vorbei
  Future<void> quickly(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 200 && !there(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    // kam das Laden erst eben an, verfiele der Tipp in der Sperre nach dem Umräumen
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(f);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tasks(WidgetTester tester, List<String> titles) => tester.runAsync(() async {
    for (final t in titles) {
      await db.saveTask(
        TasksCompanion(
          title: Value(t),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(daysBefore(day, 30)),
        ),
        const [],
      );
    }
  });

  Future<void> show(
    WidgetTester tester, {
    FakeCalendars? calendars,
    DateTime Function()? now,
    LoadBoegen? boegen,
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
          now: now ?? () => berlin(day, 12),
          boegen: boegen ?? () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.byType(SectionBar)));
    await settle(tester);
  }

  // Ziel, Merker und Zahl der Zielzeilen nur für heute
  // lädt die Seite noch, gibt erst ein pump die Datenbank frei; nur zu warten, bliebe hier für immer stehen
  Future<T> meanwhile<T>(WidgetTester tester, Future<T> Function() ask) async {
    final got = <T>[];
    await tester.runAsync(() async => unawaited(ask().then(got.add)));
    await quickly(tester, () => got.isNotEmpty);
    return got.single;
  }

  Future<(int, String?, int)> state(WidgetTester tester) => meanwhile(
    tester,
    () async => (await db.goalOn(day), (await db.prefs()).backDay, (await db.goalDayRows()).length),
  );

  Finder button(String word) =>
      find.ancestor(of: find.text(word), matching: find.byWidgetPredicate((w) => w is TextButton));

  Future<void> blockWrites(WidgetTester tester, String table, String on) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  group('Antworten', () {
    testWidgets('„So machen“ setzt das Ziel nur für heute auf 1, Rückgängig stellt beides wieder her', (tester) async {
      final semantics = tester.ensureSemantics();
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      late final String old;
      await tester.runAsync(() async {
        await trace(9);
        await db.setBackDay(old = daysBefore(day, 40));
      });
      await show(tester);
      expect(find.text(hello), findsOneWidget);
      expect(find.descendant(of: button('So machen'), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      expect(find.descendant(of: button('Nein danke'), matching: find.byIcon(Icons.close_rounded)), findsOneWidget);
      expect(find.bySemanticsLabel('So machen, $hello'), findsOneWidget);
      expect(find.bySemanticsLabel('Nein danke, $hello'), findsOneWidget);
      expect(find.textContaining('Ziel 0/3', findRichText: true), findsOneWidget);

      await tap(tester, find.text('So machen'));
      await until(tester, () => !seen(find.text(hello)));
      expect(find.text(eased), findsOneWidget);
      expect(find.textContaining('Ziel 0/1', findRichText: true), findsOneWidget);
      expect(await state(tester), (1, day, 1));
      expect((await tester.runAsync(() => db.goalOn(nextDay(day))))!, 3);

      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(hello)));
      expect(find.textContaining('Ziel 0/3', findRichText: true), findsOneWidget);
      expect(await state(tester), (3, old, 0));
      semantics.dispose();
    });

    testWidgets('„Mein Plan“ steht nur bei eingeschaltetem Bereich dabei und beantwortet die Zeile nicht', (
      tester,
    ) async {
      await tasks(tester, ['Lüften']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      expect(find.text(hello), findsOneWidget);
      expect(find.text(myPlan), findsNothing);
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(signsOn: Value(true))));
      await until(tester, () => seen(find.text(myPlan)));
      final x = [
        for (final word in ['So machen', myPlan, 'Nein danke']) tester.getTopLeft(find.text(word)),
      ];
      expect(x[0].dy < x[1].dy || x[0].dx < x[1].dx, isTrue);
      expect(x[1].dy < x[2].dy || x[1].dx < x[2].dx, isTrue);
      await tap(tester, find.text(myPlan));
      await until(tester, () => seen(find.byType(MyPlanScreen)));
      await tap(tester, find.byType(BackButton));
      await until(tester, () => !seen(find.byType(MyPlanScreen)));
      expect(find.text(hello), findsOneWidget);
    });

    for (final (name, today) in [('immer', false), ('nur heute', true)]) {
      testWidgets('ist das Ziel schon $name 1, schließt „So machen“ nur die Zeile', (tester) async {
        await tasks(tester, ['Lüften']);
        await tester.runAsync(() async {
          await trace(9);
          await (today ? db.setGoalDay(day, 1) : db.setGoal(1, day));
        });
        final (_, _, rows) = await state(tester);
        await show(tester);
        await tap(tester, find.text('So machen'));
        await until(tester, () => !seen(find.text(hello)));
        expect(await state(tester), (1, day, rows));
        await tap(tester, find.text('Rückgängig'));
        await until(tester, () => seen(find.text(hello)));
        expect(await state(tester), (1, null, rows));
      });
    }

    testWidgets('„Nein danke“ lässt das Ziel stehen und gilt über einen Neustart', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.text(hello)));
      expect(find.text(kept), findsOneWidget);
      expect(await state(tester), (3, day, 0));
      await show(tester);
      expect(find.text(hello), findsNothing);
      expect(await state(tester), (3, day, 0));
    });

    testWidgets('„Nein danke“ lässt sich zurücknehmen', (tester) async {
      await tasks(tester, ['Lüften']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.text(hello)));
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(hello)));
      expect(await state(tester), (3, null, 0));
    });

    for (final word in ['So machen', 'Nein danke']) {
      testWidgets('scheitert „$word“, ist nichts halb gespeichert und der nächste Tipp geht', (tester) async {
        await tasks(tester, ['Lüften', 'Duschen']);
        await tester.runAsync(() => trace(9));
        await show(tester);
        await blockWrites(tester, 'settings', 'UPDATE');
        await tap(tester, find.text(word));
        await until(tester, () => seen(find.text(notSaved)));
        expect(find.text(hello), findsOneWidget);
        expect(await state(tester), (3, null, 0));
        await unblock(tester);
        await tap(tester, find.text(word));
        await until(tester, () => !seen(find.text(hello)));
      });
    }

    testWidgets('scheitert „Rückgängig“, steht es da und die Antwort gilt weiter', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await tap(tester, find.text('So machen'));
      await until(tester, () => seen(find.text(eased)));
      await blockWrites(tester, 'settings', 'UPDATE');
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(notSaved)));
      expect(await state(tester), (1, day, 1));
      await unblock(tester);
    });

    testWidgets('Doppeltipp auf „So machen“ trifft nicht, was danach dort steht', (tester) async {
      await tasks(tester, ['Lüften']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      final finger = tester.getCenter(find.text('So machen'));
      await tester.tapAt(finger);
      await quickly(tester, () => !seen(find.text(hello)));
      expect(tester.getRect(find.byType(TrackRow).first).contains(finger), isTrue, reason: 'sonst prüft es nichts');
      await tester.tapAt(finger);
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
      expect(await state(tester), (1, day, 1));
    });
  });

  group('Rangfolge', () {
    final idea = find.text('Vielleicht „Angeln“?');
    // Aktivitäten an und eine Aufgabe, die erst später dran ist
    Future<void> idle() async {
      await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
      await db.addActivity('Angeln');
      await db.saveTask(
        TasksCompanion(
          title: const Value('Müll'),
          repeatKind: const Value(RepeatKind.once),
          startDay: Value(daysBefore(day, -3)),
        ),
        const [],
      );
    }

    Future<void> calendarOn() => db.savePrefs(
      const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]'), calKeywords: Value('Zahnarzt')),
    );
    FakeCalendars calendar(String title, int from, int to) => FakeCalendars()
      ..cals.add(const Cal(id: 'g', name: 'Mika', account: 'mika@example.com', writable: true, local: false))
      ..stored.add(CalEvent(id: '1', calendarId: 'g', title: title, start: berlin(day, from), end: berlin(day, to)));
    Future<Dish> dish(String name, Effort effort) async {
      await db.savePrefs(const SettingsCompanion(foodOn: Value(true)));
      final id = await db.saveDish(DishesCompanion(name: Value(name), effort: Value(effort)), '');
      return (await db.liveDishes()).firstWhere((d) => d.id == id);
    }

    for (final (name, line, at, setUp, cals)
        in <(String, String, int, Future<void> Function(), FakeCalendars? Function())>[
          (
            'die Stunde',
            sessionQuestion,
            15,
            () async {
              await db.savePrefs(const SettingsCompanion(apptsOn: Value(true), sessionOn: Value(true)));
              await db.saveAppointment(title: 'Therapie', at: berlin(day, 13), kind: ApptKind.therapy);
            },
            () => null,
          ),
          (
            'die Nacht',
            nightQuestion,
            8,
            () => db.savePrefs(const SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(true))),
            () => null,
          ),
          ('der volle Tag', 'Voller Tag. Heute reicht eine Sache?', 12, calendarOn, () => calendar('Arbeit', 6, 17)),
          ('Fragen zum Termin am Vormittag', 'Fragen aufschreiben?', 8, calendarOn, () => calendar('Zahnarzt', 11, 12)),
          (
            'Fragen zum Termin am Nachmittag',
            'Fragen aufschreiben?',
            12,
            calendarOn,
            () => calendar('Zahnarzt', 15, 16),
          ),
          (
            'der Abend-Check',
            'Wie war dein Tag?',
            19,
            () => db.savePrefs(const SettingsCompanion(moodOn: Value(true))),
            () => null,
          ),
          ('Essen ohne Kochen', 'Vielleicht Müsli?', 12, () => dish('Müsli', Effort.none), () => null),
          (
            'Essen zum Kochen',
            'Heute gibt es Chili.',
            12,
            () async => db.planDish(day, (await dish('Chili', Effort.cook)).id),
            () => null,
          ),
          (
            'der Fragebogen',
            'Ein Fragebogen ist dran.',
            12,
            () =>
                db.savePrefs(const SettingsCompanion(questionnairesOn: Value(true), questionnaires: Value('["who5"]'))),
            () => null,
          ),
        ]) {
      testWidgets('geht vor, und danach fragt heute nichts mehr: $name', (tester) async {
        await tasks(tester, ['Lüften', 'Duschen', 'Post']);
        await tester.runAsync(() async {
          await trace(9);
          await setUp();
          // gestern geantwortet, so steht erst die andere Frage da
          await db.setBackDay(daysBefore(day, 1));
        });
        await show(tester, calendars: cals(), now: () => berlin(day, at), boegen: () async => forms);
        await until(tester, () => seen(find.text(line)));
        expect(find.text(hello), findsNothing);

        await tester.runAsync(() => db.setBackDay(null));
        await until(tester, () => seen(find.text(hello)));
        expect(find.text(line), findsNothing);
        expect(find.text('Nein danke'), findsOneWidget);

        await tap(tester, find.text('Nein danke'));
        await until(tester, () => !seen(find.text(hello)));
        await settle(tester);
        expect(find.text(line), findsNothing);
        expect(find.text('Nein danke'), findsNothing);
      });
    }

    testWidgets('geht vor, und danach fragt heute nichts mehr: der Wochenrückblick', (tester) async {
      await tester.runAsync(() async {
        await trace(9);
        await db.savePrefs(
          const SettingsCompanion(moodOn: Value(false), sleepOn: Value(false), weekReviewOn: Value(true)),
        );
        await db.saveDayLog(day, const DayLogDraft(mood: 3));
        await db.setBackDay(daysBefore(day, 1));
      });
      await tasks(tester, ['Lüften']);
      // ein Sonntag
      await show(tester, now: () => berlin('2026-12-13', 19));
      await until(tester, () => seen(find.text(weekRowText)));
      await tester.runAsync(() => db.setBackDay(null));
      await until(tester, () => seen(find.text(hello)));
      expect(find.text(weekRowText), findsNothing);
      await tap(tester, find.text('So machen'));
      await until(tester, () => !seen(find.text(hello)));
      await settle(tester);
      expect(find.text(weekRowText), findsNothing);
    });

    testWidgets('auch die Idee bei der leeren Liste wartet bis morgen', (tester) async {
      await tasks(tester, ['Lüften']);
      await tester.runAsync(() async {
        await trace(9);
        await idle();
      });
      await show(tester);
      expect(find.text(hello), findsOneWidget);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.text(hello)));
      await tester.runAsync(
        () async => db.deleteTask((await db.liveTasks()).firstWhere((t) => t.title == 'Lüften').id),
      );
      await until(tester, () => seen(find.text('Heute steht nichts an.')));
      expect(idea, findsNothing);
      // am Tag danach ist wieder alles wie sonst
      await tester.runAsync(() => db.setBackDay(daysBefore(day, 1)));
      await until(tester, () => seen(idea));
      expect(find.text(hello), findsNothing);
    });

    testWidgets('ist heute nichts fällig, fehlt sie, bis eine Aufgabe dazukommt', (tester) async {
      await tester.runAsync(() async {
        await trace(9);
        await idle();
      });
      await show(tester);
      expect(find.text(hello), findsNothing);
      expect(idea, findsOneWidget);
      await tasks(tester, ['Lüften']);
      await until(tester, () => seen(find.text(hello)));
    });

    testWidgets('ist das Ziel geschafft, geht sie von selbst, und ein Tipp in dem Moment trifft nichts', (
      tester,
    ) async {
      await tasks(tester, ['Lüften', 'Duschen', 'Post', 'Müll']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      Future<List<Completion>> done() async => (await tester.runAsync(db.liveCompletions))!;
      Future<void> finish(int nth) =>
          tester.runAsync(() async => db.complete((await db.liveTasks())[nth].id, day, 'Europe/Berlin'));
      await finish(0);
      // das Neuladen hält die Datenbank, bis der Test weiterläuft
      await settle(tester);
      await finish(1);
      await until(tester, () => seen(find.textContaining('Ziel 2/3', findRichText: true)));
      expect(find.text(hello), findsOneWidget);

      await finish(2);
      await quickly(tester, () => !seen(find.text(hello)));
      expect(find.textContaining('Ziel 3/3 · geschafft', findRichText: true), findsOneWidget);
      await tester.tap(find.byType(CheckRing).first);
      await settle(tester);
      expect(await done(), hasLength(3));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byType(CheckRing).first);
      await until(tester, () => seen(find.textContaining('Erledigt: ')));
      expect(await done(), hasLength(4));
      // nichts beantwortet, der Eintrag von heute reicht für morgen
      expect(await state(tester), (3, null, 0));
      expect((await tester.runAsync(() => due(nextDay(day))))!, isFalse);
    });

    testWidgets('am Haken abgehakt: ein Doppeltipp nimmt die nächste nicht mit, Rückgängig holt die Zeile zurück', (
      tester,
    ) async {
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await tester.runAsync(() async {
        await trace(9);
        await db.setGoal(1, day);
      });
      await show(tester);
      final finger = tester.getCenter(find.byType(CheckRing).at(1));
      await tester.tapAt(finger);
      await quickly(tester, () => !seen(find.text(hello)));
      await tester.tapAt(finger);
      await settle(tester);
      expect((await tester.runAsync(db.liveCompletions))!, hasLength(1));
      expect(find.byType(EditorScreen), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(hello)));
    });

    for (final answered in [false, true]) {
      testWidgets(
        'nichts nennt die Länge der Pause, auch nach „Heute geht nichts“ ${answered ? 'mit' : 'ohne'} Antwort',
        (tester) async {
          await tester.runAsync(() async {
            final last = daysBefore(day, 9);
            final id = await db.saveTask(
              TasksCompanion(
                title: const Value('Bad putzen'),
                repeatKind: const Value(RepeatKind.everyNDays),
                everyN: const Value(7),
                startDay: Value(daysBefore(day, 30)),
              ),
              const [],
            );
            await db.complete(id, last, 'Europe/Berlin');
            final bread = await dish('Müsli', Effort.none);
            await db.saveMeal(MealsCompanion(day: Value(last), name: Value(bread.name), dishId: Value(bread.id)));
          });
          final length = find.textContaining(RegExp(r'9\sTage|zuletzt vor'), findRichText: true);
          await show(tester);
          expect(find.text(hello), findsOneWidget);
          expect(length, findsNothing);
          if (answered) {
            await tap(tester, find.text('Nein danke'));
            await until(tester, () => !seen(find.text(hello)));
            expect(length, findsNothing);
          }
          await tester.runAsync(() => tokenActions(db, day).quietToday());
          await until(tester, () => seen(find.textContaining('Vielleicht Müsli?')));
          expect(find.text('Vielleicht Müsli? Gab es schon länger nicht.'), findsOneWidget);
          expect(length, findsNothing);
          await tap(tester, find.text('Doch etwas machen'));
          await until(tester, () => seen(find.byType(TrackRow)));
          expect(length, findsNothing);
        },
      );
    }

    testWidgets('nach „Heute geht nichts“ fehlt sie, auch aufgeklappt; Essen ohne Kochen bleibt', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() async {
        await trace(9);
        await dish('Müsli', Effort.none);
      });
      await show(tester);
      expect(find.text(hello), findsOneWidget);
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => seen(find.text('Vielleicht Müsli?')));
      expect(find.text(hello), findsNothing);
      expect(find.text('Für heute ist alles weggeräumt.'), findsOneWidget);
      await tap(tester, find.text('Doch etwas machen'));
      await until(tester, () => seen(find.text('Wieder einklappen')));
      expect(find.text(hello), findsNothing);
      // der stille Tag ist selbst eine Spur, morgen kommt sie also nicht nach
      expect((await tester.runAsync(() => due(nextDay(day))))!, isFalse);
    });

    testWidgets('erst beantwortet, dann „Heute geht nichts“: Essen ohne Kochen darf noch kommen', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() async {
        await trace(9);
        await dish('Müsli', Effort.none);
      });
      await show(tester);
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => !seen(find.text(hello)));
      await settle(tester);
      expect(find.text('Vielleicht Müsli?'), findsNothing);
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => seen(find.text('Vielleicht Müsli?')));
    });

    testWidgets('verträgt sich mit „Nur eine Sache“', (tester) async {
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await tap(tester, find.text('Nur eine Sache'));
      await until(tester, () => seen(find.text('Alle zeigen')));
      expect(find.text(hello), findsOneWidget);
      await tap(tester, find.text('So machen'));
      await until(tester, () => !seen(find.text(hello)));
      expect(find.text('Alle zeigen'), findsOneWidget);
      expect(find.textContaining('Ziel 0/1 · Eine Sache reicht', findRichText: true), findsOneWidget);
    });
  });

  group('Tageswechsel bei offener App', () {
    // die beiden Zonen liegen immer genau einen Tag auseinander
    Future<void> zone(String name) => db.savePrefs(SettingsCompanion(timeZone: Value(name)));
    Future<void> evening(WidgetTester tester) => tester.runAsync(() async {
      await zone('Pacific/Honolulu');
      day = await db.today();
      await db.customStatement('DELETE FROM goals');
      await db.setGoal(3, daysBefore(day, 20));
    });
    Future<void> morning(WidgetTester tester) => tester.runAsync(() => zone('Pacific/Kiritimati'));

    testWidgets('der siebte leere Tag geht zu Ende: die Zeile kommt, ein Tipp in dem Moment trifft nichts', (
      tester,
    ) async {
      await evening(tester);
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await tester.runAsync(() => trace(7));
      await show(tester);
      expect(find.text(hello), findsNothing);
      await morning(tester);
      await quickly(tester, () => seen(find.text(hello)));
      final finger = tester.getCenter(find.byType(TrackRow).first);
      await tester.tapAt(finger);
      await tester.tap(find.text('So machen'));
      await settle(tester);
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.text(hello), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      await tap(tester, find.text('So machen'));
      await until(tester, () => !seen(find.text(hello)));
      day = nextDay(day);
      expect(await state(tester), (1, day, 1));
    });

    testWidgets('ohne Antwort und ohne Eintrag steht sie morgen noch da, mit Eintrag nicht', (tester) async {
      await evening(tester);
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      expect(find.text(hello), findsOneWidget);
      final before = find.textContaining('Ziel 0/3', findRichText: true);
      expect(before, findsOneWidget);
      await morning(tester);
      await until(tester, () => seen(find.text(dayAndMonth(nextDay(day)))));
      expect(find.text(hello), findsOneWidget);
      await evening(tester);
      await until(tester, () => seen(find.text(dayAndMonth(day))));
      await tester.runAsync(() => trace(0));
      await morning(tester);
      await until(tester, () => seen(find.text(dayAndMonth(nextDay(day)))));
      expect(find.text(hello), findsNothing);
    });

    testWidgets('gestern „So machen“: heute gilt wieder das alte Ziel, und die anderen Fragen kommen', (tester) async {
      await evening(tester);
      await tester.runAsync(() async {
        await trace(9);
        await db.savePrefs(
          const SettingsCompanion(
            questionnairesOn: Value(true),
            questionnaires: Value('["who5"]'),
            // die Testuhr steht in der neuen Zone auf Abend
            moodOn: Value(false),
            sleepOn: Value(false),
          ),
        );
      });
      await tasks(tester, ['Lüften', 'Duschen', 'Post']);
      await show(tester, boegen: () async => forms);
      final form = find.text('Ein Fragebogen ist dran.');
      await tap(tester, find.text('So machen'));
      await until(tester, () => seen(find.textContaining('Ziel 0/1', findRichText: true)));
      expect(form, findsNothing);
      await morning(tester);
      await until(tester, () => seen(form));
      expect(find.text(hello), findsNothing);
      expect(find.textContaining('Ziel 0/3', findRichText: true), findsOneWidget);
    });

    // roh geschrieben, damit db.changes schweigt
    Future<void> silently(WidgetTester tester) =>
        meanwhile(tester, () => db.customStatement("UPDATE settings SET time_zone = 'Pacific/Kiritimati'"));

    testWidgets('getippt, bevor der neue Tag geladen ist: es gilt der neue', (tester) async {
      await evening(tester);
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await silently(tester);
      await tap(tester, find.text('So machen'));
      await until(tester, () => !seen(find.text(hello)));
      expect(await tester.runAsync(() => db.goalOn(day)), 3);
      day = nextDay(day);
      expect(await state(tester), (1, day, 1));
    });

    testWidgets('„Rückgängig“ nach dem Wechsel nimmt die Antwort von gestern zurück', (tester) async {
      await evening(tester);
      await tasks(tester, ['Lüften', 'Duschen']);
      await tester.runAsync(() => trace(9));
      await show(tester);
      await tester.tap(find.text('So machen'));
      await quickly(tester, () => seen(find.text(eased)));
      await tester.pump(const Duration(milliseconds: 500));
      await silently(tester);
      await tester.tap(find.text('Rückgängig'));
      await until(tester, () => seen(find.text(hello)));
      expect(await state(tester), (3, null, 0));
    });
  });

  for (final (kind, look, scale, size) in [
    ('hell', Brightness.light, 1.0, const Size(412, 892)),
    ('dunkel', Brightness.dark, 1.0, const Size(412, 892)),
    ('200', Brightness.light, 2.0, const Size(360, 1500)),
    ('200_dunkel', Brightness.dark, 2.0, const Size(360, 1500)),
  ]) {
    testWidgets('kein Überlauf, 48er Tippflächen und genug Kontrast, $kind', (tester) async {
      final semantics = tester.ensureSemantics();
      Future<void> check(String name) async {
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await takePicture(tester, '${name}_$kind');
      }

      await tasks(tester, ['Lüften', 'Duschen', 'Spülmaschine ausräumen']);
      await tester.runAsync(() => trace(9));
      await show(tester, look: look, scale: scale, size: size);
      await check('zurueck');
      await tap(tester, find.text('So machen'));
      await until(tester, () => seen(find.text(eased)));
      await check('so_machen');
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.text(hello)));
      await tap(tester, find.text('Nein danke'));
      await until(tester, () => seen(find.text(kept)));
      await check('nein_danke');
      semantics.dispose();
    });
  }
}
