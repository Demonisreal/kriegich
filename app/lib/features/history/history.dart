import 'package:flutter/foundation.dart';

import '../../data/db.dart';
import '../../data/late.dart';
import '../../data/naps.dart';
import '../../data/signs.dart';
import '../../src/rust/api/stats.dart';
import '../../src/rust/api/therapy.dart';
import '../therapy/ratings.dart' show ratingFacts;
import '../today/today.dart';

enum HistoryRange { week, month, quarter, all }

String fromFor(HistoryRange range, String today, String firstDay) => switch (range) {
  HistoryRange.week => daysBefore(today, 7),
  HistoryRange.month => daysBefore(today, 30),
  HistoryRange.quarter => daysBefore(today, 90),
  HistoryRange.all => firstDay,
};

class History {
  History({
    required this.stats,
    required this.therapy,
    required this.moods,
    required this.sleep,
    required this.napped,
    required this.titles,
    required this.meds,
    required this.doses,
    required this.prefs,
    required this.medsOn,
    required this.from,
    required this.today,
    required this.anxiety,
    required this.activityNames,
    required this.weights,
  });

  final Stats stats;
  final Therapy therapy;
  // nur der Zeitraum, für die Kurve je Tag
  final List<Mood> moods;
  final List<SleepRow> sleep;
  // Tage seit dem ersten, an denen zur Nacht Nickerchen kommen
  final List<String> napped;
  // Aufgaben, auch gelöschte
  final Map<String, String> titles;
  // auch abgesetzte
  final Map<String, Med> meds;
  // seit dem ersten Tag, eine Überlappung kann vor dem Zeitraum liegen
  final Map<String, DoseChange> doses;
  final Setting prefs;
  final bool medsOn;
  // nicht vor dem ersten Tag, so rechnet auch Rust
  final String from;
  final String today;
  // Einträge im Zeitraum, neueste zuerst
  final List<AnxietyRow> anxiety;
  final Map<String, String> activityNames;
  // nur der Zeitraum, nach Tag aufsteigend
  final List<Weight> weights;
}

