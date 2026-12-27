import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/tasks/all_tasks_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/track.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart' show DayStatus;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    rootBundle.clear();
    today = await db.today();
  });
  tearDown(() => db.close());

  String later(int days) => daysBefore(today, -days);

  Future<String> task(RepeatKind kind, {int everyN = 0, int perWeek = 0, String? start}) => db.saveTask(
    TasksCompanion(
      title: const Value('Keller aufräumen'),
      repeatKind: Value(kind),
      everyN: Value(everyN),
      perWeek: Value(perWeek),
      startDay: Value(start ?? today),
      timeMin: const Value(10 * 60),
      reminderLevel: const Value(Reminder.normal),
      calendarSync: const Value(true),
    ),
    [],
  );

  Future<List<(String, String?)>> rows() async => [
    for (final r in await (db.select(db.taskAways)..where((a) => a.deletedAt.isNull())).get()) (r.fromDay, r.toDay),
  ];

  // eine Zeile, wie sie nach einer Reise oder von früher dastehen kann
  Future<void> away(String id, String task, String from, String? to) => db
      .into(db.taskAways)
      .insert(
        TaskAwaysCompanion.insert(id: id, taskId: task, fromDay: from, toDay: Value(to), updatedAt: DateTime.now()),
      );

  group('Verschieben', () {
    test('legt eine Zeile an, noch einmal verschieben ändert nur ihr Ende', () async {
      final id = await task(RepeatKind.once);
      final undoNew = await db.shiftTask(id, later(2));
      expect(await rows(), [(today, later(2))]);
      final undoMove = await db.shiftTask(id, later(4));
      expect(await rows(), [(today, later(4))]);
      await undoMove();
      expect(await rows(), [(today, later(2))]);
      await undoNew();
      expect(await rows(), isEmpty);
      expect(await db.aways(), isEmpty);
    });

    test('weglegen, zurückholen und beides wieder zurücknehmen', () async {
      final id = await task(RepeatKind.once);
      final undoAway = await db.shiftTask(id, null);
      expect(await rows(), [(today, null)]);
      final undoBack = await db.fetchBack(id);
      expect(await rows(), [(today, today)]);
      await undoBack!();
      expect(await rows(), [(today, null)]);
      await undoAway();
      expect(await rows(), isEmpty);
      expect(await db.fetchBack(id), isNull);
    });

    test('nach einer Reise nach Westen: beide Zeilen ändern sich, Rückgängig stellt beide wieder her', () async {
      final id = await task(RepeatKind.once);
      await away('a', id, later(1), later(3));
      await away('b', id, later(2), null);
      final undo = await db.shiftTask(id, later(5));
      expect(await rows(), [(today, later(5)), (today, today)]);
      await undo();
      expect(await rows(), [(later(1), later(3)), (later(2), null)]);
      final undoBack = await db.fetchBack(id);
      expect(await rows(), [(today, today), (today, today)]);
      await undoBack!();
      expect(await rows(), [(later(1), later(3)), (later(2), null)]);
    });

    test('abgelaufene und fremde Zeilen bleiben, wie sie sind', () async {
      final id = await task(RepeatKind.once);
      final other = await task(RepeatKind.once);
      await away('0-alt', id, daysBefore(today, 5), daysBefore(today, 2));
      await away('fremd', other, daysBefore(today, 1), null);
      final undo = await db.shiftTask(id, later(1));
      expect(await rows(), [
        (daysBefore(today, 5), daysBefore(today, 2)),
        (daysBefore(today, 1), null),
        (today, later(1)),
      ]);
      expect((await db.aways())[id], [
        Away(fromDay: daysBefore(today, 5), toDay: daysBefore(today, 2)),
        Away(fromDay: today, toDay: later(1)),
      ]);
      await undo();
      expect((await rows()).last, (daysBefore(today, 1), null));
    });

    test('eine andere Wiederholung holt zurück, ein anderer Titel nicht', () async {
      final id = await task(RepeatKind.once);
      await db.shiftTask(id, null);
      await db.saveTask(TasksCompanion(id: Value(id), title: const Value('Keller')), []);
      expect(await rows(), [(today, null)]);
      await db.saveTask(TasksCompanion(id: Value(id), repeatKind: const Value(RepeatKind.daily)), []);
      expect(await rows(), [(today, today)]);
      expect((await loadToday(db, today)).openIds, [id]);
    });

    test('ein überholtes Rückgängig ändert nichts mehr', () async {
      final id = await task(RepeatKind.once);
      final undoAway = await db.shiftTask(id, null);
      final undoMove = await db.shiftTask(id, later(2));
      await db.saveTask(TasksCompanion(id: Value(id), repeatKind: const Value(RepeatKind.daily)), []);
      await undoMove();
      await undoAway();
      expect(await rows(), [(today, today)]);
      expect((await loadToday(db, today)).openIds, [id]);
    });

    test('zurückgeholt, dann eine andere Wiederholung: das alte Rückgängig legt sie nicht wieder weg', () async {
      final id = await task(RepeatKind.once);
      await db.shiftTask(id, null);
      final undoBack = await db.fetchBack(id);
      await db.saveTask(TasksCompanion(id: Value(id), repeatKind: const Value(RepeatKind.daily)), []);
      await undoBack!();
      expect(await rows(), [(today, today)]);
      expect((await loadToday(db, today)).openIds, [id]);
    });

    test('ist eine von zwei Zeilen überholt, bleiben beide', () async {
      final id = await task(RepeatKind.once);
      await away('a', id, later(1), later(3));
      await away('b', id, later(2), null);
      final undo = await db.shiftTask(id, later(5));
      await db.shiftTask(id, later(6));
      await undo();
      expect(await rows(), [(today, later(6)), (today, today)]);
    });

    test('stößt das Neuplanen an', () async {
      final id = await task(RepeatKind.once);
      final heard = expectLater(db.changes, emits(anything));
      await db.shiftTask(id, null);
      await heard;
    });
  });

  group('Heute, Ziel, Erinnerung und Kalender sind sich einig', () {
    late FakeNotifier notifier;
    late FakeCalendars cal;
    late Replanner replanner;

    setUp(() async {
      notifier = FakeNotifier();
      cal = FakeCalendars()
        ..cals.add(const Cal(id: 'g', name: 'Kalender', account: 'a@example.com', writable: true, local: false));
      replanner = Replanner(db, notifier, cal, now: () => dayStart(today, 240).add(const Duration(hours: 1)));
      await db.setGoal(1, today);
      await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), targetCalendarId: Value('g')));
    });
    tearDown(() => replanner.dispose());

    // die Tage der nächsten Woche, an denen die Aufgabe offen ist, von allen vier Stellen
    Future<void> agree(String id, List<int> open, {required String reason}) async {
      final list = <int>[], goal = <int>[];
      for (var n = 0; n < 7; n++) {
        final seen = await loadToday(db, later(n));
        if (seen.openIds.contains(id)) list.add(n);
        if (seen.standing!.today == DayStatus.open) goal.add(n);
      }
      await replanner.replan();
      final week = [for (var n = 0; n < 7; n++) later(n)];
      final pinged = {
        for (final ping in notifier.scheduled)
          if (ping.taskIds.contains(id)) appDayOf(DateTime.fromMillisecondsSinceEpoch(ping.atMs), 240),
      };
      final entered = {for (final e in cal.stored) appDayOf(e.start, 240)};
      expect(list, open, reason: '$reason, Heute');
      expect(goal, open, reason: '$reason, Ziel');
      expect(pinged.intersection(week.toSet()), {for (final n in open) later(n)}, reason: '$reason, Erinnerung');
      // im Kalender steht nur der erste offene Tag
      expect(entered, {for (final n in open.take(1)) later(n)}, reason: '$reason, Kalender');
    }

    const all = [0, 1, 2, 3, 4, 5, 6];
    for (final (name, kind, everyN, perWeek) in [
      ('einmalig', RepeatKind.once, 0, 0),
      ('alle 3 Tage', RepeatKind.everyNDays, 3, 0),
      ('einmal pro Woche', RepeatKind.perWeek, 0, 1),
    ]) {
      test(name, () async {
        final id = await task(kind, everyN: everyN, perWeek: perWeek);
        await agree(id, all, reason: 'vorher');
        final undo = await db.shiftTask(id, later(3));
        await agree(id, [3, 4, 5, 6], reason: 'um drei Tage verschoben');
        await undo();
        await agree(id, all, reason: 'Rückgängig');
        await db.shiftTask(id, null);
        await agree(id, [], reason: 'weggelegt');
        await db.fetchBack(id);
        await agree(id, all, reason: 'zurückgeholt');
      });
    }

    test('am weggelegten Tag trotzdem erledigt, zählt überall', () async {
      final id = await task(RepeatKind.once);
      await db.shiftTask(id, null);
      await db.complete(id, today, 'Europe/Berlin');
      final seen = await loadToday(db, today);
      expect([for (final t in seen.done) t.task.id], [id]);
      expect(seen.standing!.today, DayStatus.reached);
      await replanner.replan();
      expect(notifier.scheduled.where((p) => p.taskIds.contains(id)), isEmpty);
      expect(cal.stored.single.title, 'Keller aufräumen (erledigt)');
    });

    test('gestern offen und heute verschoben: gestern bleibt, wie es war', () async {
      final yesterday = daysBefore(today, 1);
      await db.setGoal(1, yesterday);
      final id = await task(RepeatKind.once, start: yesterday);
      await db.shiftTask(id, later(2));
      final standing = (await loadToday(db, today)).standing!;
      expect((standing.yesterday, standing.today), (DayStatus.missed, DayStatus.free));
    });
  });

  testWidgets('„Aufgaben“ nennt den neuen Tag', (tester) async {
    await tester.runAsync(() async => db.shiftTask(await task(RepeatKind.once), later(3)));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
      ),
    );
    await settled(tester, db);
    expect(find.textContaining('einmalig · in 3 Tagen'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('„Aufgabe“ steht bündig mit den Zeilen darunter', (tester) async {
    await tester.runAsync(() => task(RepeatKind.once));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: AllTasksScreen(db: db, live: ValueNotifier(null), selected: true),
      ),
    );
    await settled(tester, db);
    expect(
      tester.getTopLeft(find.widgetWithText(FilledButton, 'Aufgabe')).dx,
      tester.getTopLeft(find.byType(AreaCover)).dx,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
