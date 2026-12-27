import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/history/history.dart' show statsInput;
import 'package:schritt/features/history/labels.dart' show homeworkHeading;
import 'package:schritt/features/household/household_screen.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/household/setup_screen.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/features/settings/areas_screen.dart';
import 'package:schritt/features/today/player.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/tasks/templates.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/stats.dart' show stats;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      const SettingsCompanion(householdOn: Value(true), onboarded: Value(true), notifyAsked: Value(true)),
    );
    day = await db.today();
    await db.setGoal(1, day);
  });
  tearDown(() => db.close());

  Future<String> chore(String room, String title, {int every = 7, int? minutes = 5}) =>
      addChore(db, room, (title: title, every: every, minutes: minutes));

  Future<String> plain(
    String title, {
    RepeatKind kind = RepeatKind.daily,
    int everyN = 0,
    Reminder reminder = Reminder.off,
    int? time,
    List<String> steps = const [],
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      area: const Value(Area.haushalt),
      repeatKind: Value(kind),
      everyN: Value(everyN),
      startDay: Value(daysBefore(day, 20)),
      reminderLevel: Value(reminder),
      timeMin: Value(time),
      calendarSync: Value(time != null),
    ),
    [for (final s in steps) StepDraft(s)],
  );

  Future<void> tick(String id, String on) => db.complete(id, on, 'Europe/Berlin');

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 60 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  bool seen(Finder f) => f.evaluate().isNotEmpty;

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  void tall(WidgetTester tester, {double scale = 1}) {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> show(WidgetTester tester, Widget page, Finder ready, {double scale = 1}) async {
    tall(tester, scale: scale);
    await tester.pumpWidget(MaterialApp(key: UniqueKey(), theme: buildTheme(Brightness.light), home: page));
    await until(tester, () => seen(ready));
  }

  // mit einer Seite darunter, damit es ein Zurück gibt
  Future<void> push(WidgetTester tester, Widget page, Finder ready) async {
    await show(tester, const Scaffold(body: Text('drunter')), find.text('drunter'));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => page));
    await until(tester, () => seen(ready));
    await tester.pumpAndSettle();
  }

  Future<void> askedOnce(WidgetTester tester) async {
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Änderungen verwerfen?'), findsOneWidget);
    await tap(tester, find.text('Weiter bearbeiten'));
    expect(find.text('Änderungen verwerfen?'), findsNothing);
  }

  Future<FakeNotifier> today(WidgetTester tester, {double scale = 1}) async {
    tall(tester, scale: scale);
    final notifier = FakeNotifier();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Shell(
          db: db,
          notifier: notifier,
          calendars: FakeCalendars(),
          unlocker: FakeUnlocker(),
          replanner: Replanner(
            db,
            notifier,
            FakeCalendars(),
            waker: FakeWaker(),
            vision: FakeVision(),
            dir: Directory.systemTemp,
          ),
          now: () => berlin(day, 7),
          boegen: () async => const [],
        ),
      ),
    );
    await until(tester, () => seen(find.text('Heute')));
    await settle(tester);
    return notifier;
  }

  group('Vorschläge', () {
    test('Räume und Sachen ohne Doppelte, Rhythmus und Minuten im Rahmen', () async {
      final ideas = await loadRoomIdeas();
      expect(
        [
          for (final r in ideas.rooms)
            if (r.chores.isNotEmpty) r.name,
        ],
        ['Küche', 'Bad', 'Wäsche', 'Überall', 'Schlafzimmer', 'Wohnzimmer', 'Flur'],
      );
      expect({for (final r in ideas.rooms) r.name.toLowerCase()}, hasLength(ideas.rooms.length));
      for (final r in [...ideas.rooms.map((r) => r.name), 'Werkstatt']) {
        final chores = ideas.choresFor(r);
        expect(chores, isNotEmpty, reason: r);
        expect({for (final c in chores) c.title.toLowerCase()}, hasLength(chores.length), reason: r);
        for (final c in chores) {
          expect(c.title.length, lessThanOrEqualTo(40), reason: c.title);
          expect(c.every, inInclusiveRange(2, 90), reason: c.title);
          expect((c.minutes! % 5, c.minutes! <= 60), (0, true), reason: c.title);
        }
      }
      expect([for (final r in ideas.rooms) r.chores.length].where((n) => n == 1 || n > 4), isEmpty);
    });

    test('„Räume“ fehlt im Editor erst, wenn es Räume gibt und der Bereich an ist', () async {
      Future<bool> offered() async => (await loadTemplates(db: db)).any((g) => g.name == 'Räume');
      expect(await offered(), isTrue);
      await db.addRoom('Bad');
      expect(await offered(), isFalse);
      await db.savePrefs(const SettingsCompanion(householdOn: Value(false)));
      expect(await offered(), isTrue);
    });
  });

  group('Daten', () {
    test('Sache anlegen: nie fällig, „Heute“ lädt und braucht keine Benachrichtigung', () async {
      final bath = await db.addRoom('Bad');
      final sink = await db.task(await chore(bath, 'Waschbecken putzen'));
      expect((sink.repeatKind, sink.everyN, sink.minutes, sink.roomId), (RepeatKind.loose, 7, 5, bath));
      expect((sink.area, sink.timeMin, sink.calendarSync), (Area.haushalt, null, false));
      expect(sink.reminderLevel, Reminder.off);
      final now = await loadToday(db, day);
      expect((now.open.length, now.done.length, now.withReminder), (0, 0, false));
      expect(now.standing!.today, DayStatus.free);
      expect(now.chore!.entry.task.id, sink.id);
      expect((now.chore!.more, now.roomNames[bath]), (false, 'Bad'));
    });

    test('abgehakt zählt sie für den Tag, das Ziel steigt nicht', () async {
      final bath = await db.addRoom('Bad');
      final sink = await chore(bath, 'Waschbecken putzen');
      await chore(bath, 'Dusche putzen');
      await tick(sink, day);
      final now = await loadToday(db, day);
      expect([for (final t in now.done) t.task.id], [sink]);
      expect(now.chore, isNull);
      expect((now.standing!.today, now.standing!.goalToday, now.standing!.doneToday), (DayStatus.reached, 1, 1));
      await db.undo(sink, day);
      expect((await loadToday(db, day)).standing!.today, DayStatus.free);
    });

    test('Antrieb von heute, sonst von gestern; wenig lässt nur Kurzes zu', () async {
      final kitchen = await db.addRoom('Küche');
      await chore(kitchen, 'Boden wischen', minutes: 20);
      Future<bool> there() async => (await loadToday(db, day)).chore != null;
      Future<void> drive(String on, int level) => db
          .into(db.moods)
          .insertOnConflictUpdate(
            MoodsCompanion.insert(id: 'm$on', day: on, drive: Value(level), updatedAt: DateTime.now()),
          );
      expect(await there(), isTrue);
      await drive(daysBefore(day, 1), 2);
      expect(await there(), isFalse);
      await drive(day, 3);
      expect(await there(), isTrue);
      await drive(day, 1);
      expect(await there(), isFalse);
    });

    test('Aufgabe umziehen und zurück: Rhythmus bleibt, Vergangenes auch, Teilschritte gehen nicht verloren', () async {
      await db.setGoal(1, daysBefore(day, 20));
      final bath = await db.addRoom('Bad');
      final id = await plain(
        'Bad putzen',
        kind: RepeatKind.everyNDays,
        everyN: 9,
        reminder: Reminder.normal,
        time: 600,
        steps: ['Waschbecken', 'Klo'],
      );
      for (final n in [15, 14, 3]) {
        await tick(id, daysBefore(day, n));
      }
      // jeder Tag einzeln, dazu Folge und Gesamtzahl
      Future<(String, int, int)> past() async {
        final now = (await loadToday(db, day)).standing!;
        final grid = await stats(input: (await statsInput(db, day, daysBefore(day, 20)))!);
        return ('${grid.statuses}', now.streak, now.total);
      }

      final before = await past();
      expect(before.$3, 3);
      await moveInto(db, await db.task(id), bath);
      expect(await past(), before);
      final moved = await db.task(id);
      expect((moved.repeatKind, moved.everyN, moved.roomId, moved.minutes), (RepeatKind.loose, 9, bath, null));
      expect((moved.timeMin, moved.calendarSync, moved.reminderLevel), (null, false, Reminder.off));
      expect([for (final s in await db.steps(taskId: id)) s.title], ['Waschbecken', 'Klo']);
      expect([
        for (final r in await db.ruleRows()) (r.fromDay, r.repeatKind, r.everyN),
      ], unorderedEquals([(daysBefore(day, 20), RepeatKind.everyNDays, 9), (day, RepeatKind.loose, 9)]));
      final now = await loadToday(db, day);
      expect((now.open.length, now.withReminder, now.chore), (0, false, null));

      await db.saveTask(
        TasksCompanion(
          id: Value(id),
          repeatKind: const Value(RepeatKind.everyNDays),
          everyN: Value(moved.everyN),
          roomId: const Value(null),
        ),
        [for (final s in await db.steps(taskId: id)) StepDraft(s.title, id: s.id)],
      );
      final back = await db.task(id);
      expect((back.repeatKind, back.everyN, back.roomId), (RepeatKind.everyNDays, 9, null));
      expect([for (final s in await db.steps(taskId: id)) s.title], ['Waschbecken', 'Klo']);
      expect(await past(), before);
    });

    test('auch mit gesetztem Kalenderhaken kommt keine Haushaltssache in den Kalender', () async {
      final cal = FakeCalendars();
      final target = await ensureLocalCalendar(cal);
      await db.savePrefs(SettingsCompanion(calendarOn: const Value(true), targetCalendarId: Value(target)));
      await plain('Müll rausstellen', kind: RepeatKind.once, time: 600);
      final loose = await plain('Fenster putzen', kind: RepeatKind.loose, everyN: 7, time: 600);
      await tick(loose, day);
      final bath = await plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 9, time: 660);
      await syncTasks(db, cal);
      expect({for (final e in cal.stored) e.title}, {'Müll rausstellen', 'Bad putzen'});

      await moveInto(db, await db.task(bath), await db.addRoom('Bad'));
      await syncTasks(db, cal);
      expect({for (final e in cal.stored) e.title}, {'Müll rausstellen'});
    });

    test('Raum löschen und zurückholen: vorher Gelöschtes bleibt weg', () async {
      final bath = await db.addRoom('Bad');
      final kitchen = await db.addRoom('Küche');
      final gone = await chore(bath, 'Spiegel putzen');
      final sink = await chore(bath, 'Waschbecken putzen');
      final hob = await chore(kitchen, 'Herd abwischen');
      await db.deleteTask(gone);
      final inside = await db.deleteRoom(bath);
      expect(inside, [sink]);
      expect([for (final r in await db.liveRooms()) r.name], ['Küche']);
      expect([for (final t in await db.liveTasks()) t.id], [hob]);
      expect((await db.task(sink)).deletedDay, day);
      await db.restoreRoom(bath, inside);
      expect([for (final r in await db.liveRooms()) r.name], ['Bad', 'Küche']);
      expect({for (final t in await db.liveTasks()) t.id}, {sink, hob});
      final back = await db.task(sink);
      expect((back.deletedAt, back.deletedDay), (null, null));
      expect((await db.task(gone)).deletedAt, isNotNull);
    });
  });

  group('Einrichten', () {
    testWidgets('Räume, eigener Raum und eine Aufgabe zieht um: dieser Raum bekommt keine Vorlagen', (tester) async {
      final old = (await tester.runAsync(
        () => plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 7, reminder: Reminder.normal),
      ))!;
      await tester.runAsync(() => plain('Lüften'));
      await show(tester, SetupScreen(db: db), find.text('Küche'));
      expect(tester.widgetList<FilterChip>(find.byType(FilterChip)).where((c) => c.selected), isEmpty);
      expect(find.text('Diese Aufgaben hast du schon'), findsNothing);
      await tap(tester, find.text('Fertig'));
      expect(find.text('Such dir noch mindestens einen Raum aus.'), findsOneWidget);

      await tap(tester, find.widgetWithText(FilterChip, 'Küche'));
      await tap(tester, find.widgetWithText(FilterChip, 'Bad'));
      expect(find.text('Such dir noch mindestens einen Raum aus.'), findsNothing);
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      expect(find.widgetWithText(ActionChip, 'Balkon'), findsOneWidget);
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(tester.getSemantics(find.textContaining('Passende Sachen schlägt')).flagsCollection.isTextField, isFalse);
      expect(tester.getSemantics(find.byType(TextField)).label, 'Neuer Raum\nEigener Raum');
      await tester.enterText(find.byType(TextField), 'Werkstatt');
      await tap(tester, find.text('Anlegen'));
      expect(find.widgetWithText(FilterChip, 'Werkstatt'), findsOneWidget);

      // „Lüften“ ist täglich und bleibt eine normale Aufgabe
      expect(find.text('Bad putzen'), findsOneWidget);
      expect(find.text('Lüften'), findsNothing);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'So lassen')).selected, isTrue);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Bad'));
      await tap(tester, find.text('Fertig'));

      final (rooms, tasks) = (await tester.runAsync(() async => (await db.liveRooms(), await db.liveTasks())))!;
      expect([for (final r in rooms) r.name], ['Küche', 'Bad', 'Werkstatt']);
      List<String> inside(int i) => [
        for (final t in tasks)
          if (t.roomId == rooms[i].id) t.title,
      ];
      expect(inside(0), ['Geschirr spülen', 'Arbeitsfläche und Herd abwischen', 'Kühlschrank durchsehen']);
      expect(inside(1), ['Bad putzen']);
      expect(inside(2), isEmpty);
      final moved = tasks.firstWhere((t) => t.id == old);
      expect((moved.repeatKind, moved.everyN, moved.reminderLevel), (RepeatKind.loose, 7, Reminder.off));
    });

    testWidgets('„Fertig“ nimmt den getippten Raum mit, auch wenn sonst keiner gewählt ist', (tester) async {
      Future<List<String>> rooms() async => [for (final r in (await tester.runAsync(db.liveRooms))!) r.name];
      await show(tester, SetupScreen(db: db), find.text('Küche'));
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      await tester.enterText(find.byType(TextField), ' Werkstatt ');
      await tap(tester, find.text('Fertig'));
      expect(await rooms(), ['Werkstatt']);

      await show(tester, SetupScreen(db: db), find.text('Küche'));
      await tap(tester, find.widgetWithText(FilterChip, 'Bad'));
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      await tester.enterText(find.byType(TextField), 'keller');
      await tap(tester, find.text('Fertig'));
      expect(await rooms(), ['Werkstatt', 'Bad', 'keller']);
    });

    testWidgets('Zurück fragt auch nach, wenn nur ein Name getippt ist, und immer nur einmal', (tester) async {
      await push(tester, SetupScreen(db: db), find.text('Küche'));
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      await tester.enterText(find.byType(TextField), 'Werkstatt');
      await askedOnce(tester);
      await tap(tester, find.text('Bad'));
      await askedOnce(tester);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Werkstatt');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Verwerfen'));
      expect(find.byType(SetupScreen), findsNothing);
    });

    testWidgets('sagt beim Umziehen, was alles wegfällt', (tester) async {
      await tester.runAsync(() => plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 7, time: 600));
      await show(tester, SetupScreen(db: db), find.text('Küche'));
      await tap(tester, find.text('Bad'));
      expect(
        find.text('In einem Raum haben sie keine Uhrzeit, keinen Kalendertermin und erinnern nicht mehr.'),
        findsOneWidget,
      );
    });

    testWidgets('Zurück fragt nach und speichert nichts', (tester) async {
      await show(
        tester,
        Builder(
          builder: (context) => TextButton(onPressed: () => openSetup(context, db), child: const Text('auf')),
        ),
        find.text('auf'),
      );
      await tap(tester, find.text('auf'));
      await until(tester, () => seen(find.text('Küche')));
      await tap(tester, find.text('Küche'));
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Verwerfen'));
      expect(find.byType(SetupScreen), findsNothing);
      expect((await tester.runAsync(db.liveRooms))!, isEmpty);
    });

    testWidgets('Bereiche: Einschalten ohne Räume führt zum Einrichten, mit Räumen nicht', (tester) async {
      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(householdOn: Value(false))));
      await show(tester, AreasScreen(db: db, boegen: () async => const []), find.byType(AreaRow));
      await tester.scrollUntilVisible(find.text(householdHeading), 300, scrollable: find.byType(Scrollable).first);
      await tap(tester, find.text(householdHeading));
      await until(tester, () => seen(find.byType(SetupScreen)));
      expect((await tester.runAsync(db.prefs))!.householdOn, isTrue);
      await tester.pageBack();
      await settle(tester);
      await tester.runAsync(() => db.addRoom('Bad'));
      await tap(tester, find.text(householdHeading));
      await tap(tester, find.text(householdHeading));
      expect(find.byType(SetupScreen), findsNothing);
    });
  });

  group('Bildschirm', () {
    testWidgets('leer führt er zum Einrichten', (tester) async {
      await show(tester, HouseholdScreen(db: db), find.text('Räume auswählen'));
      expect(find.text('Noch keine Räume'), findsOneWidget);
      await tap(tester, find.text('Räume auswählen'));
      await until(tester, () => seen(find.byType(SetupScreen)));
    });

    testWidgets('Metazeilen, Abhaken auch vor der Zeit, Rückgängig', (tester) async {
      final (sink, shower) = (await tester.runAsync(() async {
        final bath = await db.addRoom('Bad');
        final sink = await chore(bath, 'Waschbecken putzen');
        final shower = await chore(bath, 'Dusche putzen', minutes: null);
        await chore(bath, 'Spiegel putzen', minutes: null);
        await tick(sink, daysBefore(day, 3));
        await tick(shower, daysBefore(day, 14));
        return (sink, shower);
      }))!;
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      String meta(String title) => tester.widget<TrackRow>(find.widgetWithText(TrackRow, title)).meta;
      expect(find.text('1 Raum'), findsOneWidget);
      expect(meta('Waschbecken putzen'), 'zuletzt vor 3 Tagen · 5\u00a0min');
      expect(meta('Dusche putzen'), 'schon länger her');
      expect(meta('Spiegel putzen'), '');

      final semantics = tester.ensureSemantics();
      await tap(tester, find.bySemanticsLabel('Waschbecken putzen abhaken'));
      await until(tester, () => meta('Waschbecken putzen') == 'heute erledigt · 5\u00a0min');
      expect(find.text('Erledigt: Waschbecken putzen'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => meta('Waschbecken putzen') == 'zuletzt vor 3 Tagen · 5\u00a0min');
      expect(find.bySemanticsLabel('Bad, umbenennen oder löschen'), findsOneWidget);
      semantics.dispose();
      expect({sink, shower}, hasLength(2));
    });

    testWidgets('wann zuletzt: bis der Rhythmus um ist ohne Vorwurf, ein Haken auf morgen zählt nicht', (tester) async {
      await tester.runAsync(() async {
        final room = await db.addRoom('Flur');
        for (final (title, every, ago) in [
          ('Fenster', 90, 15),
          ('Gardinen', 90, 59),
          ('Heizung', 90, 60),
          ('Schrank', 90, 89),
          ('Keller', 90, 90),
          ('Boden', 14, 14),
          ('Türen', 30, 13),
        ]) {
          await tick(await chore(room, title, every: every, minutes: null), daysBefore(day, ago));
        }
        final shoes = await chore(room, 'Schuhe', minutes: null);
        await tick(shoes, daysBefore(day, 3));
        await tick(shoes, nextDay(day));
        await tick(await chore(room, 'Jacken', minutes: null), nextDay(day));
      });
      await show(tester, HouseholdScreen(db: db), find.text('Flur'));
      expect(
        {for (final r in tester.widgetList<TrackRow>(find.byType(TrackRow))) r.title: r.meta},
        {
          'Fenster': 'zuletzt vor 2 Wochen',
          'Gardinen': 'zuletzt vor 8 Wochen',
          'Heizung': 'zuletzt vor 2 Monaten',
          'Schrank': 'zuletzt vor 2 Monaten',
          'Keller': 'schon länger her',
          'Boden': 'schon länger her',
          'Türen': 'zuletzt vor 13 Tagen',
          'Schuhe': 'zuletzt vor 3 Tagen',
          'Jacken': '',
        },
      );
    });

    testWidgets('über die Tagesgrenze offen: ein Tipp lässt den Haken von gestern stehen', (tester) async {
      // an der Westseite der Datumsgrenze ist es immer mindestens einen Tag später
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(timeZone: Value('Pacific/Pago_Pago')));
        await tick(await chore(await db.addRoom('Bad'), 'Waschbecken putzen'), await db.today());
      });
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      bool struck() => tester.widget<TrackRow>(find.byType(TrackRow)).struck;
      expect(struck(), isTrue);
      // am Änderungsstrom vorbei, wie wenn nur die Uhr weiterläuft
      await tester.runAsync(() => db.customStatement("UPDATE settings SET time_zone = 'Pacific/Kiritimati'"));
      await tap(tester, find.byType(CheckRing));
      await until(tester, () => !struck());
      expect(await tester.runAsync(db.liveCompletions), hasLength(1));
    });

    testWidgets('Doppeltipp auf den Haken nimmt ihn nicht gleich zurück, etwas später schon', (tester) async {
      await tester.runAsync(() async => chore(await db.addRoom('Bad'), 'Waschbecken putzen'));
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      bool struck() => tester.widget<TrackRow>(find.byType(TrackRow)).struck;
      await tap(tester, find.byType(CheckRing));
      await until(tester, struck);
      await tap(tester, find.byType(CheckRing));
      expect(await tester.runAsync(db.liveCompletions), hasLength(1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1000)));
      await tap(tester, find.byType(CheckRing));
      await until(tester, () => !struck());
    });

    testWidgets('Zurück mit getipptem Namen fragt nach, auch bei zwei Feldern nur einmal', (tester) async {
      await tester.runAsync(() => db.addRoom('Bad'));
      await push(tester, HouseholdScreen(db: db), find.text('Bad'));
      await tap(tester, find.widgetWithText(ActionChip, 'Sache'));
      await tester.enterText(find.byType(TextField), 'Wanne schrubben');
      await askedOnce(tester);
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      await tester.enterText(find.byType(TextField).last, 'Werkstatt');
      await askedOnce(tester);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Verwerfen'));
      expect(find.byType(HouseholdScreen), findsNothing);
      expect(find.text('drunter'), findsOneWidget);
    });

    testWidgets('Getipptes übersteht das Scrollen', (tester) async {
      await tester.runAsync(() async {
        for (final name in ['Bad', 'Küche', 'Flur', 'Keller', 'Balkon', 'Büro', 'Garage', 'Garten']) {
          await db.addRoom(name);
        }
      });
      await push(tester, HouseholdScreen(db: db), find.text('Bad'));
      tester.view.physicalSize = const Size(1080, 1500);
      await tester.pumpAndSettle();
      await tap(tester, find.widgetWithText(ActionChip, 'Sache').first);
      await tester.enterText(find.byType(TextField), 'Wanne schrubben');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      final page = find.byType(CustomScrollView);
      await tester.fling(page, const Offset(0, -3000), 3000);
      await tester.pumpAndSettle();
      expect(find.text('Bad'), findsNothing);
      await tester.fling(page, const Offset(0, 3000), 3000);
      await tester.pumpAndSettle();
      expect(find.text('Wanne schrubben'), findsOneWidget);
    });

    testWidgets('eigene Sache mit Dauer kommt auch bei wenig Antrieb, der Vorschlag behält seine eigene', (
      tester,
    ) async {
      await tester.runAsync(() => db.addRoom('Bad'));
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      await tap(tester, find.widgetWithText(ActionChip, 'Sache'));
      expect(find.text('Dauer'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Bank abwischen');
      await tester.pump();
      expect(find.text(shortOnly), findsOneWidget);
      expect(tester.getSemantics(find.text(shortOnly)).flagsCollection.isTextField, isFalse);
      await tap(tester, find.byTooltip('Länger'));
      await tap(tester, find.widgetWithText(ActionChip, 'Dusche putzen'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Dusche putzen')));
      await tap(tester, find.text('Anlegen'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Bank abwischen')));
      final made = {for (final t in (await tester.runAsync(db.liveTasks))!) t.title: t.minutes};
      expect(made, {'Dusche putzen': 10, 'Bank abwischen': 5});

      // die Dauer gehörte zur letzten Sache
      await tap(tester, find.widgetWithText(ActionChip, 'Sache'));
      await tester.enterText(find.byType(TextField), 'Fugen');
      await tester.pump();
      expect(tester.widget<ClearableStepper>(find.byType(ClearableStepper)).count, isNull);
    });

    testWidgets('Umbenennen auf einen vorhandenen Raum geht nicht, andere Schreibweise schon', (tester) async {
      await tester.runAsync(() async {
        await db.addRoom('Bad');
        await db.addRoom('Küche');
      });
      Future<List<String>> names() async => [for (final r in (await tester.runAsync(db.liveRooms))!) r.name];
      Future<void> rename(String from, String to) async {
        await tap(tester, find.text(from));
        await tester.enterText(find.byType(TextField), to);
        await tap(tester, find.text('Speichern'));
        await tester.pumpAndSettle();
      }

      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      await rename('Küche', 'bad');
      expect(find.text('Bad gibt es schon.'), findsOneWidget);
      expect(await names(), ['Bad', 'Küche']);
      await rename('Bad', 'BAD');
      expect(await names(), ['BAD', 'Küche']);
    });

    testWidgets('Sache per Vorschlag und mit eigenem Namen', (tester) async {
      await tester.runAsync(() => db.addRoom('Bad'));
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      await tap(tester, find.widgetWithText(ActionChip, 'Sache'));
      await tap(tester, find.widgetWithText(ActionChip, 'Dusche putzen'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Dusche putzen')));
      await tester.enterText(find.byType(TextField), 'Wanne schrubben');
      await tap(tester, find.text('Anlegen'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Wanne schrubben')));
      final made = {for (final t in (await tester.runAsync(db.liveTasks))!) t.title: (t.everyN, t.minutes)};
      expect(made, {'Dusche putzen': (14, 10), 'Wanne schrubben': (7, null)});
    });

    testWidgets('Raum dazu, umbenennen, löschen und zurück', (tester) async {
      await tester.runAsync(() => db.addRoom('Bad'));
      await show(tester, HouseholdScreen(db: db), find.text('Bad'));
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      expect(find.widgetWithText(ActionChip, 'Bad'), findsNothing);
      await tap(tester, find.widgetWithText(ActionChip, 'Küche'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Geschirr spülen')));
      await tester.enterText(find.byType(TextField), 'bad');
      await tap(tester, find.text('Anlegen'));
      expect(find.text('Bad gibt es schon.'), findsOneWidget);

      await tap(tester, find.text('Bad'));
      await tester.enterText(find.byType(TextField).last, 'Gästebad');
      await tap(tester, find.text('Speichern'));
      await until(tester, () => seen(find.text('Gästebad')));

      await tap(tester, find.byIcon(Icons.edit_rounded).last);
      await tap(tester, find.text('Raum löschen'));
      await until(tester, () => seen(find.text('Gelöscht: Küche mit 3 Sachen')));
      expect(find.widgetWithText(TrackRow, 'Geschirr spülen'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(find.widgetWithText(TrackRow, 'Geschirr spülen')));
    });

    testWidgets('„Aufgaben“ hat die Zeile, die Sachen stehen dort nicht; aus fehlt beides', (tester) async {
      await tester.runAsync(() async {
        await chore(await db.addRoom('Bad'), 'Dusche putzen');
        await plain('Lüften');
      });
      Widget all() => AllTasksScreen(key: UniqueKey(), db: db, live: ValueNotifier(null), selected: true);
      await show(tester, all(), find.text('Lüften'));
      expect(find.text('1 Aufgabe'), findsOneWidget);
      expect(find.text('Dusche putzen'), findsNothing);
      await tap(tester, find.widgetWithText(TrackRow, 'Haushalt'));
      await until(tester, () => seen(find.text('Dusche putzen')));

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(householdOn: Value(false))));
      await show(tester, all(), find.text('Lüften'));
      expect(find.widgetWithText(TrackRow, 'Haushalt'), findsNothing);
      expect(find.text('Dusche putzen'), findsNothing);
    });

    testWidgets('eine Hausaufgabe im Raum bleibt unter „Aufgaben“ bei den Hausaufgaben', (tester) async {
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(homeworkOn: Value(true)));
        final room = await db.addRoom('Bad');
        final id = await chore(room, 'Dusche putzen');
        await db.saveTask(TasksCompanion(id: Value(id), homework: const Value(true)), const []);
        await chore(room, 'Spiegel putzen');
        await plain('Lüften');
      });
      Widget all() => AllTasksScreen(key: UniqueKey(), db: db, live: ValueNotifier(null), selected: true);
      await show(tester, all(), find.text('Lüften'));
      expect(find.text('2 Aufgaben'), findsOneWidget);
      expect(find.text('Haushalt · bei Gelegenheit, etwa alle 7 Tage'), findsOneWidget);
      expect(find.text('Spiegel putzen'), findsNothing);
      final heads = [
        for (final t in ['Lüften', homeworkHeading, 'Dusche putzen']) tester.getTopLeft(find.text(t)).dy,
      ];
      expect(heads, orderedEquals([...heads]..sort()));

      await tester.runAsync(() => db.savePrefs(const SettingsCompanion(homeworkOn: Value(false))));
      await show(tester, all(), find.text('Lüften'));
      expect(find.text('Dusche putzen'), findsNothing);
    });

    testWidgets('200 % Schrift läuft nirgends über', (tester) async {
      await tester.runAsync(() async {
        await plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 7);
      });
      await show(tester, SetupScreen(db: db), find.text('Küche'), scale: 2);
      await tap(tester, find.text('Schlafzimmer'));
      await tap(tester, find.widgetWithText(ActionChip, 'Raum'));
      expect(tester.takeException(), isNull);
      final task = (await tester.runAsync(() async {
        final room = await db.addRoom('Hauswirtschaftsraum im Keller');
        return db.task(await chore(room, 'Eine Maschine waschen und aufhängen', every: 14, minutes: 15));
      }))!;
      await show(tester, HouseholdScreen(db: db), find.text('Hauswirtschaftsraum im Keller'), scale: 2);
      await tap(tester, find.widgetWithText(ActionChip, 'Sache'));
      await tester.enterText(find.byType(TextField), 'Waschmaschinenfach auswischen');
      await tester.pumpAndSettle();
      expect(find.text('Dauer'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final prefs = (await tester.runAsync(db.prefs))!;
      await show(tester, EditorScreen(db: db, prefs: prefs, task: task), find.text('Dauer'), scale: 2);
      await until(tester, () => seen(find.text('Kein Raum')));
      expect(tester.takeException(), isNull);
    });
  });

  group('Editor', () {
    Future<void> edit(WidgetTester tester, String id, Finder ready) async {
      final page = (await tester.runAsync(
        () async => EditorScreen(
          db: db,
          prefs: await db.prefs(),
          task: await db.task(id),
          steps: await db.steps(taskId: id),
        ),
      ))!;
      await show(tester, const Scaffold(body: Text('drunter')), find.text('drunter'));
      tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<Edited>(builder: (_) => page));
      await until(tester, () => seen(ready));
    }

    testWidgets('in einen Raum: Uhrzeit und Erinnerung weg, Rhythmus bleibt, danach zurück', (tester) async {
      final (id, bath) = (await tester.runAsync(() async {
        final bath = await db.addRoom('Bad');
        final id = await plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 9, reminder: Reminder.normal);
        return (id, bath);
      }))!;
      await edit(tester, id, find.text('Kein Raum'));
      expect(find.text('Uhrzeit'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Bad'));
      for (final gone in ['Uhrzeit', 'Erinnerung', 'Teilschritte', 'Täglich']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      expect(find.byType(CountStepper), findsNWidgets(2));
      await tap(tester, find.byTooltip('Länger'));
      await tap(tester, find.byTooltip('Länger'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Erinnert ab jetzt nicht mehr.'), findsOneWidget);
      final moved = (await tester.runAsync(() => db.task(id)))!;
      expect((moved.roomId, moved.repeatKind, moved.everyN, moved.minutes), (bath, RepeatKind.loose, 9, 10));
      expect(moved.reminderLevel, Reminder.off);

      await edit(tester, id, find.text('Kein Raum'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Kein Raum'));
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Alle … Tage')).selected, isTrue);
      await tap(tester, find.text('Speichern'));
      final back = (await tester.runAsync(() => db.task(id)))!;
      expect((back.roomId, back.repeatKind, back.everyN, back.minutes), (null, RepeatKind.everyNDays, 9, null));
      expect((back.reminderLevel, back.timeMin), (Reminder.off, null));
      final now = (await tester.runAsync(() => loadToday(db, day)))!;
      expect([for (final t in now.open) t.task.id], [id]);
    });

    testWidgets('unter „Dauer“ steht, was bei wenig Antrieb gilt', (tester) async {
      final id = (await tester.runAsync(() async => chore(await db.addRoom('Bad'), 'Dusche putzen')))!;
      await edit(tester, id, find.text('Kein Raum'));
      expect(find.text(shortOnly), findsOneWidget);
      expect(tester.getTopLeft(find.text(shortOnly)).dy, greaterThan(tester.getTopLeft(find.text('Dauer')).dy));
    });

    testWidgets('„Speichern“ nimmt den getippten Teilschritt mit', (tester) async {
      final id = (await tester.runAsync(() => plain('Schlafzimmer', steps: ['Lüften'])))!;
      await edit(tester, id, find.text('Teilschritte'));
      await tester.enterText(find.widgetWithText(TextField, 'Kleiner Schritt'), ' Bett machen ');
      await tap(tester, find.text('Speichern'));
      final steps = (await tester.runAsync(() => db.steps(taskId: id)))!;
      expect([for (final s in steps) s.title], ['Lüften', 'Bett machen']);
    });

    testWidgets('anderer Bereich holt sie aus dem Raum, Teilschritte bleiben im Raum sichtbar', (tester) async {
      final id = (await tester.runAsync(() async {
        final id = await plain('Bad putzen', kind: RepeatKind.everyNDays, everyN: 9, steps: ['Klo']);
        await moveInto(db, await db.task(id), await db.addRoom('Bad'));
        return id;
      }))!;
      await edit(tester, id, find.text('Kein Raum'));
      expect(find.text('Klo'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Sonstiges'));
      expect(find.text('Kein Raum'), findsNothing);
      await tap(tester, find.text('Speichern'));
      final out = (await tester.runAsync(() => db.task(id)))!;
      expect((out.roomId, out.repeatKind, out.everyN, out.area), (null, RepeatKind.everyNDays, 9, Area.sonstiges));
    });

    testWidgets('Bereich aus: Rhythmus nur lesbar, Speichern lässt ihn stehen', (tester) async {
      final (id, bath) = (await tester.runAsync(() async {
        final bath = await db.addRoom('Bad');
        final id = await chore(bath, 'Dusche putzen', every: 14, minutes: 10);
        await db.savePrefs(const SettingsCompanion(householdOn: Value(false)));
        return (id, bath);
      }))!;
      await edit(tester, id, find.text('bei Gelegenheit, etwa alle 14 Tage'));
      expect(find.text('Raum'), findsNothing);
      expect(find.byType(CountStepper), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Dusche schrubben');
      await tap(tester, find.text('Speichern'));
      final kept = (await tester.runAsync(() => db.task(id)))!;
      expect((kept.title, kept.roomId, kept.repeatKind), ('Dusche schrubben', bath, RepeatKind.loose));
      expect((kept.everyN, kept.minutes), (14, 10));
    });
  });

  group('Heute', () {
    Future<List<String>> bath(WidgetTester tester, List<String> titles) async => (await tester.runAsync(() async {
      final room = await db.addRoom('Bad');
      return [for (final t in titles) await chore(room, t)];
    }))!;

    Finder offer() => find.byKey(const ValueKey('chore'));
    String offered(WidgetTester tester) =>
        tester.widget<TrackRow>(find.descendant(of: offer(), matching: find.byType(TrackRow))).title;

    testWidgets('eine Zeile unter den offenen, nicht im Mini-Player und nicht mitgezählt; Abhaken räumt sie weg', (
      tester,
    ) async {
      await tester.runAsync(() => plain('Lüften'));
      await bath(tester, ['Waschbecken putzen', 'Dusche putzen']);
      final notifier = await today(tester);
      expect(offer(), findsOneWidget);
      final title = offered(tester);
      expect(find.descendant(of: offer(), matching: find.text('Bad · 5\u00a0min')), findsOneWidget);
      expect(find.textContaining('1 offen'), findsOneWidget);
      expect(tester.widget<MiniPlayer>(find.byType(MiniPlayer)).next!.task.title, 'Lüften');
      expect(tester.getTopLeft(offer()).dy, greaterThan(tester.getTopLeft(find.widgetWithText(TrackRow, 'Lüften')).dy));
      await tap(tester, find.descendant(of: offer(), matching: find.byType(CheckRing)));
      await until(tester, () => !seen(offer()));
      expect(tester.widget<TrackRow>(find.widgetWithText(TrackRow, title)).struck, isTrue);
      expect(find.textContaining('geschafft'), findsWidgets);
      expect(notifier.asked, 0);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(offer()));
    });

    for (final (name, chores) in [('Haushaltssache', true), ('letzte offene Aufgabe', false)]) {
      testWidgets('Doppeltipp auf den Haken: $name bleibt erledigt, Zurücknehmen geht etwas später', (tester) async {
        await tester.runAsync(() => plain('Lüften'));
        if (chores) await bath(tester, ['Waschbecken putzen']);
        final title = chores ? 'Waschbecken putzen' : 'Lüften';
        await today(tester);
        bool struck() => tester.widget<TrackRow>(find.widgetWithText(TrackRow, title)).struck;
        Rect ring() =>
            tester.getRect(find.descendant(of: find.widgetWithText(TrackRow, title), matching: find.byType(CheckRing)));
        final finger = ring().center;
        await tester.tapAt(finger);
        await until(tester, struck);
        expect(ring().contains(finger), isTrue, reason: 'sonst prüft der zweite Tipp nichts');
        await tester.tapAt(finger);
        await settle(tester);
        await settle(tester);
        expect(struck(), isTrue);
        expect(find.text('Erledigt: $title'), findsOneWidget);

        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1000)));
        await tester.tapAt(finger);
        await until(tester, () => !struck());
        // auch andersherum, sonst steht der Haken gleich wieder da
        await tester.tapAt(ring().center);
        await settle(tester);
        await settle(tester);
        expect(struck(), isFalse);
      });
    }

    test('Sperre am Haken: derselbe eine Sekunde, andere nur mit `across`', () {
      var now = Duration.zero;
      final pause = TapPause(across: const Duration(milliseconds: 350), elapsed: () => now);
      final alone = TapPause(elapsed: () => now);
      expect((pause.blocks('a'), alone.blocks('a')), (false, false));
      now = const Duration(milliseconds: 349);
      expect((pause.blocks('b'), alone.blocks('b')), (true, false));
      now = const Duration(milliseconds: 350);
      expect(pause.blocks('b'), isFalse);
      now = const Duration(milliseconds: 999);
      expect((pause.blocks('a'), alone.blocks('a')), (true, true));
      now = const Duration(seconds: 1);
      expect((pause.blocks('a'), alone.blocks('a')), (false, false));
    });

    testWidgets('Doppeltipp auf den Haken nimmt die nachrückende Aufgabe nicht mit', (tester) async {
      await tester.runAsync(() => plain('Lüften'));
      await tester.runAsync(() => plain('Duschen'));
      // mit zweien verschwände „Nur eine Sache“ und unter dem Finger läge keine Aufgabe mehr
      await tester.runAsync(() => plain('Post'));
      await today(tester);
      bool struck(String title) => tester.widget<TrackRow>(find.widgetWithText(TrackRow, title)).struck;
      final titles = [for (final row in tester.widgetList<TrackRow>(find.byType(TrackRow))) row.title];
      final finger = tester.getCenter(find.byType(CheckRing).first);
      final since = Stopwatch()..start();
      await tester.tapAt(finger);
      await until(tester, () => struck(titles.first));
      await tester.tapAt(finger);
      // auf einem ausgelasteten Rechner ist die Sperre hier schon vorbei
      final quick = since.elapsedMilliseconds < 300;
      await settle(tester);
      if (quick) expect(struck(titles[1]), isFalse);
      expect(struck(titles.first), isTrue);
    });

    testWidgets('„Rückgängig“ in der Snackbar geht sofort nach dem Abhaken', (tester) async {
      await tester.runAsync(() => plain('Lüften'));
      await today(tester);
      bool struck() => tester.widget<TrackRow>(find.widgetWithText(TrackRow, 'Lüften')).struck;
      await tap(tester, find.byType(CheckRing));
      await until(tester, struck);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => !struck());
    });

    testWidgets('Doppeltipp auf „Andere Sache“ überspringt keine ungesehene', (tester) async {
      await bath(tester, ['Waschbecken putzen', 'Dusche putzen', 'Spiegel putzen', 'Boden wischen']);
      await today(tester);
      Future<void> tapUntilNew() async {
        final before = offered(tester);
        await tester.tap(find.text('Andere Sache'));
        for (var i = 0; i < 100 && offered(tester) == before; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(offered(tester), isNot(before));
      }

      await tapUntilNew();
      final second = offered(tester);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.text('Andere Sache'));
      await settle(tester);
      expect(offered(tester), second);
      await tester.pump(const Duration(milliseconds: 400));
      await tapUntilNew();
    });

    testWidgets('Andere Sache bis zur letzten, dann fehlt der Knopf; Heute nicht mit Rückgängig', (tester) async {
      await bath(tester, ['Waschbecken putzen', 'Dusche putzen']);
      await today(tester);
      expect(find.text('Heute steht nichts an.'), findsOneWidget);
      final first = offered(tester);
      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel('Andere Sache statt $first'), findsOneWidget);
      expect(find.bySemanticsLabel('$first heute nicht'), findsOneWidget);
      semantics.dispose();
      await tap(tester, find.text('Andere Sache'));
      await until(tester, () => offered(tester) != first);
      expect(find.text('Andere Sache'), findsNothing);
      await tap(tester, find.text('Heute nicht'));
      await until(tester, () => !seen(offer()));
      expect(find.text('Heute steht nichts an.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => seen(offer()));
    });

    testWidgets('nach „Heute geht nichts“, bei ausgeschaltetem Bereich und ohne Räume fehlt sie', (tester) async {
      await today(tester);
      expect(offer(), findsNothing);
      await bath(tester, ['Waschbecken putzen']);
      await until(tester, () => seen(offer()));
      await tester.runAsync(() => tokenActions(db, day).quietToday());
      await until(tester, () => !seen(offer()));
      expect(find.text('Heute steht nichts an.'), findsOneWidget);
    });

    testWidgets('Bereich aus: keine Zeile, eine heute abgehakte bleibt bei den erledigten', (tester) async {
      final [sink, _] = await bath(tester, ['Waschbecken putzen', 'Dusche putzen']);
      await tester.runAsync(() async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(false)));
        await tick(sink, day);
      });
      await today(tester);
      expect(offer(), findsNothing);
      expect(tester.widget<TrackRow>(find.widgetWithText(TrackRow, 'Waschbecken putzen')).meta, 'Bad · 5\u00a0min');
    });

    testWidgets('neben einem Vorschlag oben steht sie weiter in der Liste', (tester) async {
      await bath(tester, ['Waschbecken putzen']);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(sleepOn: Value(true), sleepDiaryOn: Value(true))),
      );
      await today(tester);
      await until(tester, () => seen(find.text('Nein danke')));
      expect(offer(), findsOneWidget);
    });

    testWidgets('Tipp öffnet den Editor, „Alle Räume“ den Bildschirm; Speichern meldet nichts', (tester) async {
      await bath(tester, ['Waschbecken putzen']);
      await today(tester);
      await tap(tester, find.descendant(of: offer(), matching: find.text('Waschbecken putzen')));
      await until(tester, () => seen(find.byType(EditorScreen)));
      await tap(tester, find.text('Speichern'));
      expect(find.byType(EditorScreen), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      await tap(tester, find.text('Alle Räume'));
      await until(tester, () => seen(find.byType(HouseholdScreen)));
    });

    testWidgets('200 % Schrift: Knöpfe untereinander, je 48 hoch, fluchten mit dem Titel', (tester) async {
      await bath(tester, ['Eine Maschine waschen und aufhängen', 'Dusche putzen']);
      await today(tester, scale: 2);
      expect(tester.takeException(), isNull);
      final buttons = [
        for (final label in ['Andere Sache', 'Alle Räume', 'Heute nicht'])
          tester.getRect(find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is TextButton))),
      ];
      for (final (i, r) in buttons.indexed) {
        expect(r.height, greaterThanOrEqualTo(48));
        expect(r.left, 74);
        if (i > 0) expect(r.top, greaterThanOrEqualTo(buttons[i - 1].bottom));
      }
    });
  });
}
