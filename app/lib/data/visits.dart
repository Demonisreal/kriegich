import 'package:drift/drift.dart';

import '../calendar/calendar.dart' show appDayOf;
import '../src/rust/api/food.dart' show Effort, nameKey;
import '../src/rust/api/visit.dart';
import 'cook.dart' show CookDb;
import 'db.dart';
import 'plan_apply.dart';
import 'proofs.dart' show ProofsDb;
import 'week_plan.dart';

typedef PlannedStep = ({String title, String day, int minutes, bool must, bool spare});

typedef VisitDraft = ({
  String who,
  DateTime at,
  int people,
  Treat serve,
  bool mustOnly,
  String? dishId,
  // noch nicht unter den Gerichten
  String? newDish,
  List<String> snacks,
  List<PlannedStep> steps,
});

typedef DishNeed = ({
  int portions,
  // nur was für die dazugekommenen Gäste fehlt
  bool more,
  // steht schon auf der Liste, aber für wie viele, weiß niemand
  bool unsure,
  // leer, wenn nichts auf die Liste muss
  List<DishLine> lines,
  DateTime? listedAt,
});

extension VisitStore on AppDb {
  Future<List<Visit>> liveVisits() =>
      (select(visits)
            ..where((v) => v.deletedAt.isNull())
            ..orderBy([(v) => OrderingTerm.asc(v.at), (v) => OrderingTerm.asc(v.id)]))
          .get();

  Future<List<VisitStep>> stepsOf(String visitId) =>
      (select(visitSteps)
            ..where((s) => s.visitId.equals(visitId) & s.deletedAt.isNull())
            ..orderBy([(s) => OrderingTerm.asc(s.day), (s) => OrderingTerm.asc(s.id)]))
          .get();

  // auch wenn sie inzwischen weg ist
  Future<PlanDay?> _planRow(String day, String dishId) =>
      (select(mealPlan)..where((r) => r.day.equals(day) & r.dishId.equals(dishId))).getSingleOrNull();

  Future<DishNeed> dishNeed(String dishId, String day, int people, {Visit? was}) async {
    final p = await prefs();
    final lines = p.foodOn ? await dishLines(dishId) : const <DishLine>[];
    final old = was != null && was.dishId == dishId ? was : null;
    final before = was == null ? null : await _planRow(appDayOf(was.at, p.dayStartMin), dishId);
    // eine eigene Zeile am alten Tag behält ihre Zutaten
    final moves = before?.deletedAt != null || old?.listedFor != null || old != null && before?.id == old.planId;
    final listedAt = (await _planRow(day, dishId))?.listedAt ?? (moves ? before?.listedAt : null);
    if (listedAt == null) return (portions: people + 1, more: false, unsure: false, lines: lines, listedAt: null);
    final had = old?.listedFor;
    final extra = had == null ? 0 : people + 1 - had;
    return (
      portions: extra,
      more: true,
      unsure: had == null && lines.isNotEmpty,
      lines: [
        if (extra > 0)
          for (final i in lines)
            if (i.amount != null) i,
      ],
      listedAt: listedAt,
    );
  }

