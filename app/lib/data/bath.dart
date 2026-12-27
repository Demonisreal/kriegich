import 'package:drift/drift.dart';

import '../calendar/calendar.dart' show appDayOf;
import '../features/today/today.dart' show nextDay, ruleOf;
import '../src/rust/api/bath.dart';
import '../src/rust/api/tasks.dart' show Away, DueInfo, DueState, RepeatKind, dueInfo;
import 'db.dart';

typedef _Factory = (String id, BathPart part, String name, int secs, {bool long, bool short, bool two});

// feste IDs, damit zwei Geräte die Schritte nicht doppelt anlegen
const List<_Factory> _factory = [
  ('bath-rinse', BathPart.shower, 'Wasser an und abbrausen', 60, long: true, short: true, two: false),
  ('bath-hair-wash', BathPart.shower, 'Haare waschen', 120, long: true, short: false, two: false),
  ('bath-conditioner', BathPart.shower, 'Spülung', 120, long: true, short: false, two: false),
  ('bath-soap', BathPart.shower, 'Einseifen', 180, long: true, short: false, two: false),
  ('bath-soap-short', BathPart.shower, 'Kurz einseifen', 90, long: false, short: true, two: false),
  ('bath-dry', BathPart.shower, 'Abtrocknen', 90, long: true, short: true, two: false),
  ('bath-floss', BathPart.teeth, 'Zahnzwischenräume', 120, long: true, short: false, two: false),
  (brushStep, BathPart.teeth, 'Zähne putzen', 120, long: true, short: true, two: true),
  ('bath-face', BathPart.skin, 'Gesicht waschen', 60, long: true, short: true, two: false),
  ('bath-cream', BathPart.skin, 'Eincremen', 90, long: true, short: false, two: false),
  ('bath-deo', BathPart.skin, 'Deo', 20, long: true, short: true, two: false),
  ('bath-blow-dry', BathPart.hair, 'Föhnen', 240, long: true, short: false, two: false),
  ('bath-comb', BathPart.hair, 'Kämmen oder stylen', 60, long: true, short: true, two: false),
];

const brushStep = 'bath-teeth';

// was mit der verbundenen Aufgabe passiert ist
enum BathTick { none, ticked, already, weekDone, later, notDue }

typedef BathDone = ({
  BathTick tick,
  String task,
  String day,
  // wann die Aufgabe wieder dran ist, nur bei `later`
  String? next,
  Future<void> Function() undo,
});

// `quiet` ist der Tag, bis zu dem „Gerade nicht“ gilt
typedef Barber = ({BarberCare care, String? last, int weeks, DateTime? at, String? quiet});

extension BathData on AppDb {
  // gelöschte Schritte ab Werk kommen nicht wieder, ihre Zeile bleibt ja liegen
  Future<List<BathStepRow>> openBathSteps() => transaction(() async {
    // nicht die Uhrzeit, sonst gälte der Satz ab Werk beim Einspielen als neuester Eintrag
    final made = DateTime.utc(2026);
    if (await (select(bathSteps)..limit(1)).getSingleOrNull() == null) {
      await batch(
        (b) => b.insertAll(bathSteps, [
          for (final (i, (id, part, name, secs, :long, :short, :two)) in _factory.indexed)
            BathStepsCompanion.insert(
              id: id,
              part: part,
              name: name,
              secs: secs,
              inLong: long,
              inShort: short,
              inTwo: two,
              position: i + 1,
              updatedAt: made,
            ),
        ]),
      );
    }
    return (select(bathSteps)
          ..where((s) => s.deletedAt.isNull())
          ..orderBy([(s) => OrderingTerm.asc(s.position), (s) => OrderingTerm.asc(s.id)]))
        .get();
  });

  // samt gelöschten, damit „Rückgängig“ den alten Platz wiederfindet
  Future<List<BathStepRow>> _allBathSteps() =>
      (select(bathSteps)..orderBy([(s) => OrderingTerm.asc(s.position), (s) => OrderingTerm.asc(s.id)])).get();

  Future<void> _placeBathSteps(List<BathStepRow> order) async {
    final now = DateTime.now();
    for (final (i, s) in order.indexed) {
      if (s.position != i + 1) {
        await changeBathStep(s.id, BathStepsCompanion(position: Value(i + 1)), now);
      }
    }
  }

  Future<void> changeBathStep(String id, BathStepsCompanion change, [DateTime? at]) =>
      (update(bathSteps)..where((s) => s.id.equals(id))).write(change.copyWith(updatedAt: Value(at ?? DateTime.now())));

  Future<void> addBathStep(BathPart part, String name) => transaction(() async {
    final order = await _allBathSteps();
    final step = BathStepRow(
      id: newId(),
      part: part,
      name: name,
      secs: 60,
      inLong: true,
      inShort: false,
      inTwo: false,
      position: 0,
      updatedAt: DateTime.now(),
    );
    order.insert(order.lastIndexWhere((s) => s.part.index <= part.index) + 1, step);
    await into(bathSteps).insert(step);
    await _placeBathSteps(order);
  });