Future<StatsInput?> statsInput(AppDb db, String today, String from) async {
  final completions = await db.liveCompletions();
  final tasks = await db.allTasks();
  final input = await motivationInput(db, today, completions: completions, tasks: tasks);
  if (input == null) return null;

  final start = (await db.prefs()).dayStartMin;
  final doneAt = <String, List<DoneAt>>{};
  for (final c in completions) {
    doneAt
        .putIfAbsent(c.taskId, () => [])
        .add(
          DoneAt(
            day: c.localDay,
            atMs: c.doneAt.millisecondsSinceEpoch,
            timeZone: c.timeZone,
            enteredLater: enteredLater(c, start),
          ),
        );
  }

  final moods = await db.moodsBetween(input.firstDay, today);
  final eaten = {for (final a in await db.appetiteBetween(input.firstDay, today)) a.day: a.level};
  final weighed = {for (final w in await db.weightsBetween(input.firstDay, today)) w.day: w.weightG};

  return StatsInput(
    small: await db.smallDays(),
    firstDay: input.firstDay,
    today: today,
    from: from,
    tasks: [
      for (final (i, t) in tasks.indexed)
        StatTask(id: t.id, facts: input.tasks[i], doneAt: doneAt[t.id] ?? const [], homework: t.homework),
    ],
    goals: input.goals,
    goalDays: input.goalDays,
    auto: input.auto,
    events: input.events,
    meds: input.meds,
    medsOn: input.medsOn,
    moods: [
      // „aufgedreht“ allein ist kein Tag mit Stimmung
      for (final m in moods)
        if (m.mood != null || m.drive != null || m.word != null)
          MoodDay(day: m.day, mood: m.mood, drive: m.drive, word: m.word),
    ],
    sleep: [
      // nur Nickerchen heißt meist, dass die Uhr nachts nicht am Arm war
      for (final s in await db.sleptBetween(input.firstDay, today))
        if (s.night case final night?)
          SleepDay(day: s.day, minutes: s.minutes, latencyMin: night.latencyMin, rested: night.rested),
    ],
    anxiety: [
      for (final a in await db.anxietyBetween(input.firstDay, today))
        AnxietyFact(
          day: a.day,
          atMs: a.at.millisecondsSinceEpoch,
          strength: a.strength,
          minutes: a.minutes,
          trigger: a.trigger,
          helped: a.helped,
          after: a.after,
        ),
    ],
    activities: [
      for (final a in await db.activityLogBetween(input.firstDay, today))
        ActivityFact(activityId: a.activityId, day: a.day, before: a.before, after: a.after),
    ],
    sideEffects: [
      for (final e in await db.sideEffectsBetween(input.firstDay, today))
        SideEffectFact(id: e.id, medId: e.medId, day: e.day),
    ],
    doseChanges: [for (final c in await db.doseChangesBetween(input.firstDay, today)) doseFact(c)],
    medDoses: [for (final m in await db.select(db.meds).get()) MedDose(medId: m.id, dose: m.dose)],
    consumption: [
      for (final c in await db.consumptionBetween(input.firstDay, today))
        ConsumptionFact(day: c.day, kind: c.kind, amount: c.amount),
    ],
    symptoms: [
      for (final c in await db.symptomsBetween(input.firstDay, today))
        SymptomFact(day: c.day, kind: c.kind, strength: c.strength),
    ],
    body: [
      for (final day in {...eaten.keys, ...weighed.keys})
        BodyFact(day: day, appetite: eaten[day], weightG: weighed[day]),
    ],
    elevated: [
      for (final m in moods)
        if (m.elevated case final yes?) ElevatedFact(day: m.day, yes: yes),
    ],
    tension: [for (final t in await db.tensionBetween(input.firstDay, today)) TensionFact(day: t.day, value: t.value)],
    diary: [
      for (final card in await db.diaryCardsBetween(input.firstDay, today))
        if (diaryOf(card) case final entry)
          DiaryFact(
            day: card.day,
            values: [for (final MapEntry(:key, :value) in entry.values.entries) (key, value)],
            acted: [...entry.acted],
          ),
    ],
    ratings: await ratingFacts(db, input.firstDay, today),
    taskNotes: [
      for (final n in await db.taskNotesBetween(input.firstDay, today)) TaskNoteFact(taskId: n.taskId, day: n.day),
    ],
  );
}

Future<History?> loadHistory(AppDb db, String today, HistoryRange range) async {
  final watch = Stopwatch()..start();
  final loaded = await db.transaction(() async {
    final first = await db.firstDay();
    if (first == null) return null;
    final from = fromFor(range, today, first);
    final input = await statsInput(db, today, from);
    if (input == null) return null;
    final shown = from.compareTo(first) < 0 ? first : from;
    return (
      input,
      shown,
      await db.moodsBetween(shown, today),
      await db.sleptBetween(first, today),
      {for (final t in await db.allTasks()) t.id: t.title},
      {for (final m in await db.select(db.meds).get()) m.id: m},
      {for (final c in await db.doseChangesBetween(first, today)) c.id: c},
      await db.prefs(),
      await db.medsOn(today),
      await db.anxietyBetween(shown, today),
      await db.activityNames(),
      await db.weightsBetween(shown, today),
    );
  });
  if (loaded == null) return null;
  final (input, from, moods, slept, titles, meds, doses, prefs, medsOn, anxiety, activityNames, weights) = loaded;

  final (numbers, windows) = await (stats(input: input), therapy(input: input, to: today)).wait;
  if (kDebugMode) debugPrint('Verlauf ${range.name}: ${watch.elapsedMilliseconds} ms');
  return History(
    stats: numbers,
    therapy: windows,
    moods: moods,
    sleep: [
      for (final s in slept)
        if (s.day.compareTo(from) >= 0) ?s.night,
    ],
    napped: nappedDays(slept),
    titles: titles,
    meds: meds,
    doses: doses,
    prefs: prefs,
    medsOn: medsOn,
    from: from,
    today: today,
    anxiety: anxiety.reversed.toList(),
    activityNames: activityNames,
    weights: weights,
  );
}
