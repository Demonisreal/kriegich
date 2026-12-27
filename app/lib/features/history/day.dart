import 'package:drift/drift.dart' show BooleanExpressionOperators;

import '../../data/db.dart';
import '../../data/late.dart';
import '../../src/rust/api/late.dart';
import '../../src/rust/api/motivation.dart';
import '../meds/as_needed.dart' show rootOf;
import '../tasks/labels.dart' show clock, wakeSlot;
import '../today/today.dart' show daysBefore, motivationInput, nextDay, sinceDayStart;
import 'evening_check.dart' show eveningOn;

typedef OpenMed = ({Med med, String dose, int slot, double amount, List<String> today});
typedef TakenMed = ({IntakeRow row, Med med, String dose});

class DayView {
  const DayView({
    required this.day,
    required this.today,
    required this.first,
    required this.prefs,
    required this.statuses,
    required this.small,
    required this.tokens,
    required this.done,
    required this.taken,
    required this.openTasks,
    required this.openMeds,
    required this.checkOpen,
  });

  final String day;
  final String today;
  final String first;
  final Setting prefs;
  // von first bis today
  final List<DayStatus> statuses;
  // an dem Tag galt die kleinere Ansicht
  final bool small;
  final int tokens;
  final List<(Completion, Task)> done;
  final List<TakenMed> taken;
  // nur gestern, davor bleibt offen, was offen war
  final List<Task> openTasks;
  final List<OpenMed> openMeds;
  final bool checkOpen;

  DayStatus? get status => statuses.elementAtOrNull(_daysFrom(first, day));

  bool get restToday => statuses.last == DayStatus.rest;

  bool get isYesterday => day == daysBefore(today, 1);

  bool get hasOpen => openTasks.isNotEmpty || openMeds.isNotEmpty;

  // an so einem Tag steht das Offene nicht gleich als Liste da
  bool get quiet => small || status == DayStatus.rest || status == DayStatus.pause;

  List<String> rescuedSince(DayView was) => [
    for (final (i, status) in was.statuses.indexed)
      if (status != DayStatus.rescued && statuses[i] == DayStatus.rescued) daysBefore(first, -i),
  ];

  // Haken von gestern selbst bleiben, nur heute Nachgetragenes geht hier wieder weg
  bool isLate(Completion c) => isYesterday && enteredLater(c, prefs.dayStartMin);
}

// null vor dem ersten Tag mit der App
Future<DayView?> loadDay(AppDb db, String day) async {
  final (today, prefs, tasks, done, input, meds, rows, changes, medsOn, checkOpen) = await db.transaction(() async {
    final today = await db.today();
    final prefs = await db.prefs();
    final tasks = await db.allTasks();
    final done = await db.liveCompletions();
    return (
      today,
      prefs,
      tasks,
      done,
      await motivationInput(db, today, tasks: tasks, completions: done),
      {for (final m in await db.select(db.meds).get()) m.id: m},
      await (db.select(db.intakes)..where((t) => t.deletedAt.isNull() & t.localDay.isIn([day, today]))).get(),
      await db.doseChangesBetween(nextDay(day), '9999'),
      await db.medsOn(day),
      eveningOn(prefs) && day == daysBefore(today, 1) && !await db.dayEntered(day),
    );
  });
  if (input == null || day.compareTo(input.firstDay) < 0 || day.compareTo(today) > 0) return null;

  final statuses = await dayStatuses(input: input);
  final stand = await standing(input: input);
  final yesterday = day == daysBefore(today, 1);
  final ticks = [
    for (final c in done)
      if (c.localDay == day) c,
  ]..sort((a, b) => a.doneAt.compareTo(b.doneAt));
  final byId = {for (final t in tasks) t.id: t};
  final start = prefs.dayStartMin;
  int order(int slot) => slot == wakeSlot ? -1 : sinceDayStart(slot, start);
  String doseOf(Med m) => changes.where((c) => c.medId == m.id).firstOrNull?.fromDose ?? m.dose;
  List<String> times(Med m) => [
    for (final t in rows)
      if (t.localDay == today && t.timeKnown && rootOf(meds[t.medId]!, meds) == rootOf(m, meds))
        if (t.takenAt.toLocal() case final at) clock(at.hour * 60 + at.minute),
  ]..sort();

  return DayView(
    day: day,
    today: today,
    first: input.firstDay,
    prefs: prefs,
    statuses: statuses,
    small: input.small.contains(day),
    tokens: stand.tokens,
    done: [for (final c in ticks) (c, byId[c.taskId]!)],
    taken: medsOn
        ? ([
            for (final t in rows)
              if (t.localDay == day) (row: t, med: meds[t.medId]!, dose: doseOf(meds[t.medId]!)),
          ]..sort((a, b) => order(a.row.slotMin).compareTo(order(b.row.slotMin))))
        : const [],
    openTasks: [
      if (yesterday)
        for (final (i, t) in tasks.indexed)
          if (openYesterday(task: input.tasks[i], day: day)) t,
    ],
    openMeds: [
      if (yesterday)
        for (final m in input.meds)
          for (final slot in lateSlots(med: m, medsOn: input.medsOn, day: day, dayStartMin: start))
            (
              med: meds[m.id]!,
              dose: doseOf(meds[m.id]!),
              slot: slot,
              amount: piecesAt(med: m, day: day, slotMin: slot),
              today: times(meds[m.id]!),
            ),
    ]..sort((a, b) => order(a.slot).compareTo(order(b.slot))),
    checkOpen: checkOpen,
  );
}

int _daysFrom(String first, String day) =>
    DateTime.parse('${day}T00:00:00Z').difference(DateTime.parse('${first}T00:00:00Z')).inDays;

// ab dem ersten Tag bis heute, null ohne ersten Tag
Future<(List<DayStatus>, String)?> loadStatuses(AppDb db) async {
  final (today, input) = await db.transaction(() async {
    final today = await db.today();
    return (today, await motivationInput(db, today));
  });
  return input == null ? null : (await dayStatuses(input: input), today);
}
