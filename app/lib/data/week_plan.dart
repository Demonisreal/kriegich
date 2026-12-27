import 'package:drift/drift.dart';

import '../src/rust/api/food.dart';
import 'cook.dart';
import 'cook_tables.dart';
import 'db.dart';
import 'plan_apply.dart';

// steht in HintsDismissed am letzten Tag der Woche, danach räumt dismissHint es weg
const weekKey = 'week-plan';

// „Nein danke“ zu den Zutaten, je Gericht und bis zum Ende der Woche
const _unwanted = 'week-zutaten:';

typedef DishList = ({PlanDay row, Dish dish, List<DishLine> lines});

// gespeicherte Zeilen heißen noch „Dose Tomaten“ oder zählen Gläser als Stück
DishLine reread(DishLine line) {
  final IngredientLine(:amount, :unit, :name) = ingredientLine(line: line.raw);
  if (line.unit == unit && nameKey(name: line.name) == nameKey(name: name)) return line;
  return line.copyWith(name: name, amount: Value(amount), unit: Value(unit));
}

extension WeekPlanning on AppDb {
  Future<List<(WeekItem, Task)>> weekItemsBetween(String from, String to) async {
    final rows =
        await (select(weekItems).join([innerJoin(tasks, tasks.id.equalsExp(weekItems.taskId))])
              ..where(
                weekItems.deletedAt.isNull() &
                    tasks.deletedAt.isNull() &
                    tasks.roomId.isNotNull() &
                    weekItems.day.isBetweenValues(from, to),
              )
              ..orderBy([OrderingTerm.asc(weekItems.day), OrderingTerm.asc(weekItems.id)]))
            .get();
    return [for (final r in rows) (r.readTable(weekItems), r.readTable(tasks))];
  }

  // was für den Tag geplant und seitdem noch nicht erledigt ist, der Reihe nach
  Future<List<String>> weekChores(String day) async {
    final planned = await weekItemsBetween(day, day);
    if (planned.isEmpty) return const [];
    final done = await (select(
      completions,
    )..where((c) => c.deletedAt.isNull() & c.taskId.isIn([for (final (item, _) in planned) item.taskId]))).get();
    return [
      for (final (item, _) in planned)
        if (!done.any((c) => settles(c, item))) item.taskId,
    ];
  }

  Future<bool> weekAccepted(String to) async => (await dismissedHints(to)).contains(weekKey);

  Future<Future<void> Function()> acceptWeek({
    required String to,
    required Load load,
    required List<WeekSlot> items,
    required List<DishSlot> dishes,
  }) => transaction(() async {
    final was = (await prefs()).weekLoad;
    final again = await weekAccepted(to);
    final back = await applyPlan(items: items, dishes: dishes);
    // nicht über dismissHint, das räumte sonst die Antworten von heute weg
    await into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: to, what: weekKey));
    await clearHints(to, _unwanted);
    await savePrefs(SettingsCompanion(weekLoad: Value(load)));
    return () => transaction(() async {
      await back();
      if (!again) await undoHint(to, weekKey);
      await savePrefs(SettingsCompanion(weekLoad: Value(was)));
    });
  });

  // „Anderer Tag“, „Etwas anderes“ und „Weglassen“ im übernommenen Plan
  Future<Future<void> Function()> changeWeek({
    String? item,
    String? planned,
    List<WeekSlot> items = const [],
    List<DishSlot> dishes = const [],
  }) => transaction(() async {
    if (item != null) await dropWeekItem(item);
    if (planned != null) await unplan(planned);
    final back = await applyPlan(items: items, dishes: dishes);
    return () => transaction(() async {
      await back();
      if (item != null) await dropWeekItem(item, deleted: false);
      if (planned != null) await unplan(planned, deleted: false);
    });
  });

  // was geplant ist und Zutaten hat, die noch nicht auf der Liste stehen; to ist der letzte Tag der Woche
  Future<List<DishList>> unlisted(String from, String to) async {
    final hints = await dismissedHints(to);
    return [
      for (final (row, dish) in await planBetween(from, to))
        if (row.listedAt == null && !hints.contains('$_unwanted${dish.id}'))
          if (await dishLines(dish.id) case final lines when lines.isNotEmpty)
            // schon vorgekocht, da fehlt nichts mehr
            if ((await cookFor(row))?.state != CookState.cooked) (row: row, dish: dish, lines: lines),
    ];
  }

  Future<Future<void> Function()> refuseLists(String to, Set<String> dishIds) => transaction(() async {
    for (final id in dishIds) {
      await into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: to, what: '$_unwanted$id'));
    }
    return () => transaction(() async {
      for (final id in dishIds) {
        await undoHint(to, '$_unwanted$id');
      }
    });
  });

  // null, wenn alles schon auf der Liste steht; ohne persons reicht ein Topf für mehrere Tage
  Future<Future<void> Function()?> listDishes(
    List<DishList> lists,
    GroceryKind Function(String name) kindOf, {
    int? persons,
    bool guests = false,
  }) => transaction(() async {
    final backs = <Future<void> Function()>[];
    var bought = false;
    for (final (:row, :dish, :lines) in lists) {
      if (persons == null) {
        // der Kochtag hat alle seine Zeilen auf einmal abgehakt
        if ((await planBetween(row.day, row.day)).any((e) => e.$1.id == row.id && e.$1.listedAt != null)) continue;
        if (await cookFor(row) case final cook? when cook.state == CookState.planned) {
          if ((await shopForCook(cook.id, kindOf, only: dish.id)).undo case final back?) {
            backs.add(back);
            bought = true;
          }
          continue;
        }
        if (await joinPot(row, dish) case final back?) {
          backs.add(back);
          continue;
        }
      }
      final back = await putOnList(
        [
          for (final i in lines.map(reread))
            (name: i.name, amount: i.amount, unit: i.unit, kind: kindOf(i.name), line: i.id),
        ],
        dishServings: dish.servings,
        servings: (persons ?? dish.servings).toDouble(),
        plan: row,
        guests: guests,
      );
      if (back == null) continue;
      backs.add(back);
      bought = true;
    }
    if (!bought) return null;
    return () => transaction(() async {
      for (final back in backs.reversed) {
        await back();
      }
    });
  });
}

// an ihrem Tag abgehakt oder nach dem Planen schon früher
bool settles(Completion done, WeekItem item) =>
    done.taskId == item.taskId && (done.localDay == item.day || done.doneAt.isAfter(item.updatedAt));