  Future<Future<void> Function()> applyVisit(
    VisitDraft draft,
    GroceryKind Function(String name) kindOf, {
    Visit? was,
  }) => transaction(() async {
    final p = await prefs();
    final now = DateTime.now();
    final day = appDayOf(draft.at, p.dayStartMin);
    final backs = <Future<void> Function()>[];

    var dishId = draft.dishId;
    if (draft.newDish case final name?) {
      final made = dishId = await saveDish(DishesCompanion(name: Value(name), effort: const Value(Effort.cook)), '');
      backs.add(() => deleteDish(made));
    }

    final own = await (select(mealPlan)..where((r) => r.id.equalsNullable(was?.planId))).getSingleOrNull();
    final need = dishId == null ? null : await dishNeed(dishId, day, draft.people, was: was);
    if (own != null && own.deletedAt == null && (own.day != day || own.dishId != dishId)) {
      backs.add(await _leavePlan(own, was!.id));
    }
    // der Einkauf zieht mit um, eine von Hand geplante Zeile am alten Tag braucht dann einen eigenen
    if (own == null && was?.listedFor != null && was!.dishId == dishId) {
      final left = await _planRow(appDayOf(was.at, p.dayStartMin), dishId!);
      if (left != null && left.day != day && left.deletedAt == null && !await inCook(left)) {
        Future<void> list(DateTime? at) => (update(mealPlan)..where((r) => r.id.equals(left.id))).write(
          MealPlanCompanion(listedAt: Value(at), updatedAt: Value(DateTime.now())),
        );
        await list(null);
        backs.add(() => list(left.listedAt));
      }
    }
    String? planId;
    int? listedFor;
    if (dishId != null) {
      final there = await _planRow(day, dishId);
      backs.add(await applyPlan(dishes: [(day: day, dishId: dishId, listedAt: need!.listedAt)]));
      final row = (await _planRow(day, dishId))!;
      if (there == null || there.deletedAt != null || there.id == own?.id) planId = row.id;
      listedFor = was?.dishId == dishId ? was!.listedFor : null;
      if (need.lines.isNotEmpty) {
        final lists = [(row: row, dish: await dish(dishId), lines: need.lines)];
        final listed = await listDishes(lists, kindOf, persons: need.portions, guests: true);
        if (listed != null) backs.add(listed);
        listedFor = draft.people + 1;
      }
    }

    final id = was?.id ?? newId();
    final row = VisitsCompanion.insert(
      id: id,
      who: Value(draft.who),
      at: draft.at,
      people: Value(draft.people),
      serve: draft.serve,
      dishId: Value(dishId),
      planId: Value(planId),
      listedFor: Value(listedFor),
      mustOnly: draft.mustOnly,
      updatedAt: now,
    );
    await into(visits).insertOnConflictUpdate(row);
    backs.add(
      was == null
          ? () => deleteVisit(id)
          : () => (update(visits)..where((v) => v.id.equals(id))).write(was.toCompanion(false)),
    );

    if (was != null) backs.add(await dropOpenSteps(id));
    final chores = <String, String?>{};
    if (p.householdOn) {
      for (final t in await liveTasks()) {
        // gleicher Name in zwei Räumen: lieber keine abhaken als die falsche
        if (t.roomId != null) chores.update(nameKey(name: t.title), (_) => null, ifAbsent: () => t.id);
      }
    }
    final fresh = <String>[];
    for (final s in draft.steps) {
      final step = newId();
      fresh.add(step);
      await into(visitSteps).insert(
        VisitStepsCompanion.insert(
          id: step,
          visitId: id,
          title: s.title,
          day: s.day,
          minutes: s.minutes,
          must: s.must,
          spare: Value(s.spare),
          taskId: Value(chores[nameKey(name: s.title)]),
          updatedAt: now,
        ),
      );
    }
    backs.add(() => _dropSteps(fresh));

    if (draft.snacks.isNotEmpty) {
      final listed = await putOnList([
        for (final name in draft.snacks) (name: name, amount: null, unit: null, kind: kindOf(name), line: null),
      ]);
      if (listed != null) backs.add(listed);
    }
    return () => transaction(() async {
      for (final back in backs.reversed) {
        await back();
      }
    });
  });

  // braucht ein anderer Besuch das Gericht an dem Tag, geht die Zeile an ihn über
  Future<Future<void> Function()> _leavePlan(PlanDay row, String visitId) async {
    final start = (await prefs()).dayStartMin;
    final other = (await liveVisits())
        .where(
          (v) => v.id != visitId && v.canceledAt == null && v.dishId == row.dishId && appDayOf(v.at, start) == row.day,
        )
        .firstOrNull;
    if (other == null) {
      await unplan(row.id);
      return () => unplan(row.id, deleted: false);
    }
    Future<void> own(String? planId) => (update(visits)..where((v) => v.id.equals(other.id))).write(
      VisitsCompanion(planId: Value(planId), updatedAt: Value(DateTime.now())),
    );
    await own(row.id);
    return () => own(other.planId);
  }

  // der Export nimmt Gelöschtes mit, darum stehen Name und eigene Schritte danach nur noch im Rückgängig
  Future<Future<void> Function()> deleteVisit(String id) => transaction(() async {
    final visit = select(visits)..where((v) => v.id.equals(id));
    final who = (await visit.getSingle()).who;
    final usual = {
      for (final repair in [false, true])
        for (final t in visitTasks(serve: Serve.meal, repair: repair)) t.title,
    };
    // auch die weggelassenen
    final typed = await (select(visitSteps)..where((s) => s.visitId.equals(id) & s.title.isNotIn(usual))).get();
    Future<void> write(String who, DateTime? deletedAt) => (update(visits)..where((v) => v.id.equals(id))).write(
      VisitsCompanion(who: Value(who), deletedAt: Value(deletedAt), updatedAt: Value(DateTime.now())),
    );
    Future<void> word(String stepId, String title) => (update(visitSteps)..where((s) => s.id.equals(stepId))).write(
      VisitStepsCompanion(title: Value(title), updatedAt: Value(DateTime.now())),
    );
    await write('', DateTime.now());
    for (final s in typed) {
      await word(s.id, '');
    }
    return () => transaction(() async {
      await write(who, null);
      for (final s in typed) {
        await word(s.id, s.title);
      }
    });
  });

