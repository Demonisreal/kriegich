import 'dart:math';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show TodayTask;
import '../src/rust/api/late.dart' show daySpan;
import '../src/rust/api/tasks.dart' show RepeatKind;
import '../work/work.dart' show DoneRound, RoundChoice;
import 'db.dart';
import 'health.dart' show Undo;
import 'proofs.dart';

extension FocusDb on AppDb {
  // ohne id: Value(1) beim Schreiben zählt SQLite weiter, eine zweite Zeile hielte sonst das Planen auf
  Future<FocusRun?> focusRun() =>
      (select(focusRuns)..where((r) => r.id.equals(1) & r.gapMin.isNull())).getSingleOrNull();

  Future<FocusRun?> photoRun() =>
      (select(focusRuns)..where((r) => r.id.equals(1) & r.gapMin.isNotNull())).getSingleOrNull();

  // liest die Zeile selbst nicht, eine kaputte zählt mit
  Future<bool> _running({required bool photos}) async {
    final some = selectOnly(focusRuns)
      ..addColumns([focusRuns.id])
      ..where(focusRuns.id.equals(1) & (photos ? focusRuns.gapMin.isNotNull() : focusRuns.gapMin.isNull()));
    return await some.getSingleOrNull() != null;
  }

  Future<bool> photoRunning() => _running(photos: true);

  Future<bool> timerRunning() => _running(photos: false);

  Future<void> startFocus(TodayTask t, {Subtask? lastStep, required String day, required DateTime now}) {
    final minutes = t.task.timerMin ?? 10;
    return transaction(() async {
      if (await photoRunning()) throw StateError('Es läuft schon eine Aufräum-Runde');
      await into(focusRuns).insertOnConflictUpdate(
        FocusRunsCompanion.insert(
          id: const Value(1),
          taskId: Value(t.task.id),
          stepId: Value(lastStep?.id),
          stepPeriod: Value(lastStep == null ? null : t.period),
          localDay: day,
          startedAt: now,
          endsAt: now.add(Duration(minutes: minutes)),
          minutes: minutes,
        ),
      );
    });
  }

  Future<void> stopFocus() => (delete(focusRuns)..where((r) => r.gapMin.isNull())).go();

  // löst eine beendete Runde ab, deren Ergebnis noch dasteht
  Future<void> savePhotoRun(
    String runId,
    RoundChoice chosen, {
    String? taskId,
    required String day,
    required DateTime now,
  }) => transaction(() async {
    if (await timerRunning()) throw StateError('Es läuft schon ein Timer');
    final startAt = now.add(Duration(minutes: chosen.leadMin));
    await _putPhotoRun(
      FocusRunsCompanion.insert(
        id: const Value(1),
        taskId: Value(taskId),
        localDay: day,
        startedAt: now,
        endsAt: startAt.add(Duration(minutes: chosen.minutes)),
        minutes: chosen.minutes,
        startAt: Value(startAt),
        gapMin: Value(chosen.gapMin),
        runId: Value(runId),
      ),
    );
  });

  Future<void> _putPhotoRun(Insertable<FocusRun> run) => into(focusRuns).insert(run, mode: InsertMode.insertOrReplace);

  Future<void> undoPhotoRun(String runId, FocusRun? before) => transaction(() async {
    await (delete(focusRuns)..where((r) => r.runId.equals(runId))).go();
    if (before != null) await _putPhotoRun(before);
  });

  Future<void> sweepPhotoRuns(Set<String> known) =>
      (delete(focusRuns)..where((r) => r.gapMin.isNotNull() & (r.runId.isNull() | r.runId.isNotIn(known)))).go();

  // null: gelöscht oder schon abgehakt
  Future<Task?> _openTask(FocusRun run) async {
    final taskId = run.taskId;
    if (taskId == null) return null;
    final task = await (select(tasks)..where((t) => t.id.equals(taskId) & t.deletedAt.isNull())).getSingleOrNull();
    // eine einmalige ist auch mit einem Haken von einem anderen Tag erledigt
    final once = task?.repeatKind == RepeatKind.once;
    final ticks = select(completions)
      ..where((c) => c.taskId.equals(taskId) & c.deletedAt.isNull())
      ..where((c) => once ? const Constant(true) : c.localDay.equals(run.localDay));
    return (await ticks.get()).isEmpty ? task : null;
  }

  // liegt das Ende schon hinter der Tagesgrenze, gehört der Haken noch auf den Tag davor
  Future<DateTime> _within(String day, DateTime at, String zone) async {
    final (_, end) = daySpan(day: day, timeZone: zone, dayStartMin: (await prefs()).dayStartMin);
    return DateTime.fromMillisecondsSinceEpoch(min(at.millisecondsSinceEpoch, end.toInt() - 1000));
  }

  // die Aufgabe dieser Runde, solange sie noch abzuhaken ist
  Future<Task?> roundTask(String runId) async {
    final run = await photoRun();
    return run == null || run.runId != runId ? null : _openTask(run);
  }

  // null: in der Zwischenzeit gelöscht oder abgehakt
  Future<Undo?> tickRound(DoneRound done, String zone, ProofDraft proof) => transaction(() async {
    final task = await roundTask(done.id);
    if (task == null) return null;
    final day = (await photoRun())!.localDay;
    await complete(task.id, day, zone, proof: proof, doneAt: await _within(day, done.endedAt, zone));
    return () => undo(task.id, day);
  });

  Future<({String title, Undo undo})?> finishFocus(DateTime now, String zone, {bool early = false}) =>
      transaction(() async {
        final run = await focusRun();
        if (run?.taskId == null) return null;
        final task = await _openTask(run!);
        if (task == null) {
          await stopFocus();
          return null;
        }
        final over = !run.endsAt.isAfter(now);
        if (!over && !early) return null;
        if (run.stepId case final step?) await markStep(step, run.stepPeriod);
        await complete(
          task.id,
          run.localDay,
          zone,
          proof: over ? ProofDraft.timer(run.minutes) : ProofDraft.none,
          doneAt: await _within(run.localDay, over ? run.endsAt : now, zone),
        );
        return (
          title: task.title,
          undo: () => transaction(() async {
            await undo(task.id, run.localDay);
            if (run.stepId case final step?) await markStep(step, null);
          }),
        );
      });
}