  Future<void> moveBathStep(String id, {required bool up}) => transaction(() async {
    final order = await _allBathSteps();
    final step = order.firstWhere((s) => s.id == id);
    final near = [
      for (final s in order)
        if (s.part == step.part && s.deletedAt == null) s,
    ];
    final to = near.indexOf(step) + (up ? -1 : 1);
    if (to < 0 || to >= near.length) return;
    order.remove(step);
    order.insert(order.indexOf(near[to]) + (up ? 0 : 1), step);
    await _placeBathSteps(order);
  });

  Future<Future<void> Function()> dropBathStep(String id) async {
    await changeBathStep(id, BathStepsCompanion(deletedAt: Value(DateTime.now())));
    return () => changeBathStep(id, const BathStepsCompanion(deletedAt: Value(null)));
  }

  Future<bool> bathDone(String day) async =>
      await (select(bathRounds)
            ..where((r) => r.deletedAt.isNull() & r.day.equals(day))
            ..limit(1))
          .getSingleOrNull() !=
      null;

  // Haushaltssachen haben keinen festen Tag, erledigte einmalige Aufgaben kommen nie wieder dran
  Future<List<Task>> bathTasks() async {
    final ticked = {for (final c in await liveCompletions()) c.taskId};
    return [
      for (final t in await liveTasks())
        if (t.repeatKind != RepeatKind.loose && !(t.repeatKind == RepeatKind.once && ticked.contains(t.id))) t,
    ];
  }

  Future<(BathTick, String?)> _dueOn(String day, Task task) async {
    final ticks = [
      for (final c in await liveCompletions())
        if (c.taskId == task.id) c.localDay,
    ];
    if (ticks.contains(day)) return (BathTick.already, null);
    final shifts = (await aways())[task.id] ?? const <Away>[];
    DueInfo on(String d) => dueInfo(rule: ruleOf(task), start: task.startDay, day: d, done: ticks, aways: shifts);
    final now = on(day);
    if (now.due == DueState.open) return (BathTick.ticked, null);
    if (now.putAway) return (BathTick.notDue, null);
    // nextDay nennt das Wochenziel nie, damit nur einen verschobenen Tag
    if (task.repeatKind == RepeatKind.perWeek && now.nextDay == null && task.startDay.compareTo(day) <= 0) {
      return (BathTick.weekDone, null);
    }
    // der größte Abstand sind 90 Tage
    for (var d = nextDay(day), i = 0; i < 90; d = nextDay(d), i++) {
      if (on(d).due == DueState.open) return (BathTick.later, d);
    }
    return (BathTick.notDue, null);
  }

  Future<BathDone> finishBath(BathLength length) => transaction(() async {
    final p = await prefs();
    final day = await today();
    final now = DateTime.now();
    final round = newId();
    await into(bathRounds)
        .insert(BathRoundsCompanion.insert(id: round, day: day, length: length, doneAt: now, updatedAt: now));

    final task = (await bathTasks()).where((t) => t.id == p.bathTaskId).firstOrNull;
    final (tick, next) = task == null ? (BathTick.none, null) : await _dueOn(day, task);
    if (tick == BathTick.ticked) await complete(task!.id, day, p.timeZone);
    return (
      tick: tick,
      task: task?.title ?? '',
      day: day,
      next: next,
      undo: () => transaction(() async {
        final gone = DateTime.now();
        await (update(
          bathRounds,
        )..where((r) => r.id.equals(round))).write(BathRoundsCompanion(deletedAt: Value(gone), updatedAt: Value(gone)));
        if (tick == BathTick.ticked) await undo(task!.id, day);
      }),
    );
  });

  Future<Barber> barber(String today) async {
    final p = await prefs();
    DateTime? booked;
    String? past;
    // „Termine“ aus heißt, dass auch keine Termine erwähnt werden
    if (p.apptsOn) {
      for (final a in await liveAppointments()) {
        if (!a.title.toLowerCase().contains('friseur')) continue;
        final day = appDayOf(a.at, p.dayStartMin);
        if (day.compareTo(today) < 0) {
          past = day;
        } else if (day.compareTo(p.barberDay ?? '') > 0) {
          booked ??= a.at;
        }
      }
    }
    final care = barberCare(
      last: p.barberDay,
      everyWeeks: p.barberWeeks,
      past: past,
      asked: p.barberAsked,
      booked: booked == null ? null : appDayOf(booked, p.dayStartMin),
      today: today,
    );
    final quiet = care.kind == CareKind.due && (p.barberQuiet ?? '').compareTo(today) > 0 ? p.barberQuiet : null;
    return (care: care, last: p.barberDay, weeks: p.barberWeeks, at: booked, quiet: quiet);
  }

  Future<Future<void> Function()> saveBarber(SettingsCompanion change) async {
    final before = await prefs();
    // nach einem Besuch zählt der neue Abstand, nicht mehr „Gerade nicht“
    await savePrefs(change.barberDay.present ? change.copyWith(barberQuiet: const Value(null)) : change);
    return () => savePrefs(
      SettingsCompanion(
        barberDay: Value(before.barberDay),
        barberAsked: Value(before.barberAsked),
        barberQuiet: Value(before.barberQuiet),
      ),
    );
  }
}