  Future<void> cancelVisit(String id, {bool canceled = true}) {
    final now = DateTime.now();
    return (update(visits)..where((v) => v.id.equals(id))).write(
      VisitsCompanion(canceledAt: Value(canceled ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> onlyMust(String id, bool on) => (update(
    visits,
  )..where((v) => v.id.equals(id))).write(VisitsCompanion(mustOnly: Value(on), updatedAt: Value(DateTime.now())));

  Future<void> _dropSteps(Iterable<String> ids, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(visitSteps)..where((s) => s.id.isIn(ids))).write(
      VisitStepsCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  Future<void> dropStep(String id, {bool deleted = true}) => _dropSteps([id], deleted: deleted);

  // „Reicht so“: was offen ist, geht weg, Erledigtes bleibt
  Future<Future<void> Function()> dropOpenSteps(String visitId) async {
    final open = [
      for (final s in await stepsOf(visitId))
        if (s.doneAt == null) s.id,
    ];
    await _dropSteps(open);
    return () => _dropSteps(open, deleted: false);
  }

  Future<void> addStep(String visitId, String title, String day) => into(visitSteps).insert(
    VisitStepsCompanion.insert(
      id: newId(),
      visitId: visitId,
      title: title,
      day: day,
      minutes: ownStepMin,
      must: true,
      updatedAt: DateTime.now(),
    ),
  );

  Future<void> setStepMinutes(String id, int minutes) => (update(visitSteps)..where((s) => s.id.equals(id))).write(
    VisitStepsCompanion(minutes: Value(minutes), updatedAt: Value(DateTime.now())),
  );

  // hakt die Haushaltssache gleichen Namens mit ab und nimmt nur die eigene Erledigung zurück
  Future<Future<void> Function()> tickStep(String id, {required bool done}) => transaction(() async {
    final step = await (select(visitSteps)..where((s) => s.id.equals(id))).getSingle();
    final now = DateTime.now();
    DateTime? wrote;
    final taken = <Completion>[];
    if (step.taskId case final taskId?) {
      if (done) {
        final p = await prefs();
        final day = await today();
        if ((await task(taskId)).deletedAt == null && await _ticked(taskId, day) == null) {
          await complete(taskId, day, p.timeZone);
          wrote = (await _ticked(taskId, day))!.doneAt;
        }
      } else if (step.taskDoneAt case final at?) {
        final ticks = await (select(completions)..where((c) => c.taskId.equals(taskId) & c.deletedAt.isNull())).get();
        for (final c in ticks) {
          if (!c.doneAt.isAtSameMomentAs(at)) continue;
          await undo(taskId, c.localDay);
          taken.add(c);
        }
      }
    }
    await (update(visitSteps)..where((s) => s.id.equals(id))).write(
      VisitStepsCompanion(doneAt: Value(done ? now : null), taskDoneAt: Value(wrote), updatedAt: Value(now)),
    );
    if (done) return () => tickStep(id, done: false);
    return () => transaction(() async {
      var at = step.taskDoneAt;
      for (final c in taken) {
        if (await _ticked(c.taskId, c.localDay) != null) continue;
        await restoreDone(c.taskId, c.localDay);
        at = (await _ticked(c.taskId, c.localDay))!.doneAt;
      }
      await (update(visitSteps)..where((s) => s.id.equals(id))).write(
        VisitStepsCompanion(doneAt: Value(step.doneAt), taskDoneAt: Value(at), updatedAt: Value(DateTime.now())),
      );
    });
  });

  Future<Completion?> _ticked(String taskId, String day) => (select(
    completions,
  )..where((c) => c.taskId.equals(taskId) & c.localDay.equals(day) & c.deletedAt.isNull())).getSingleOrNull();
}

// Schätzung für selbst Dazugeschriebenes
const ownStepMin = 10;
