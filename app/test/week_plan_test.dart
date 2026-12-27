import 'package:device_calendar_plus/device_calendar_plus.dart' show Event, EventAvailability, EventStatus;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/calendar/day_load.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/plan_apply.dart';
import 'package:schritt/data/week_plan.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/week_plan/week_plan.dart';
import 'package:schritt/src/rust/api/food.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

const _zone = 'Europe/Berlin';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  for (final day in sevenDays) {
    group(weekdayOf(day), () => _on(day));
  }
}

void _on(String day) {
  late AppDb db;
  late String sink;
  late String chili;

  setUp(() async {
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(householdOn: Value(true), foodOn: Value(true), weekPlanOn: Value(true)));
    sink = await addChore(db, await db.addRoom('Bad'), (title: 'Waschbecken putzen', every: 7, minutes: 5));
    chili = await db.saveDish(
      const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook), servings: Value(2)),
      '400 g Bohnen\n1 Zwiebel',
    );
  });
  tearDown(() => db.close());

  Future<List<String>> chores() async => [for (final (item, _) in await db.weekItemsBetween(day, day)) item.taskId];
  Future<List<(PlanDay, Dish)>> dishes() => db.planBetween(day, day);
  Future<Future<void> Function()> plan() =>
      db.applyPlan(items: [(day: day, taskId: sink)], dishes: [(day: day, dishId: chili, listedAt: null)]);

  test('„Heute“ zeigt zuerst die geplante Sache, „Andere Sache“ geht wie sonst weiter', () async {
    final floor = await addChore(db, await db.addRoom('Küche'), (title: 'Boden wischen', every: 7, minutes: 15));
    Future<TodayChore?> chore() async => (await loadToday(db, day, boegen: () async => const [])).chore;
    final usual = (await chore())!.entry.task.id;
    final other = usual == sink ? floor : sink;
    await db.applyPlan(items: [(day: day, taskId: other)]);
    final planned = (await chore())!;
    expect((planned.entry.task.id, planned.more), (other, true));
    await db.dismissHint(day, '$chorePrefix$other');
    expect((await chore())!.entry.task.id, usual);
    await db.undoHint(day, '$chorePrefix$other');
    await db.complete(other, day, _zone);
    expect((await chore())?.entry.task.id, isNot(other));
    await db.savePrefs(const SettingsCompanion(weekPlanOn: Value(false)));
    await db.undo(other, day);
    expect((await chore())!.entry.task.id, usual);
  });

  test('zwei geplant, sonst nichts fällig: „Andere Sache“ führt zur zweiten', () async {
    final floor = await addChore(db, await db.addRoom('Küche'), (title: 'Boden wischen', every: 7, minutes: 15));
    for (final id in [sink, floor]) {
      await db.complete(id, daysBefore(day, 1), _zone);
    }
    Future<TodayChore?> chore() async => (await loadToday(db, day, boegen: () async => const [])).chore;
    expect(await chore(), isNull);
    await db.applyPlan(items: [(day: day, taskId: sink), (day: day, taskId: floor)]);
    final first = (await chore())!;
    expect(first.more, isTrue);
    await db.dismissHint(day, '$chorePrefix${first.entry.task.id}');
    final second = (await chore())!;
    expect({first.entry.task.id, second.entry.task.id}, {sink, floor});
    expect(second.more, isFalse);
  });

  group('Übernehmen und Rückgängig', () {
    test('legt an und löscht weich, noch einmal belebt dieselbe Zeile', () async {
      final back = await plan();
      expect(await chores(), [sink]);
      expect(await dishes(), hasLength(1));
      await back();
      expect(await chores(), isEmpty);
      expect(await dishes(), isEmpty);
      expect((await db.select(db.weekItems).get()).single.deletedAt, isNotNull);
      await plan();
      expect(await chores(), [sink]);
      expect(await db.select(db.weekItems).get(), hasLength(1));
    });

    test('was schon dastand, bleibt beim Rückgängig stehen', () async {
      await plan();
      final before = (await dishes()).single.$1;
      final back = await plan();
      expect((await dishes()).single.$1, before);
      await back();
      expect(await chores(), [sink]);
      expect(await dishes(), hasLength(1));
    });

    test('gelöschtes Gericht lebt auf und geht mit altem listedAt wieder', () async {
      final row = await db.planDish(day, chili);
      await db.putOnList([
        (name: 'Bohnen', amount: 400, unit: FoodUnit.g, kind: GroceryKind.food, line: null),
      ], plan: row);
      final listed = (await dishes()).single.$1.listedAt;
      expect(listed, isNotNull);
      await db.unplan(row.id);
      final back = await db.applyPlan(dishes: [(day: day, dishId: chili, listedAt: null)]);
      expect((await dishes()).single.$1.listedAt, isNull);
      await back();
      expect(await dishes(), isEmpty);
      final gone = (await db.select(db.mealPlan).get()).single;
      expect((gone.id, gone.listedAt, gone.deletedAt != null), (row.id, listed, true));
    });

    test('Haken vorher und dazwischen bleiben', () async {
      await db.complete(sink, day, _zone);
      final mine = (await db.liveCompletions()).single;
      final back = await plan();
      expect((await db.liveCompletions()).single, mine);
      await back();
      expect((await db.liveCompletions()).single, mine);

      await db.undo(sink, day);
      final again = await plan();
      await db.complete(sink, day, _zone);
      await again();
      expect(await chores(), isEmpty);
      expect(await db.liveCompletions(), hasLength(1));
    });

    test('Fehler mitten im Schreiben ändert nichts', () async {
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON meal_plan BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(plan(), throwsA(anything));
      expect(await chores(), isEmpty);
    });
  });

  group('Woche', () {
    test('merkt sich „übernommen“ und die Kraft, Rückgängig nimmt beides zurück', () async {
      final to = weekEnd(day);
      expect(await weekStatus(db), 'Noch kein Plan');
      final back = await db.acceptWeek(to: to, load: Load.much, items: const [], dishes: const []);
      expect(await weekStatus(db), 'Bis Sonntag geplant');
      expect((await db.prefs()).weekLoad, Load.much);
      // ein „Nein danke“ auf „Heute“ räumt alte Merker weg, nicht diesen
      await db.dismissHint(day, 'food-row');
      expect(await db.weekAccepted(to), isTrue);
      await back();
      expect(await weekStatus(db), 'Noch kein Plan');
      expect((await db.prefs()).weekLoad, isNull);
      await db.savePrefs(const SettingsCompanion(weekPlanOn: Value(false)));
      expect(await weekStatus(db), 'Aus');
    });

    test('Sonntag plant schon den nächsten, auch über den Jahreswechsel', () {
      expect(weekEnd('2026-12-26'), '2026-12-27');
      expect(weekEnd('2026-12-27'), '2027-01-03');
      expect(weekEnd('2026-12-28'), '2027-01-03');
      // die Uhr wird am 28. März vorgestellt
      expect(weekEnd('2027-03-27'), '2027-03-28');
      expect(weekEnd('2027-03-28'), '2027-04-04');
    });

    test('verschieben behält die Einkaufsliste, Rückgängig auch', () async {
      final row = await db.planDish(day, chili);
      await db.listDishes(await db.unlisted(day, day), (_) => GroceryKind.food);
      final listed = (await dishes()).single.$1.listedAt;
      final later = nextDay(day);
      final back = await db.changeWeek(planned: row.id, dishes: [(day: later, dishId: chili, listedAt: listed)]);
      expect(await dishes(), isEmpty);
      expect((await db.planBetween(later, later)).single.$1.listedAt, listed);
      await back();
      expect((await dishes()).single.$1.listedAt, listed);
      expect(await db.planBetween(later, later), isEmpty);
    });

    test('Zutaten mehrerer Gerichte gehen zusammen auf die Liste und zusammen zurück', () async {
      final curry = await db.saveDish(
        const DishesCompanion(name: Value('Curry'), effort: Value(Effort.cook), servings: Value(2)),
        '1 Zwiebel\n200 g Reis',
      );
      await db.planDish(day, chili);
      await db.planDish(nextDay(day), curry);
      final lists = await db.unlisted(day, nextDay(day));
      final back = await db.listDishes(lists, (_) => GroceryKind.food);
      final items = await db.select(db.shopping).get();
      expect(items, hasLength(3));
      expect(items.map((s) => s.amount), containsAll([400, 2, 200]));
      expect(await db.unlisted(day, nextDay(day)), isEmpty);
      await back!();
      expect([
        for (final s in await db.select(db.shopping).get())
          if (s.deletedAt == null) s,
      ], isEmpty);
      expect(await db.unlisted(day, nextDay(day)), hasLength(2));
    });

    test('für heute zählt nur, was noch nicht erledigt ist', () async {
      expect(await db.weekChores(day), isEmpty);
      await db.applyPlan(items: [(day: day, taskId: sink)]);
      expect(await db.weekChores(day), [sink]);
      await db.complete(sink, day, _zone);
      expect(await db.weekChores(day), isEmpty);
    });

    test('nach dem Planen schon früher erledigt zählt, davor nicht', () async {
      await db.complete(sink, daysBefore(day, 1), _zone);
      final later = nextDay(day);
      await db.applyPlan(items: [(day: later, taskId: sink)]);
      expect(await db.weekChores(later), [sink]);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await db.complete(sink, day, _zone);
      expect(await db.weekChores(later), isEmpty);
    });

    test('gelöschte Aufgabe nimmt ihren Eintrag mit', () async {
      await db.applyPlan(items: [(day: day, taskId: sink)]);
      await db.deleteTask(sink);
      expect(await chores(), isEmpty);
      await db.restoreTask(sink);
      expect(await chores(), [sink]);
    });

    test('Offenes von gestern ändert auf „Heute“ keinen Text', () async {
      Future<String> shown() async {
        final now = await loadToday(db, day);
        return '${now.chore?.entry.task.title} ${now.food?.dish?.name} ${now.open.length} ${now.dismissed}';
      }

      final before = await shown();
      await db.applyPlan(items: [(day: daysBefore(day, 1), taskId: sink)]);
      expect(await shown(), before);
    });

    test('die Frage auf „Heute“ kommt nur sonntags und nur ohne Rückblick', () async {
      Future<bool> due({bool sunday = true, Set<String> dismissed = const {}}) async =>
          weekAskDue(db, await db.prefs(), day, sunday: sunday, dismissed: dismissed);
      expect(await due(), isFalse);
      await db.savePrefs(const SettingsCompanion(weekReviewOn: Value(false)));
      expect(await due(), isTrue);
      expect(await due(sunday: false), isFalse);
      expect(await due(dismissed: {'week-row'}), isFalse);
      await db.acceptWeek(to: weekEnd(day), load: Load.some, items: const [], dishes: const []);
      expect(await due(), isFalse);
    });
  });

  test('Kalender: Termine je App-Tag, ganztägige zählen nicht, ohne Recht null', () async {
    final cal = FakeCalendars();
    final prefs = await db.prefs();
    expect(await dayLoad(db, cal, prefs, day, day), isNull);
    await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
    final start = dayStart(day, 240);
    cal
      ..invite('a', 'Amt', start.add(const Duration(hours: 5)), start.add(const Duration(hours: 7)), null)
      // 01:00 gehört noch zu diesem Tag
      ..invite('b', 'Spät', start.add(const Duration(hours: 21)), start.add(const Duration(hours: 22)), null)
      ..stored.add(
        calEvent(
          Event(
            eventId: 'c',
            instanceId: 'c',
            calendarId: 'g',
            title: 'Urlaub',
            startDate: dayStart(day, 0),
            endDate: dayStart(nextDay(day), 0),
            isAllDay: true,
            availability: EventAvailability.busy,
            status: EventStatus.confirmed,
            isRecurring: false,
          ),
        ),
      );
    final load = await dayLoad(db, cal, await db.prefs(), day, nextDay(day));
    expect(load!.count, {day: 2});
    expect(load.busy.where((b) => b.day == day).single.minutes, 180);
    cal.allowed = false;
    expect(await dayLoad(db, cal, await db.prefs(), day, day), isNull);
  });

  test('Termin über mehrere Tage zählt an jedem Tag, den er berührt', () async {
    await db.savePrefs(const SettingsCompanion(calendarOn: Value(true), readCalendarIds: Value('["g"]')));
    final last = daysBefore(day, -2);
    // endet genau zum Beginn des dritten Tages danach
    final cal = FakeCalendars()
      ..invite('a', 'Messe', dayStart(day, 600), dayStart(nextDay(last), 240), null)
      ..invite('b', 'Seit gestern', dayStart(daysBefore(day, 1), 600), dayStart(day, 300), null);
    final load = await dayLoad(db, cal, await db.prefs(), day, daysBefore(day, -4));
    expect(
      {
        for (final d in [day, nextDay(day), last, nextDay(last)]) d: load!.count[d],
      },
      {day: 2, nextDay(day): 1, last: 1, nextDay(last): null},
    );
  });
}
