import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/work/photo_runs.dart';
import 'package:schritt/work/work.dart';

import 'fakes.dart';

const day = '2026-12-23';
const RoundChoice half = (leadMin: 15, minutes: 30, gapMin: 5);
final now = DateTime.utc(2026, 12, 23, 13);

DoneRound over(String id) => (id: id, endedAt: now, minutes: 30, full: true, first: null, latest: null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Zeile und Runde', () {
    late AppDb db;
    late FakeRounds rounds;
    late PhotoRuns runs;

    setUp(() async {
      db = await bareDb();
      rounds = FakeRounds();
      runs = PhotoRuns(db, rounds);
    });
    tearDown(() => db.close());

    Future<RoundStart> start([String? taskId]) => runs.start(half, taskId: taskId, day: day, now: now);

    // eine beendete Runde, deren Ergebnis noch niemand gesehen hat
    Future<void> finished(String id) async {
      await db.savePhotoRun(id, half, taskId: 'alt', day: day, now: now);
      rounds.done = over(id);
    }

    test('die Zeile steht, bevor Kotlin startet', () async {
      String? early;
      rounds.onStart = (id) async => early = (await db.photoRun())?.runId;
      expect(await start('b'), RoundStart.ok);
      final run = (await db.photoRun())!;
      expect((run.taskId, run.runId, early), ('b', rounds.started.single, rounds.started.single));
    });

    test('ohne Aufgabe', () async {
      expect(await start(), RoundStart.ok);
      expect((await db.photoRun())!.taskId, isNull);
    });

    test('jede andere Antwort nimmt die Zeile zurück und lässt das alte Ergebnis stehen', () async {
      for (final answer in [RoundStart.alarm, RoundStart.busy, RoundStart.muted, RoundStart.failed]) {
        rounds
          ..answer = answer
          ..done = null;
        expect(await start('b'), answer);
        expect(await db.photoRun(), isNull, reason: '$answer');
        await finished('alt');
        expect(await start('b'), answer);
        expect((await db.photoRun())?.runId, 'alt', reason: '$answer');
      }
    });

    test('klemmt der Kanal beim Start, bleibt keine Zeile', () async {
      rounds.startFails = true;
      await expectLater(start('b'), throwsA(isA<PlatformException>()));
      expect(await db.photoRun(), isNull);
      rounds.startFails = false;
      expect(await start('b'), RoundStart.ok);
    });

    test('scheitert Kotlin erst nach dem Speichern, behält die Runde ihre Aufgabe', () async {
      rounds.startBreaks = true;
      expect(await start('b'), RoundStart.ok);
      final run = (await db.photoRun())!;
      expect((run.taskId, run.runId), ('b', rounds.live!.id));
    });

    test('ist nach dem Fehler auch der Stand nicht zu lesen, kommt das alte Ergebnis zurück', () async {
      await finished('alt');
      rounds
        ..startBreaks = true
        ..onStart = (_) async => rounds.stateFails = true;
      await expectLater(start('b'), throwsA(isA<PlatformException>()));
      expect((await db.photoRun())?.runId, 'alt');
    });

    test('läuft schon eine Runde, behält sie ihre Aufgabe', () async {
      await start('a');
      expect(await start('b'), RoundStart.busy);
      expect((rounds.started.length, (await db.photoRun())?.taskId), (1, 'a'));
    });

    test('ein stiller Timer wird nicht verdrängt', () async {
      await db.customStatement(
        'INSERT INTO focus_runs (id, task_id, local_day, started_at, ends_at, minutes) '
        "VALUES (1, 'a', '$day', '2026-12-23T13:00:00.000Z', '2026-12-23T13:25:00.000Z', 25)",
      );
      expect(await start('b'), RoundStart.timer);
      expect((rounds.started.length, (await db.focusRun())?.taskId), (0, 'a'));
      await runs.state();
      expect((await db.focusRun())?.taskId, 'a');
    });

    test('eine neue Runde löst das alte Ergebnis ab', () async {
      await finished('alt');
      expect(await start('b'), RoundStart.ok);
      expect((await db.photoRun())?.taskId, 'b');
    });

    test('aufgeräumt wird nur, was Kotlin nicht mehr kennt', () async {
      await finished('alt');
      await runs.state();
      expect((await db.photoRun())?.runId, 'alt');
      rounds.stateFails = true;
      rounds.done = null;
      await expectLater(runs.state(), throwsA(isA<PlatformException>()));
      expect((await db.photoRun())?.runId, 'alt');
      rounds.stateFails = false;
      await runs.state();
      expect(await db.photoRun(), isNull);
    });

    test('auch eine unlesbare Zeile und eine ohne Kennung gehen weg', () async {
      for (final broken in ["ends_at = 'kaputt'", 'run_id = NULL']) {
        await db.savePhotoRun('r', half, day: day, now: now);
        await db.customStatement('UPDATE focus_runs SET $broken');
        await runs.state();
        expect(await db.select(db.focusRuns).get(), isEmpty, reason: broken);
      }
    });

    test('Nachsehen während des Starts räumt die neue Zeile nicht weg', () async {
      Future<RoundState>? seen;
      rounds.onStart = (_) async {
        seen = runs.state();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      };
      expect(await start('b'), RoundStart.ok);
      expect((await seen!).live?.id, rounds.started.single);
      expect((await db.photoRun())?.taskId, 'b');
    });
  });

  group('Kanal', () {
    const channel = MethodChannel('schritt/work');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <(String, Object?)>[];
    Object? answer;
    late PluginRounds rounds;

    setUp(() {
      calls.clear();
      rounds = PluginRounds();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add((call.method, call.arguments));
        return answer;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('Start mit jeder Antwort aus Kotlin', () async {
      for (final word in ['ok', 'alarm', 'busy', 'muted', 'failed']) {
        answer = word;
        expect((await rounds.start('r', half)).name, word);
      }
      final (method, arguments) = calls.first;
      expect(method, 'start');
      expect(arguments, {'id': 'r', 'leadMin': 15, 'minutes': 30, 'gapMin': 5});
    });

    test('Stand mit laufender Runde, mit Ergebnis und leer', () async {
      final ms = now.millisecondsSinceEpoch;
      answer = {
        'live': {
          'id': 'r', 'startAt': ms, 'minutes': 30, 'gapMin': 5, 'dueAt': ms + 60000, 'endAt': null, //
          'ringing': true, 'shots': 0,
        },
        'done': null,
        'chosen': {'leadMin': 15, 'minutes': 30, 'gapMin': 5},
      };
      var state = await rounds.state();
      final live = state.live!;
      expect((live.id, live.minutes, live.gapMin, live.endAt, live.ringing, live.shots), ('r', 30, 5, null, true, 0));
      expect(live.dueAt.difference(live.startAt), const Duration(minutes: 1));
      expect(live.startAt.isAtSameMomentAs(now), isTrue);
      expect((state.done, state.chosen), (null, half));

      answer = {
        'live': null,
        'done': {'id': 'r', 'endedAt': ms, 'minutes': 30, 'full': true, 'first': 'work/a.jpg', 'latest': null},
        'chosen': null,
      };
      state = await rounds.state();
      final done = state.done!;
      expect((done.id, done.full, done.first, done.latest), ('r', true, 'work/a.jpg', null));
      expect((done.endedAt.isAtSameMomentAs(now), state.live, state.chosen), (true, null, null));

      answer = {'live': null, 'done': null, 'chosen': null};
      expect(await rounds.state(), (live: null, done: null, chosen: null));
    });

    test('Öffnen, Aufhören und Bestätigen tragen die Kennung', () async {
      answer = true;
      expect((await rounds.open('r'), await rounds.stop('r')), (true, true));
      answer = false;
      expect((await rounds.open('x'), await rounds.stop('x')), (false, false));
      answer = null;
      await rounds.ack('r');
      expect(calls, [('open', 'r'), ('stop', 'r'), ('open', 'x'), ('stop', 'x'), ('ack', 'r')]);
    });

    test('Kotlin meldet eine Änderung', () async {
      final told = rounds.changes.first;
      await messenger.handlePlatformMessage(
        'schritt/work',
        const StandardMethodCodec().encodeMethodCall(const MethodCall('changed')),
        null,
      );
      await told;
    });
  });
}
