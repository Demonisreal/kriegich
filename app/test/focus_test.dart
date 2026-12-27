import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/data/late.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const day = '2026-12-23';
const zone = 'Europe/Berlin';
// 14:00 in Berlin
final start = DateTime.utc(2026, 12, 23, 13);

void main() {
  late AppDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    for (final (id, title, minutes) in [('a', 'Rausgehen', 25), ('b', 'Lüften', null)]) {
      await db
          .into(db.tasks)
          .insert(
            TasksCompanion.insert(
              id: id,
              title: title,
              repeatKind: RepeatKind.daily,
              startDay: '2026-12-01',
              timerMin: Value(minutes),
              updatedAt: DateTime(2026, 12),
            ),
          );
    }
    await db
        .into(db.subtasks)
        .insert(
          SubtasksCompanion.insert(id: 's', taskId: 'a', title: 'Schuhe', position: 0, updatedAt: DateTime(2026, 12)),
        );
  });
  tearDown(() => db.close());

  Future<TodayTask> open(String id) async {
    final today = await loadToday(db, day, now: () => start);
    return today.open.firstWhere((t) => t.task.id == id);
  }

  Future<Completion?> tick([String task = 'a']) =>
      (db.select(db.completions)..where((c) => c.taskId.equals(task) & c.deletedAt.isNull())).getSingleOrNull();
  Future<String?> step() async => (await db.steps(taskId: 'a')).single.donePeriod;
  Future<int> runs() async => (await db.select(db.focusRuns).get()).length;
  DateTime after(int minutes) => start.add(Duration(minutes: minutes));

  test('eine neue Sitzung löst die alte ab, ohne Teilschritt und ohne eigene Zeit zehn Minuten', () async {
    final a = await open('a');
    await db.startFocus(a, lastStep: a.steps.single, day: day, now: start);
    var run = (await db.focusRun())!;
    expect((run.taskId, run.minutes, run.stepId, run.stepPeriod), ('a', 25, 's', a.period));
    expect(run.endsAt.isAtSameMomentAs(after(25)), isTrue);
    await db.startFocus(await open('b'), day: day, now: after(1));
    run = (await db.focusRun())!;
    expect((run.taskId, run.minutes, run.stepId, run.stepPeriod, run.localDay), ('b', 10, null, null, day));
    expect(await runs(), 1);
    await db.stopFocus();
    expect((await db.focusRun(), await tick(), await tick('b')), (null, null, null));
  });

  test('nach dem Ende abgehakt mit Timer und dem Ende als Zeitpunkt, der Teilschritt auch, und nur einmal', () async {
    final a = await open('a');
    await db.startFocus(a, lastStep: a.steps.single, day: day, now: start);
    expect(await db.finishFocus(after(24), zone), isNull);
    expect((await runs(), await tick(), await step()), (1, null, null));
    final done = await db.finishFocus(after(300), zone);
    final row = (await tick())!;
    expect((done!.title, row.proofType, row.localDay, row.timeZone), ('Rausgehen', Proof.timer, day, zone));
    expect(row.doneAt.isAtSameMomentAs(after(25)), isTrue);
    expect((await db.proofsOf('a')).single.minutes, 25);
    expect((await step(), await runs()), (a.period, 0));
    expect(await db.finishFocus(after(301), zone), isNull);
    await done.undo();
    expect((await tick(), await step(), await runs()), (null, null, 0));
    expect(await db.proofsOf('a'), isEmpty);
  });

  test('früher fertig: abgehakt ohne Nachweis und mit jetzt', () async {
    await db.startFocus(await open('b'), day: day, now: start);
    expect((await db.finishFocus(after(4), zone, early: true))!.title, 'Lüften');
    final row = (await tick('b'))!;
    expect((row.proofType, row.doneAt.isAtSameMomentAs(after(4)), await runs()), (Proof.none, true, 0));
    expect(await db.proofsOf('b'), isEmpty);
  });

  test('„Jetzt abhaken“ genau zum Ende zählt mit Timer', () async {
    await db.startFocus(await open('b'), day: day, now: start);
    await db.finishFocus(after(10), zone, early: true);
    expect((await tick('b'))!.proofType, Proof.timer);
  });

  test('über die Tagesgrenze: der Tag der Sitzung zählt, auch früher abgehakt, und nicht als nachgetragen', () async {
    // 03:55 in Berlin, der App-Tag endet um 04:00
    final late = DateTime.utc(2026, 12, 24, 2, 55);
    for (final (minutes, early) in [(300, false), (7, true)]) {
      await db.startFocus(await open('b'), day: day, now: late);
      final done = await db.finishFocus(late.add(Duration(minutes: minutes)), zone, early: early);
      final row = (await tick('b'))!;
      expect((row.localDay, enteredLater(row, 240)), (day, false));
      expect(row.doneAt.isAtSameMomentAs(DateTime.utc(2026, 12, 24, 2, 59, 59)), isTrue);
      await done!.undo();
    }
  });

  test('eine Runde mit Fotos ist keine stille Sitzung, ohne Aufgabe hakt nichts ab', () async {
    final b = await open('b');
    await db.startFocus(b, day: day, now: start);
    await db.customStatement('UPDATE focus_runs SET gap_min = 5');
    expect(await db.focusRun(), isNull);
    expect((await open('b')).focus, isNull);
    expect(await db.finishFocus(after(30), zone), isNull);
    expect((await tick('b'), await runs()), (null, 1));

    await db.customStatement('UPDATE focus_runs SET gap_min = NULL, task_id = NULL');
    expect((await open('b')).focus, isNull);
    expect(await db.finishFocus(after(30), zone), isNull);
    expect(await tick('b'), isNull);
  });

  Future<void> round({String? taskId = 'b'}) =>
      db.savePhotoRun('r', (leadMin: 15, minutes: 30, gapMin: 5), taskId: taskId, day: day, now: start);

  test('eine Runde weit über ihr Ende hinaus hakt nichts ab und bleibt stehen', () async {
    await round();
    final run = (await db.photoRun())!;
    expect((run.taskId, run.localDay, run.minutes, run.gapMin, run.runId), ('b', day, 30, 5, 'r'));
    expect((run.startAt!.isAtSameMomentAs(after(15)), run.endsAt.isAtSameMomentAs(after(45))), (true, true));
    for (final early in [false, true]) {
      expect(await db.finishFocus(after(300), zone, early: early), isNull);
    }
    expect((await tick('b'), await runs()), (null, 1));
  });

  test('Timer und Runde verdrängen sich nicht', () async {
    final a = await open('a');
    await round();
    await expectLater(db.startFocus(a, day: day, now: after(1)), throwsStateError);
    await db.stopFocus();
    expect((await db.photoRunning(), (await db.photoRun())?.runId), (true, 'r'));

    await db.sweepPhotoRuns({});
    await db.startFocus(a, lastStep: a.steps.single, day: day, now: start);
    await expectLater(round(), throwsStateError);
    await db.sweepPhotoRuns({});
    expect((await db.photoRunning(), (await db.focusRun())?.stepId), (false, 's'));
  });

  test('Aufgabe während der Runde abgehakt oder gelöscht: die Runde läuft weiter', () async {
    await round();
    await db.complete('b', day, zone, doneAt: after(2));
    expect((await db.photoRun())?.taskId, 'b');
    await db.deleteTask('b');
    expect((await db.photoRun())?.taskId, 'b');
  });

  test('gelöscht, unbekannt oder schon abgehakt: nur die Sitzung geht', () async {
    final b = await open('b');
    Future<void> tidy() async {
      expect(await db.finishFocus(after(30), zone), isNull);
      expect(await runs(), 0);
    }

    // so liegt es nach dem Holen vom Server da, dort räumt niemand die Sitzung weg
    Future<void> behind(String sql) async {
      await db.startFocus(b, day: day, now: start);
      await db.customStatement(sql);
      await tidy();
    }

    await behind("UPDATE focus_runs SET task_id = 'fremd'");
    await behind("UPDATE tasks SET deleted_at = '2026-12-23T13:00:00.000Z' WHERE id = 'b'");
    expect(await tick('b'), isNull);
    await db.customStatement("UPDATE tasks SET deleted_at = NULL WHERE id = 'b'");
    await db.complete('b', day, zone, proof: ProofDraft.note('Nur kurz'), doneAt: after(2));
    await db.startFocus(b, day: day, now: start);
    await tidy();
    final row = (await tick('b'))!;
    expect((row.proofType, row.doneAt.isAtSameMomentAs(after(2))), (Proof.note, true));
  });

  test('scheitert das Abhaken, bleiben Sitzung und Teilschritt, wie sie waren', () async {
    final a = await open('a');
    await db.startFocus(a, lastStep: a.steps.single, day: day, now: start);
    await db.customStatement("CREATE TRIGGER halt BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(db.finishFocus(after(30), zone), throwsA(anything));
    expect((await runs(), await tick(), await step()), (1, null, null));
  });
}
