import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/plan_apply.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/motivation.dart' show DayStatus;
import 'package:schritt/src/rust/api/remind.dart' show PingKind;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

// small hat in Dart einen leeren Standard, ein vergessener Einbau fiele sonst nirgends auf
void main() {
  late AppDb db;
  late String today;
  late String airing;
  late String order;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  Future<String> task(String title) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      repeatKind: const Value(RepeatKind.daily),
      startDay: Value(today),
      reminderLevel: const Value(Reminder.gentle),
    ),
    [],
  );

  setUp(() async {
    db = await bareDb();
    today = await db.today();
    await db.setGoal(1, today);
    await db.setMedsOn(true, today);
    await db.saveMed(MedsCompanion(name: const Value('Beispiel'), perIntake: const Value(1), startDay: Value(today)), [
      540,
    ]);
    airing = await task('Lüften');
    order = await task(orderTitle((await db.liveMeds()).single));
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<Today> load() => loadToday(db, today, boegen: () async => const []);

  test('„Heute“ kennt die kleinere Ansicht: frei, weggeräumt, nur „Rezept holen“ bleibt', () async {
    expect([for (final t in (await load()).shown) t.task.id], unorderedEquals([airing, order]));
    await db.startSmallView(today, 3);
    final small = await load();
    expect(small.standing!.today, DayStatus.free);
    expect(small.calmView, isTrue);
    expect(small.small!.toDay, daysBefore(today, -2));
    expect([for (final t in small.shown) t.task.id], [order]);
    expect(small.ordersOn, isTrue);
    expect(small.next, isNull);
  });

  Future<void> stillSmall(List<String> shown) async {
    final small = await load();
    expect(small.standing!.today, DayStatus.reached);
    expect(small.calmView, isTrue);
    expect([for (final t in small.shown) t.task.id], shown);
    expect(small.next, isNull);
    // „Doch etwas machen“ und „Wieder einklappen“ gehen weiter
    await db.dismissHint(today, calmOpenKey);
    final unfolded = await load();
    expect((unfolded.calmView, unfolded.canFold), (false, true));
    expect([for (final t in unfolded.shown) t.task.id], contains(airing));
    await db.undoHint(today, calmOpenKey);
    expect((await load()).calmView, isTrue);
  }

  test('„Rezept holen“ abgehakt und Ziel erreicht: die kleinere Ansicht bleibt klein', () async {
    await db.startSmallView(today, 3);
    await db.complete(order, today, 'Europe/Berlin');
    await stillSmall([]);
  });

  test('erst etwas geschafft, dann gestartet: sie räumt trotzdem weg', () async {
    final post = await task('Briefkasten leeren');
    await db.complete(post, today, 'Europe/Berlin');
    await db.startSmallView(today, 3);
    await stillSmall([order]);
  });

  test('„Heute geht nichts“ und danach das Ziel erreicht: die Aufgaben stehen wieder da', () async {
    await db.addTokenEvent(TokenKind.quiet, forDay: today, onDay: today);
    await db.complete(order, today, 'Europe/Berlin');
    final reached = await load();
    expect(reached.calmView, isFalse);
    expect([for (final t in reached.shown) t.task.id], [airing]);
  });

  test('„Heute geht nichts“ ohne kleinere Ansicht räumt auch „Rezept holen“ weg', () async {
    await db.addTokenEvent(TokenKind.quiet, forDay: today, onDay: today);
    final quiet = await load();
    expect(quiet.shown, isEmpty);
    expect(quiet.ordersOn, isFalse);
  });

  test('Bereich aus: Aufgaben stehen wieder da, der Tag bleibt geschützt', () async {
    await db.startSmallView(today, 7);
    await db.setSignsOn(false, today: today);
    final off = await load();
    expect(off.small, isNull);
    expect(off.calmView, isFalse);
    expect(off.shown, hasLength(2));
    expect(off.standing!.today, DayStatus.free);
  });

  test('der Planer kennt sie: „Rezept holen“ und Einnahmen kommen, andere Aufgaben erst danach', () async {
    final notifier = FakeNotifier();
    final morning = DateTime.parse('$today 04:30');
    final replanner = Replanner(db, notifier, FakeCalendars(), now: () => morning);
    addTearDown(replanner.dispose);
    await db.startSmallView(today, 3);
    await replanner.replan();
    final first = DateTime.parse('${today}T00:00:00Z').difference(DateTime.utc(2026)).inDays;
    Set<int> days(String id) => {
      for (final p in notifier.scheduled)
        if (p.taskIds.contains(id)) p.id ~/ 1000 - first,
    };
    expect(days(order), containsAll([0, 1, 2, 3]));
    expect(days(airing), isNot(anyOf(contains(0), contains(1), contains(2))));
    expect(days(airing), contains(3));
    final intakes = notifier.scheduled.where((p) => p.kind == PingKind.med).map((p) => p.id ~/ 1000 - first);
    expect(intakes, containsAll([0, 1, 2, 3]));
  });

  group('Woche geplant und kleinere Ansicht', () {
    late String sink;

    setUp(() async {
      await db.savePrefs(const SettingsCompanion(householdOn: Value(true), weekPlanOn: Value(true)));
      sink = await addChore(db, await db.addRoom('Bad'), (title: 'Waschbecken putzen', every: 7, minutes: 5));
      await db.applyPlan(
        items: [
          for (final ahead in [0, 1, 3]) (day: daysBefore(today, -ahead), taskId: sink),
        ],
        dishes: const [],
      );
    });

    test('was für heute geplant war, liegt nicht mehr da; nach „Beenden“ geht es morgen weiter', () async {
      expect((await load()).chore!.entry.task.id, sink);
      await db.startSmallView(today, 3);
      final small = await load();
      expect(small.chore, isNull);
      expect([for (final t in small.shown) t.task.id], [order]);
      expect((await loadToday(db, daysBefore(today, -1), boegen: () async => const [])).chore, isNull);
      await db.stopSmallView(today);
      // der angefangene Tag bleibt geschützt
      expect((await load()).chore, isNull);
      final next = await loadToday(db, daysBefore(today, -1), boegen: () async => const []);
      expect(next.chore!.entry.task.id, sink);
    });

    test('sonntags fragt niemand nach der neuen Woche, solange sie läuft', () async {
      await db.savePrefs(const SettingsCompanion(weekReviewOn: Value(false)));
      DateTime sunday() => berlin('2026-12-13', 19);
      Future<bool> asked() async => (await loadToday(db, today, now: sunday, boegen: () async => const [])).weekAsk;
      expect(await asked(), isTrue);
      await db.startSmallView(today, 3);
      expect(await asked(), isFalse);
    });

    test('geplante Haushaltssachen erinnern nie, auch nicht in der kleineren Ansicht', () async {
      await db.customStatement("UPDATE tasks SET reminder_level = 'persistent', time_min = 600 WHERE id = '$sink'");
      final morning = DateTime.parse('$today 04:30');
      final first = DateTime.parse('${today}T00:00:00Z').difference(DateTime.utc(2026)).inDays;
      Future<Set<int>> days() async {
        final notifier = FakeNotifier();
        final replanner = Replanner(db, notifier, FakeCalendars(), now: () => morning);
        await replanner.replan();
        replanner.dispose();
        return {
          for (final p in notifier.scheduled)
            if (p.taskIds.contains(sink)) p.id ~/ 1000 - first,
        };
      }

      expect(await days(), isEmpty);
      await db.startSmallView(today, 3);
      expect(await days(), isEmpty);
    });
  });
}
