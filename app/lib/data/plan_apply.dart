import 'package:drift/drift.dart';

import 'db.dart';

typedef WeekSlot = ({String day, String taskId});
// listedAt nur, wenn die Zutaten von einem anderen Tag her schon auf der Liste stehen
typedef DishSlot = ({String day, String dishId, DateTime? listedAt});

extension PlanApply on AppDb {
  // schreibt nur, was noch nicht dasteht; „Rückgängig“ fasst genau diese Zeilen wieder an
  Future<Future<void> Function()> applyPlan({List<WeekSlot> items = const [], List<DishSlot> dishes = const []}) =>
      transaction(() async {
        final made = <String>[];
        for (final (:day, :taskId) in items) {
          final was = await (select(
            weekItems,
          )..where((w) => w.day.equals(day) & w.taskId.equals(taskId))).getSingleOrNull();
          if (was != null && was.deletedAt == null) continue;
          final id = was?.id ?? newId();
          await into(weekItems).insertOnConflictUpdate(
            WeekItemsCompanion.insert(
              id: id,
              day: day,
              taskId: taskId,
              updatedAt: DateTime.now(),
              deletedAt: const Value(null),
            ),
          );
          made.add(id);
        }
        final cooked = <String, DateTime?>{};
        for (final (:day, :dishId, :listedAt) in dishes) {
          final was = await (select(
            mealPlan,
          )..where((p) => p.day.equals(day) & p.dishId.equals(dishId))).getSingleOrNull();
          if (was != null && was.deletedAt == null) continue;
          final row = await planDish(day, dishId);
          await _listed(row.id, listedAt);
          cooked[row.id] = was?.listedAt;
        }
        return () => transaction(() async {
          for (final id in made) {
            await dropWeekItem(id);
          }
          for (final MapEntry(key: id, value: listedAt) in cooked.entries) {
            await unplan(id);
            await _listed(id, listedAt);
          }
        });
      });

  Future<void> _listed(String id, DateTime? at) =>
      (update(mealPlan)..where((p) => p.id.equals(id))).write(MealPlanCompanion(listedAt: Value(at)));

  Future<void> dropWeekItem(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(weekItems)..where((w) => w.id.equals(id))).write(
      WeekItemsCompanion(
        deletedAt: Value(deleted ? now : null),
        updatedAt: deleted ? Value(now) : const Value.absent(),
      ),
    );
  }
}
