import 'package:drift/drift.dart';

import '../calendar/calendar.dart' show dayStart;
import '../features/tasks/labels.dart' show daysFrom;
import '../features/today/today.dart' show daysBefore, nextDay;
import '../src/rust/api/pulse.dart';
import '../src/rust/api/tag.dart' show dayAt;
import 'db.dart';
import 'money.dart' show realDay;
import 'naps.dart';
import 'pulse_tables.dart' show WorkoutKind;

const _hourMs = 3600000;

MoveFact moveFact(WorkoutRow w) => MoveFact(
  id: w.id,
  day: w.day,
  startMs: w.startAt.millisecondsSinceEpoch,
  endMs: w.endAt.millisecondsSinceEpoch,
  kind: MoveKind.values.byName(w.kind.name),
  off: w.deletedAt != null,
);

List<PulseNight> pulseNights(Iterable<SleptDay> slept) => [
  for (final s in slept)
    if (s.night case SleepRow(:final bedAt?, :final upAt?))
      PulseNight(day: s.day, bedAtMs: bedAt.millisecondsSinceEpoch, upAtMs: upAt.millisecondsSinceEpoch),
];

extension PulseDb on AppDb {
  // Puls und Sauerstoff stehen nicht in entries, sonst lüde jedes Lesen auch „Heute“ neu
  Stream<void> get pulseChanges => tableUpdates(TableUpdateQuery.onAllTables([pulseHours, oxygenNights]));

  Future<List<HourBeat>> pulseBetween(int fromMs, int toMs) async => [
    for (final h in await (select(
      pulseHours,
    )..where((h) => h.hour.isBetweenValues(fromMs ~/ _hourMs, toMs ~/ _hourMs))).get())
      HourBeat(hour: h.hour, bpm: h.bpm),
  ];

  Future<bool> anyPulse() async => await (select(pulseHours)..limit(1)).getSingleOrNull() != null;

  Future<bool> anyOxygen() async => await (select(oxygenNights)..limit(1)).getSingleOrNull() != null;

  // auch eins mit „Zählt nicht“ ist angekommen
  Future<bool> anyWorkout() async => (await _moves(const Constant(true))).isNotEmpty;

  Future<void> savePulse(List<HourBeat> hours) => batch(
    (b) => b.insertAllOnConflictUpdate(pulseHours, [for (final h in hours) PulseHour(hour: h.hour, bpm: h.bpm)]),
  );

  // der Stand zu nowMs mit so vielen Tagen davor, wie period() braucht
  Future<WornPulse> wornPulse(int nowMs, {int days = 30}) async {
    final Setting(:timeZone, :dayStartMin) = await prefs();
    final today = dayAt(atMs: nowMs, timeZone: timeZone, dayStartMin: dayStartMin);
    final slept = await sleptBetween(daysBefore(today, days + 1), today);
    return WornPulse(
      hours: await pulseBetween(nowMs - (days + 2) * 24 * _hourMs, nowMs),
      nights: pulseNights(slept),
      naps: [
        for (final s in slept)
          for (final n in s.naps)
            PulseSpan(fromMs: n.startAt.millisecondsSinceEpoch, toMs: n.endAt.millisecondsSinceEpoch),
      ],
      nowMs: nowMs,
      timeZone: timeZone,
      dayStartMin: dayStartMin,
    );
  }

  // für das PDF; null auch, wenn Mika die Zahlen ausgeblendet hat
  Future<UsualBeat?> beatAsleep(String from, String to) async {
    final Setting(:pulseOn, :pulseShown, :dayStartMin) = await prefs();
    if (!pulseOn || !pulseShown) return null;
    // period() endet am Tag vor nowMs
    final after = dayStart(nextDay(to), dayStartMin).add(const Duration(hours: 12)).millisecondsSinceEpoch;
    final days = daysFrom(from, to) + 1;
    return (await wornPulse(after, days: days)).period(days: days).asleep;
  }

  Future<List<NightPercent>> oxygenBetween(String from, String to) async => [
    for (final n in await (select(oxygenNights)..where((n) => n.day.isBetweenValues(from, to))).get())
      NightPercent(day: n.day, percent: n.percent),
  ];

  Future<void> saveOxygen(List<NightPercent> nights) => batch(
    (b) => b.insertAllOnConflictUpdate(oxygenNights, [
      for (final n in nights) OxygenNight(day: n.day, percent: n.percent),
    ]),
  );

  // auch die mit „Zählt nicht“, das letzte zuerst
  Future<List<WorkoutRow>> workoutsSince(String day) => _moves(workouts.day.isBiggerOrEqualValue(day));

  Future<WorkoutRow?> lastWorkout() async => (await _moves(workouts.deletedAt.isNull())).firstOrNull;

  // eine kaputte Sicherung bringt auch Tage und Zeiten mit, die niemand lesen kann
  Future<List<WorkoutRow>> _moves(Expression<bool> which) async {
    final rows =
        await (selectOnly(workouts)
              ..addColumns(workouts.$columns)
              ..where(which)
              ..orderBy([OrderingTerm.desc(workouts.startAt)]))
            .get();
    return [for (final row in rows) ?_moveOf(row.rawData)];
  }

  WorkoutRow? _moveOf(QueryRow row) {
    if (realDay(row.read('workouts.day')) == null) return null;
    // drift wirft bei einer Art aus einer neueren Fassung; in der Zeile bleibt ihr Name
    final kind = WorkoutKind.values.asNameMap()[row.read<String>('workouts.kind')] ?? WorkoutKind.other;
    try {
      return workouts.map({...row.data, 'workouts.kind': kind.name}, tablePrefix: 'workouts');
    } on FormatException {
      return null;
    }
  }

  // gibt die Kennungen der neuen und geänderten zurück
  Future<List<String>> saveMoves(MoveChanges found) => transaction(() async {
    if (found.gone.isNotEmpty) await (delete(workouts)..where((w) => w.id.isIn(found.gone))).go();
    final ids = <String>[];
    for (final m in found.write) {
      final id = m.id ?? newId();
      ids.add(id);
      final fresh = WorkoutsCompanion(
        day: Value(m.day),
        startAt: Value(DateTime.fromMillisecondsSinceEpoch(m.startMs)),
        endAt: Value(DateTime.fromMillisecondsSinceEpoch(m.endMs)),
        kind: Value(WorkoutKind.values.byName(m.kind.name)),
      );
      if (m.id != null) {
        await (update(workouts)..where((w) => w.id.equals(id))).write(fresh);
      } else {
        await into(workouts).insert(fresh.copyWith(id: Value(id), deletedAt: Value(m.off ? DateTime.now() : null)));
      }
    }
    return ids;
  });

  Future<void> saveWorkoutBeats(Map<String, int> beats) => batch((b) {
    for (final MapEntry(key: id, value: bpm) in beats.entries) {
      b.update(workouts, WorkoutsCompanion(bpm: Value(bpm)), where: (w) => w.id.equals(id));
    }
  });

  Future<void> countWorkout(String id, bool counts) => (update(
    workouts,
  )..where((w) => w.id.equals(id))).write(WorkoutsCompanion(deletedAt: Value(counts ? null : DateTime.now())));
}
