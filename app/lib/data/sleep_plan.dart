import 'dart:convert';

import 'package:drift/drift.dart';

import '../src/rust/api/sleep_plan.dart';
import '../src/rust/api/tag.dart' show dayAt;
import '../src/rust/api/wake.dart' show WakeSlot;
import '../wake/wake.dart' show wakeAlarm;
import 'db.dart';

PlanNight planNight(SleepRow s) => PlanNight(
  day: s.day,
  bedAtMs: s.bedAt?.millisecondsSinceEpoch,
  upAtMs: s.upAt?.millisecondsSinceEpoch,
  // ohne Einschlafdauer wäre die ganze Zeit im Bett geschlafen, da weiß es die Uhr besser
  slept: s.latencyMin == null ? s.watchMin ?? s.minutes : s.minutes,
  own: s.timesOwn,
  diary: s.source == SleepSource.diary,
  watch: s.watchMin != null,
  latency: s.latencyMin,
  awake: s.awakeMin,
  rested: s.rested,
);

extension SleepPlanRows on SleepProgram {
  List<String> get ruleList => (jsonDecode(rules) as List).cast();

  // PraxisReason.name auf den Tag von „Gelesen“
  Map<String, String> get quietDays => (jsonDecode(quiet) as Map).cast();
}

extension SleepPlanDb on AppDb {
  Future<SleepProgram?> runningProgram() =>
      (select(sleepPrograms)..where((p) => p.endedDay.isNull() & p.deletedAt.isNull())).getSingleOrNull();

  // auch ein beendetes, daran hängt, was schon gelesen ist
  Future<SleepProgram?> latestProgram() =>
      (select(sleepPrograms)
            ..where((p) => p.deletedAt.isNull())
            ..orderBy([(p) => OrderingTerm.desc(p.startDay), (p) => OrderingTerm.desc(p.id)])
            ..limit(1))
          .getSingleOrNull();

  // auch von gelöschten, die Untergrenze sinkt nie
  Future<List<int>> sleepFloors() async => [for (final p in await select(sleepPrograms).get()) p.floorMin];

  // was in den sieben Tagen ab monday lief, bei zweien das neuere
  Future<SleepProgram?> programIn(String monday, String sunday) =>
      (select(sleepPrograms)
            ..where(
              (p) =>
                  p.deletedAt.isNull() &
                  p.startDay.isSmallerOrEqualValue(sunday) &
                  (p.endedDay.isNull() | p.endedDay.isBiggerOrEqualValue(monday)),
            )
            ..orderBy([(p) => OrderingTerm.desc(p.startDay), (p) => OrderingTerm.desc(p.updatedAt)])
            ..limit(1))
          .getSingleOrNull();

  Future<String> startProgram({
    required String day,
    required String until,
    required int up,
    required int floor,
    required List<String> rules,
    Map<String, String> quiet = const {},
  }) async {
    final id = newId();
    await into(sleepPrograms).insert(
      SleepProgramsCompanion.insert(
        id: id,
        startDay: day,
        untilDay: until,
        upMin: up,
        floorMin: floor,
        rules: Value(jsonEncode(rules)),
        quiet: Value(jsonEncode(quiet)),
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  Future<void> dropProgram(String id) => _writeProgram(id, SleepProgramsCompanion(deletedAt: Value(DateTime.now())));

  // null: läuft weiter
  Future<void> endProgram(String id, String? day) => _writeProgram(id, SleepProgramsCompanion(endedDay: Value(day)));

  Future<void> setProgramUntil(String id, String until) =>
      _writeProgram(id, SleepProgramsCompanion(untilDay: Value(until)));

  Future<void> setSleepRules(String id, List<String> rules) =>
      _writeProgram(id, SleepProgramsCompanion(rules: Value(jsonEncode(rules))));

  Future<void> setQuiet(String id, Map<String, String> quiet) =>
      _writeProgram(id, SleepProgramsCompanion(quiet: Value(jsonEncode(quiet))));

  // silent sind Termine, die der Wecker auslässt
  Future<SleepMorning> nextMorning(
    SleepProgram p,
    Setting prefs,
    DateTime now, {
    List<WakeSlot> silent = const [],
  }) async {
    final at = now.millisecondsSinceEpoch;
    return sleepMorning(
      up: p.upMin,
      floor: p.floorMin,
      alarms: [
        if (prefs.wakeOn)
          for (final a in await liveAlarms()) wakeAlarm(a),
      ],
      silent: silent,
      nowMs: at,
      today: dayAt(atMs: at, timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin),
      timeZone: prefs.timeZone,
    );
  }

  Future<void> _writeProgram(String id, SleepProgramsCompanion change) =>
      (update(sleepPrograms)..where((p) => p.id.equals(id))).write(change.copyWith(updatedAt: Value(DateTime.now())));
}
