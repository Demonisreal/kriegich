import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/data/photo_files.dart' show isProofPhoto;
import 'package:schritt/features/household/household_screen.dart';
import 'package:schritt/features/proof/proof_sheet.dart';
import 'package:schritt/features/round/round_done_screen.dart';
import 'package:schritt/features/round/round_scope.dart';
import 'package:schritt/features/round/round_sheet.dart';
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/notify/notifier.dart' show roundPayload;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/work/photo_runs.dart';
import 'package:schritt/work/work.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

const day = '2026-12-23';
const RoundChoice half = (leadMin: 15, minutes: 30, gapMin: 5);

// wie Kotlin: mit dem Ergebnis gehen auch die Fotos
class DiskRounds extends FakeRounds {
  DiskRounds(this.dir);

  final Directory dir;
  var ackFails = false;

  @override
  Future<void> ack(String id) async {
    if (ackFails) throw StateError('Kanal weg');
    await super.ack(id);
    final work = Directory('${dir.path}/work');
    if (await work.exists()) await work.delete(recursive: true);
  }
}

void main() {
  late DatedDb db;
  late Directory dir;
  late DiskRounds rounds;
  late PhotoRuns runs;
  late FakeNotifier notifier;
  late FakeWaker waker;
  late FakeLens lens;
  late DateTime now;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() async {
    now = DateTime(2026, 12, 23, 14);
    dir = await Directory.systemTemp.createTemp('runde');
    db = (await bareDb(dir: dir))..day = day;
    rounds = DiskRounds(dir);
    runs = PhotoRuns(db, rounds);
    notifier = FakeNotifier();
    waker = FakeWaker();
    lens = FakeLens();
    lensCloser.forget();
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true), timeZone: Value('Europe/Berlin')));
    await db.setGoal(1, '2026-12-01');
    rootBundle.clear();
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<T> run<T>(WidgetTester tester, Future<T> Function() step) async => (await tester.runAsync(step)) as T;

  Future<String> task(
    String title, {
    Proof proof = Proof.none,
    Area area = Area.haushalt,
    RepeatKind kind = RepeatKind.daily,
    String? room,
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      area: Value(area),
      repeatKind: Value(kind),
      startDay: const Value(day),
      proofMode: Value(proof),
      timerMin: const Value(10),
      roomId: Value(room),
    ),
    const [],
  );

  Future<Uint8List> picture(Color wall, int things) async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..drawColor(wall, BlendMode.src);
    c.drawRect(const Rect.fromLTWH(0, 560, 600, 240), Paint()..color = const Color(0xFF8A6A50));
    for (var i = 0; i < things; i++) {
      c.drawRect(Rect.fromLTWH(30 + i * 90, 480 + i % 3 * 60, 70, 60), Paint()..color = Colors.primaries[i * 3]);
    }
    final img = await rec.endRecording().toImage(600, 800);
    return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
  }

  DoneRound over(String id, {bool full = true, int shots = 2}) => (
    id: id,
    endedAt: DateTime(2026, 12, 23, 13, 50),
    minutes: 30,
    full: full,
    first: shots > 0 ? 'work/a.jpg' : null,
    latest: shots > 1 ? 'work/b.jpg' : null,
  );

  // eine beendete Runde, deren Ergebnis noch niemand gesehen hat
  Future<void> finished({String? taskId, bool full = true, int shots = 2}) async {
    await db.savePhotoRun('r1', half, taskId: taskId, day: day, now: now);
    rounds.done = over('r1', full: full, shots: shots);
    final work = await Directory('${dir.path}/work').create();
    if (shots > 0) await File('${work.path}/a.jpg').writeAsBytes(await picture(const Color(0xFFE3D9C8), 6));
    if (shots > 1) await File('${work.path}/b.jpg').writeAsBytes(await picture(const Color(0xFFE3D9C8), 2));
  }

  Future<void> quietTimer(String taskId) => db
      .into(db.focusRuns)
      .insert(
        FocusRunsCompanion.insert(
          id: const Value(1),
          taskId: Value(taskId),
          localDay: day,
          startedAt: now,
          endsAt: now.add(const Duration(minutes: 10)),
          minutes: 10,
        ),
      );

  LiveRound live({DateTime? startAt, DateTime? dueAt, DateTime? endAt, bool ringing = false}) => (
    id: 'r1',
    startAt: startAt ?? DateTime(2026, 12, 23, 14, 15),
    minutes: 30,
    gapMin: 5,
    dueAt: dueAt ?? startAt ?? DateTime(2026, 12, 23, 14, 15),
    endAt: endAt,
    ringing: ringing,
    shots: endAt == null ? 0 : 1,
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 420));
  }

  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 40 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await settle(tester);
  }

  Future<void> page(
    WidgetTester tester,
    Widget home, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 780),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RoundScope(
        key: UniqueKey(),
        runs: runs,
        notifier: notifier,
        kit: PhotoKit(waker: waker, lens: () => lens),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  Widget host({Task? task}) => Scaffold(
    body: Center(
      child: Builder(
        builder: (context) => TextButton(
          onPressed: () => openRound(context, db, task: task, now: () => now),
          child: const Text('los'),
        ),
      ),
    ),
  );

  Future<void> sheet(WidgetTester tester, {Task? task, double scale = 1, Brightness look = Brightness.light}) async {
    await page(
      tester,
      host(task: task),
      scale: scale,
      look: look,
    );
    await tap(tester, find.text('los'));
  }

  Widget app({String? launch}) => Shell(
    db: db,
    notifier: notifier,
    calendars: FakeCalendars(),
    unlocker: FakeUnlocker(),
    replanner: Replanner(db, notifier, FakeCalendars(), waker: waker, vision: FakeVision(), dir: dir, now: () => now),
    launchPayload: launch,
    now: () => now,
    boegen: () async => const [],
  );

  final start = find.widgetWithText(FilledButton, 'Runde starten');
  final tick = find.widgetWithText(FilledButton, 'Aufgabe abhaken');
  final fertig = find.text('Fertig');

  Future<List<Completion>> ticks(WidgetTester tester) => run(tester, db.liveCompletions);
  Future<List<ProofRow>> kept(WidgetTester tester) => run(tester, () => db.select(db.proofs).get());
  List<FileSystemEntity> proofFiles() {
    final folder = Directory('${dir.path}/photos/proofs');
    return folder.existsSync() ? folder.listSync() : const [];
  }

  group('Blatt', () {
    testWidgets('startet mit einem Tipp und sagt, wann es klingelt', (tester) async {
      await sheet(tester);
      expect(find.text('Aufräumen'), findsOneWidget);
      expect(find.text('Um 14:15 klingelt es. Du machst zuerst ein Foto, wie es dann aussieht.'), findsOneWidget);
      await tap(tester, start);
      expect(find.byType(RoundSheet), findsNothing);
      expect(find.text('Um 14:15 klingelt es.'), findsOneWidget);
      expect(rounds.chosen, half);
      expect((await run(tester, db.photoRun))!.taskId, isNull);
    });

    testWidgets('an der Aufgabe trägt es deren Titel und merkt sie sich', (tester) async {
      final row = await run(tester, () async => db.task(await task('Bad putzen')));
      await sheet(tester, task: row);
      expect(find.text('Bad putzen'), findsOneWidget);
      await tap(tester, start);
      expect((await run(tester, db.photoRun))!.taskId, row.id);
    });

    testWidgets('über die Tagesgrenze zählt der Tag, an dem sie anfängt', (tester) async {
      now = berlin('2026-12-24', 3, 50);
      final id = await run(tester, () => task('Bad putzen'));
      final bad = await run(tester, () => db.task(id));
      rounds.chosen = (leadMin: 5, minutes: 30, gapMin: 5);
      await sheet(tester, task: bad);
      await tap(tester, start);
      expect((await run(tester, db.photoRun))!.localDay, day);
      await run(tester, () => runs.close(rounds.live!.id));
      rounds
        ..live = null
        ..chosen = half;
      await sheet(tester, task: bad);
      await tap(tester, start);
      expect((await run(tester, db.photoRun))!.localDay, '2026-12-24');
    });

    testWidgets('die letzte Wahl steht da, „gleich“ meldet nichts mehr', (tester) async {
      rounds.chosen = (leadMin: 0, minutes: 45, gapMin: 10);
      await sheet(tester);
      expect(find.text('Du machst zuerst ein Foto, wie es jetzt aussieht.'), findsOneWidget);
      await tap(tester, start);
      expect(rounds.chosen, (leadMin: 0, minutes: 45, gapMin: 10));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('Vorschläge und eigene Zeiten', (tester) async {
      await sheet(tester);
      expect(find.byType(CountStepper), findsNothing);
      await tap(tester, find.text('30\u00a0min').first);
      expect(find.textContaining('Um 14:30 klingelt es.'), findsOneWidget);
      await tap(tester, find.text('Andere').first);
      await tap(tester, find.byTooltip('Später'));
      expect(find.textContaining('Um 14:35 klingelt es.'), findsOneWidget);
      await tap(tester, find.text('Andere').last);
      await tap(tester, find.byTooltip('Kürzer'));
      await tap(tester, find.text('15\u00a0min').last);
      await tap(tester, start);
      expect(rounds.chosen, (leadMin: 35, minutes: 25, gapMin: 15));
    });

    testWidgets('eine eigene Zeit vom letzten Mal steht gleich im Zähler', (tester) async {
      rounds.chosen = (leadMin: 120, minutes: 10, gapMin: 5);
      await sheet(tester);
      expect(find.byType(CountStepper), findsNWidgets(2));
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.add_rounded).first).onPressed, isNull);
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.remove_rounded).last).onPressed, isNull);
      await tap(tester, start);
      expect(rounds.chosen, (leadMin: 120, minutes: 10, gapMin: 5));
    });

    for (final (answer, text) in const [
      (RoundStart.alarm, 'Gerade läuft ein Wecker. Danach geht es.'),
      (RoundStart.muted, 'Kriegich darf gerade nichts melden, dann hörst du die Runde nicht.'),
      (RoundStart.failed, notSaved),
      (RoundStart.busy, 'Gerade läuft schon eine Aufräum-Runde.'),
    ]) {
      testWidgets('Antwort ${answer.name}: Blatt bleibt, keine Zeile', (tester) async {
        rounds.answer = answer;
        await sheet(tester);
        await tap(tester, start);
        expect(find.byType(RoundSheet), findsOneWidget);
        expect(find.text(text), findsOneWidget);
        expect(find.text('In Android öffnen'), answer == RoundStart.muted ? findsOneWidget : findsNothing);
        expect(start, answer == RoundStart.busy ? findsNothing : findsOneWidget);
        expect(await run(tester, db.photoRun), isNull);
        if (answer == RoundStart.busy) return;
        rounds.answer = RoundStart.ok;
        await tap(tester, start);
        expect(find.byType(RoundSheet), findsNothing);
      });
    }

    testWidgets('klemmt der Kanal beim Start, geht es noch mal', (tester) async {
      rounds.startFails = true;
      await sheet(tester);
      await tap(tester, start);
      expect(find.text(notSaved), findsOneWidget);
      rounds.startFails = false;
      await tap(tester, start);
      expect(find.byType(RoundSheet), findsNothing);
    });

    testWidgets('kommt inzwischen ein stiller Timer dazwischen, sagt das Blatt es', (tester) async {
      await sheet(tester);
      await run(tester, () async => quietTimer(await task('Lesen')));
      await tap(tester, start);
      expect(find.text('Gerade läuft schon ein Timer. Danach geht es.'), findsOneWidget);
      expect(find.text(notSaved), findsNothing);
      expect(await run(tester, db.focusRun), isNotNull);
      expect(rounds.started, isEmpty);
    });

    testWidgets('fragt erst beim Start nach Mitteilungen und Kamera, erlaubt nicht noch mal', (tester) async {
      notifier.allowed = false;
      waker.camera = false;
      var asked = 0;
      lens.onOpen = () => asked++;
      await sheet(tester);
      expect((notifier.asked, asked), (0, 0));
      await tap(tester, start);
      expect((notifier.asked, asked, lens.closed), (1, 1, 1));
      expect(rounds.started, hasLength(1));

      rounds.live = null;
      waker.camera = true;
      await sheet(tester);
      await tap(tester, start);
      expect((notifier.asked, asked), (1, 1));
    });

    testWidgets('eine kaputte Kamera hält den Start nicht auf', (tester) async {
      waker.camera = false;
      lens.broken = true;
      await sheet(tester);
      await tap(tester, start);
      expect(rounds.started, hasLength(1));
    });

    testWidgets('neben einem stillen Timer oder einer Runde gibt es kein „Runde starten“', (tester) async {
      await run(tester, () async => quietTimer(await task('Lesen')));
      await sheet(tester);
      expect(find.text('Gerade läuft schon ein Timer für „Lesen“.'), findsOneWidget);
      expect(start, findsNothing);
      await tap(tester, find.text('Schließen'));
      await run(tester, db.stopFocus);

      rounds.live = live();
      await tap(tester, find.text('los'));
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsOneWidget);
      expect(start, findsNothing);
    });

    testWidgets('ein ungesehenes Ergebnis kommt zuerst', (tester) async {
      await run(tester, () async => finished(taskId: await task('Bad putzen')));
      await sheet(tester);
      expect(find.byType(RoundDoneScreen), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      expect(find.byType(RoundSheet), findsNothing);
      expect(rounds.done, isNotNull);

      await tap(tester, find.text('los'));
      await tap(tester, fertig);
      expect(rounds.acked, ['r1']);
      expect(find.byType(RoundSheet), findsOneWidget);
      expect(await ticks(tester), isEmpty);
    });
  });

  group('Ergebnis', () {
    Future<void> open(WidgetTester tester) async {
      await page(tester, host());
      await tap(tester, find.text('los'));
      expect(find.byType(RoundDoneScreen), findsOneWidget);
    }

    testWidgets('ohne Aufgabe: Fotos, Lob, „Fertig“ räumt auf', (tester) async {
      await run(tester, finished);
      await open(tester);
      expect(find.text('30\u00a0Minuten geschafft.'), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));
      expect(find.text('Die Fotos werden danach gelöscht.'), findsOneWidget);
      expect(tick, findsNothing);
      await tap(tester, fertig);
      expect(File('${dir.path}/work/b.jpg').existsSync(), isFalse);
      expect(await run(tester, db.photoRun), isNull);
    });

    testWidgets('mit Aufgabe ohne Nachweis: abgehakt wird der Tag der Runde, „Rückgängig“ geht', (tester) async {
      final id = await run(tester, () => task('Bad putzen'));
      await run(tester, () => finished(taskId: id, full: false));
      db.day = '2026-12-24';
      await open(tester);
      expect(find.text('Du hast angefangen. Das zählt.'), findsOneWidget);
      await tap(tester, tick);
      expect(find.byType(RoundDoneScreen), findsNothing);
      expect(find.byType(RoundSheet), findsNothing);
      final only = (await ticks(tester)).single;
      expect((only.taskId, only.localDay, only.proofType), (id, day, Proof.none));
      expect(only.doneAt.toLocal(), DateTime(2026, 12, 23, 13, 50));
      expect(rounds.acked, ['r1']);
      await tap(tester, find.text('Rückgängig'));
      expect(await ticks(tester), isEmpty);
    });

    testWidgets('mit Foto-Nachweis: das letzte Foto bleibt, der Rest ist weg', (tester) async {
      await run(tester, () async => finished(taskId: await task('Bad putzen', proof: Proof.photo)));
      final latest = File('${dir.path}/work/b.jpg').readAsBytesSync();
      await open(tester);
      expect(find.textContaining('bleibt das letzte Foto als Nachweis'), findsOneWidget);
      await tap(tester, tick);
      await until(tester, () => find.byType(RoundDoneScreen).evaluate().isEmpty);
      expect((await ticks(tester)).single.proofType, Proof.photo);
      final proof = (await kept(tester)).single;
      expect(isProofPhoto(proof.photo!), isTrue);
      expect(File('${dir.path}/${proof.photo}').readAsBytesSync(), latest);
      expect(Directory('${dir.path}/work').existsSync(), isFalse);
    });

    testWidgets('mit Timer-Nachweis zählt nur die volle Runde, auch ohne Fotos', (tester) async {
      final id = await run(tester, () => task('Bad putzen', proof: Proof.timer));
      await run(tester, () => finished(taskId: id, shots: 0));
      await open(tester);
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('gelöscht'), findsNothing);
      await tap(tester, tick);
      expect(((await ticks(tester)).single.proofType, (await kept(tester)).single.minutes), (Proof.timer, 30));

      await run(tester, () => db.undo(id, day));
      await run(tester, () => finished(taskId: id, full: false));
      await open(tester);
      await tap(tester, tick);
      expect((await ticks(tester)).single.proofType, Proof.none);
    });

    testWidgets('mit nur einem Foto fehlen beide und der Satz, ein Foto-Nachweis entsteht nicht', (tester) async {
      await run(tester, () async => finished(taskId: await task('Bad putzen', proof: Proof.photo), shots: 1));
      await open(tester);
      expect(find.byType(Image), findsNothing);
      expect(find.textContaining('Foto'), findsNothing);
      await tap(tester, tick);
      expect((await ticks(tester)).single.proofType, Proof.none);
      expect(proofFiles(), isEmpty);
    });

    testWidgets('schon abgehakt, gelöscht oder einmalig gestern erledigt: kein „Aufgabe abhaken“', (tester) async {
      final id = await run(tester, () => task('Bad putzen'));
      await run(tester, () => db.complete(id, day, 'Europe/Berlin'));
      await run(tester, () => finished(taskId: id));
      await open(tester);
      expect((tick.evaluate().length, fertig.evaluate().length), (0, 1));

      await run(tester, () => db.undo(id, day));
      await run(tester, () => db.deleteTask(id));
      await open(tester);
      expect(tick, findsNothing);

      final once = await run(tester, () => task('Keller', kind: RepeatKind.once));
      await run(tester, () => db.complete(once, '2026-12-24', 'Europe/Berlin'));
      await run(tester, () => finished(taskId: once));
      await open(tester);
      expect(tick, findsNothing);
    });

    testWidgets('inzwischen erledigt oder gelöscht: ein Satz sagt, dass nichts abgehakt wurde', (tester) async {
      for (final late in [(String id) => db.complete(id, day, 'Europe/Berlin'), db.deleteTask]) {
        final id = await run(tester, () => task('Bad putzen', proof: Proof.photo));
        await run(tester, () => finished(taskId: id));
        await open(tester);
        await run(tester, () => late(id));
        final before = (await ticks(tester)).length;
        await tap(tester, tick);
        await until(tester, () => find.byType(RoundDoneScreen).evaluate().isEmpty);
        expect(find.text('Nichts abgehakt. Schau bei „Bad putzen“ noch mal nach.'), findsOneWidget);
        expect(find.text('Rückgängig'), findsNothing);
        expect(find.byType(RoundSheet), findsNothing);
        expect(await ticks(tester), hasLength(before));
        final proofs = Directory('${dir.path}/photos/proofs');
        expect(proofs.existsSync() ? proofs.listSync() : [], isEmpty);
        expect((rounds.done, await run(tester, db.photoRun)), (null, null));
      }
    });

    testWidgets('scheitert das Abhaken, bleibt alles stehen und kein Foto liegen', (tester) async {
      await run(tester, () async {
        await finished(taskId: await task('Bad putzen', proof: Proof.photo));
        await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
      });
      await open(tester);
      await tap(tester, tick);
      await until(tester, () => find.text(notSaved).evaluate().isNotEmpty);
      expect(await ticks(tester), isEmpty);
      expect(proofFiles(), isEmpty);
      expect(rounds.acked, isEmpty);
      await run(tester, () => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, tick);
      await until(tester, () => find.byType(RoundDoneScreen).evaluate().isEmpty);
      expect((await ticks(tester)).single.proofType, Proof.photo);
    });

    testWidgets('klemmt nur das Aufräumen, ist trotzdem abgehakt; „Fertig“ sagt es', (tester) async {
      await run(tester, () async => finished(taskId: await task('Bad putzen')));
      rounds.ackFails = true;
      await open(tester);
      await tap(tester, tick);
      expect(await ticks(tester), hasLength(1));
      expect(find.text('Erledigt: Bad putzen'), findsOneWidget);
      await tap(tester, find.text('los'));
      expect(tick, findsNothing);
      await tap(tester, fertig);
      expect(find.byType(RoundDoneScreen), findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
    });
  });

  group('Heute', () {
    testWidgets('„Aufräumen“ startet, danach steht die Zeile da und die Aufgabe trägt die Zeit', (tester) async {
      final id = await run(tester, () => task('Bad putzen'));
      await page(tester, app());
      await tap(tester, find.text('Aufräumen'));
      await tap(tester, start);
      expect(find.widgetWithText(OutlinedButton, 'Aufräumen'), findsNothing);
      expect(find.text('Aufräumen ab 14:15.'), findsOneWidget);
      await tap(tester, find.text('Aufhören'));
      expect(rounds.stopped, rounds.started);
      expect(find.text('Ist okay. Bis später.'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Aufräumen'), findsOneWidget);

      await run(tester, () => runs.start(half, taskId: id, day: day, now: now));
      await settle(tester);
      expect(find.text('Aufräumen ab 14:15'), findsOneWidget);
    });

    testWidgets('jeder Stand hat seinen Satz und seine Knöpfe', (tester) async {
      final end = DateTime(2026, 12, 23, 14, 47);
      final was = DateTime(2026, 12, 23, 13, 58);
      await page(tester, app());
      for (final (round, text, words) in [
        (live(), 'Aufräumen ab 14:15.', ['Schon anfangen', 'Aufhören']),
        (
          live(startAt: was, dueAt: DateTime(2026, 12, 23, 14, 3)),
          'Mach ein Foto, wie es jetzt aussieht.',
          ['Foto machen', 'Aufhören'],
        ),
        (live(startAt: was, ringing: true), 'Zeit zum Aufräumen.', ['Foto machen', 'Aufhören']),
        (
          live(startAt: was, dueAt: DateTime(2026, 12, 23, 14, 22), endAt: end),
          'Aufräumen bis 14:47, nächstes Foto um\u00a014:22.',
          ['Foto machen', 'Aufhören'],
        ),
        (live(startAt: was, dueAt: end, endAt: end), 'Aufräumen bis 14:47.', ['Foto machen', 'Aufhören']),
        (live(startAt: was, dueAt: was, endAt: end, ringing: true), 'Zeit für ein Foto.', ['Foto machen', 'Aufhören']),
        (live(startAt: was, dueAt: end, endAt: end, ringing: true), 'Die Zeit ist um.', ['Ausmachen']),
      ]) {
        rounds.live = round;
        rounds.told.add(null);
        await settle(tester);
        expect(find.text(text), findsOneWidget);
        for (final word in ['Schon anfangen', 'Foto machen', 'Ausmachen', 'Aufhören']) {
          expect(find.text(word), words.contains(word) ? findsOneWidget : findsNothing, reason: '$text $word');
        }
      }
    });

    testWidgets('„Foto machen“ öffnet die Foto-Seite', (tester) async {
      rounds.live = live();
      await page(tester, app());
      await tap(tester, find.text('Schon anfangen'));
      expect(rounds.opened, ['r1']);
    });

    testWidgets('ein ungesehenes Ergebnis sperrt den stillen Timer nicht', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () async {
        await finished(taskId: await task('Bad putzen'));
        await task('Lesen', proof: Proof.timer);
      });
      await page(tester, app(), size: const Size(360, 1400));
      expect(find.text('Deine Runde ist vorbei.'), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('Lesen abhaken').first);
      expect(find.byType(RoundDoneScreen), findsOneWidget);
      await tap(tester, fertig);
      expect(find.byType(TimerSheet), findsOneWidget);
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsNothing);
      await tap(tester, find.text('Los'));
      expect(await run(tester, db.focusRun), isNotNull);
      semantics.dispose();
    });

    testWidgets('früh beendet und ohne Ergebnis: der stille Timer startet gleich', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () => task('Lesen', proof: Proof.timer));
      await page(tester, app(), size: const Size(360, 1400));
      // Kotlin hat sie schon beendet, nur die Zeile steht noch
      await run(tester, () => db.savePhotoRun('r1', half, day: day, now: now));
      await tap(tester, find.bySemanticsLabel('Lesen abhaken').first);
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsNothing);
      await tap(tester, find.text('Los'));
      expect(await run(tester, db.focusRun), isNotNull);
      semantics.dispose();
    });

    testWidgets('ist der Stand nicht zu lesen, behauptet das Blatt keine Runde', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () async {
        await db.savePhotoRun('r1', half, day: day, now: now);
        await task('Lesen', proof: Proof.timer);
      });
      rounds.stateFails = true;
      await page(tester, app(), size: const Size(360, 1400));
      await tap(tester, find.bySemanticsLabel('Lesen abhaken').first);
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsNothing);
      await tap(tester, find.text('Ohne Timer abhaken'));
      expect(await ticks(tester), hasLength(1));
      expect(await run(tester, db.photoRunning), isTrue);
      semantics.dispose();
    });

    testWidgets('läuft wirklich eine, sagt es das Timer-Blatt, abhaken geht', (tester) async {
      final semantics = tester.ensureSemantics();
      await run(tester, () async {
        final id = await task('Lesen', proof: Proof.timer);
        await db.savePhotoRun('r1', half, taskId: id, day: day, now: now);
      });
      rounds.live = live();
      await page(tester, app(), size: const Size(360, 1400));
      await tap(tester, find.bySemanticsLabel('Lesen abhaken').first);
      expect(find.text('Gerade läuft schon eine Aufräum-Runde.'), findsOneWidget);
      expect(find.text('Los'), findsNothing);
      await tap(tester, find.text('Ohne Timer abhaken'));
      expect(await ticks(tester), hasLength(1));
      expect((await run(tester, db.photoRun))?.runId, 'r1');
      semantics.dispose();
    });

    testWidgets('der Tipp auf die Meldung öffnet das Ergebnis genau einmal', (tester) async {
      await run(tester, finished);
      await page(tester, app());
      notifier.tapped.add(roundPayload);
      notifier.tapped.add(roundPayload);
      await settle(tester);
      expect(find.byType(RoundDoneScreen, skipOffstage: false), findsOneWidget);
      await tap(tester, fertig);
      expect(find.byType(RoundDoneScreen), findsNothing);
      expect(find.text('Deine Runde ist vorbei.'), findsNothing);
    });

    testWidgets('auch beim Start über die Meldung; ist es schon weg, bleibt „Heute“', (tester) async {
      await run(tester, finished);
      await page(tester, app(launch: roundPayload));
      expect(find.byType(RoundDoneScreen), findsOneWidget);
      await tap(tester, fertig);
      notifier.tapped.add(roundPayload);
      await settle(tester);
      expect(find.byType(RoundDoneScreen), findsNothing);
    });
  });

  group('Haushalt', () {
    testWidgets('„Runde starten“ läuft ohne Aufgabe, danach steht die Seite wieder da', (tester) async {
      await run(tester, () => db.addRoom('Küche'));
      await page(tester, HouseholdScreen(db: db));
      final button = find.widgetWithText(OutlinedButton, 'Runde starten');
      await until(tester, () => button.evaluate().isNotEmpty);
      await tap(tester, button);
      await tap(tester, start);
      expect(find.byType(HouseholdScreen), findsOneWidget);
      expect((await run(tester, db.photoRun))!.taskId, isNull);
    });

    testWidgets('im Editor nur bei gespeicherten Aufgaben aus dem Haushalt', (tester) async {
      final (prefs, bad, tee) = await run(
        tester,
        () async => (
          await db.prefs(),
          await db.task(await task('Bad putzen')),
          await db.task(await task('Tee', area: Area.essen)),
        ),
      );
      final button = find.text('Runde starten');
      for (final (row, there) in [(bad, true), (tee, false), (null, false)]) {
        await page(
          tester,
          EditorScreen(db: db, prefs: prefs, task: row),
          size: const Size(360, 3000),
        );
        expect(button, there ? findsOneWidget : findsNothing, reason: row?.title);
      }
      await page(
        tester,
        EditorScreen(db: db, prefs: prefs, task: bad),
        size: const Size(360, 3000),
      );
      await tap(tester, button);
      await tap(tester, start);
      expect((await run(tester, db.photoRun))!.taskId, bad.id);
      expect(find.byType(EditorScreen), findsOneWidget);
    });
  });

  group('Bilder', () {
    for (final look in Brightness.values) {
      for (final scale in const [1.0, 2.0]) {
        final tag = '${look.name}-${(scale * 100).round()}';

        testWidgets('Blatt $tag', (tester) async {
          await sheet(tester, scale: scale, look: look);
          await takePicture(tester, 'blatt-$tag');
          await tap(tester, find.text('Andere').first);
          await takePicture(tester, 'blatt-eigen-$tag');
          rounds.answer = RoundStart.muted;
          await tap(tester, start);
          await takePicture(tester, 'blatt-stumm-$tag');
          expect(tester.takeException(), isNull);
        });

        testWidgets('Ergebnis $tag', (tester) async {
          await run(tester, () async => finished(taskId: await task('Bad putzen', proof: Proof.photo)));
          await page(tester, host(), scale: scale, look: look);
          await tap(tester, find.text('los'));
          await tester.runAsync(() async {
            for (final e in find.byType(Image).evaluate()) {
              await precacheImage((e.widget as Image).image, e);
            }
          });
          await settle(tester);
          await takePicture(tester, 'ergebnis-$tag');
          if (scale == 2) {
            await tester.drag(find.byType(ListView), const Offset(0, -3000));
            await settle(tester);
            await takePicture(tester, 'ergebnis-unten-$tag');
          }
          expect(tester.takeException(), isNull);
        });

        testWidgets('Ergebnis ohne Fotos $tag', (tester) async {
          await run(tester, () => finished(shots: 0));
          await page(tester, host(), scale: scale, look: look);
          await tap(tester, find.text('los'));
          await takePicture(tester, 'ergebnis-ohne-$tag');
          expect(tester.takeException(), isNull);
        });

        testWidgets('Heute $tag', (tester) async {
          await run(tester, () => task('Bad putzen'));
          await page(tester, app(), scale: scale, look: look);
          await takePicture(tester, 'heute-$tag');
          rounds.live = live(
            startAt: DateTime(2026, 12, 23, 13, 58),
            dueAt: DateTime(2026, 12, 23, 14, 22),
            endAt: DateTime(2026, 12, 23, 14, 47),
          );
          rounds.told.add(null);
          await settle(tester);
          await takePicture(tester, 'heute-laeuft-$tag');
          rounds.live = null;
          await run(tester, finished);
          rounds.told.add(null);
          await settle(tester);
          await takePicture(tester, 'heute-vorbei-$tag');
          expect(tester.takeException(), isNull);
        });

        testWidgets('Haushalt $tag', (tester) async {
          await run(tester, () async {
            final room = await db.addRoom('Küche');
            await task('Arbeitsfläche wischen', kind: RepeatKind.loose, room: room);
          });
          await page(
            tester,
            HouseholdScreen(db: db),
            scale: scale,
            look: look,
          );
          await until(tester, () => find.text('Küche').evaluate().isNotEmpty);
          await takePicture(tester, 'haushalt-$tag');
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('schmal mit großer Schrift läuft nichts über', (tester) async {
      await run(tester, () async => finished(taskId: await task('Hauswirtschaftsraum aufräumen und lüften')));
      await page(tester, host(), scale: 2, size: const Size(320, 640));
      await tap(tester, find.text('los'));
      expect(tester.takeException(), isNull);
      await tap(tester, fertig);
      await takePicture(tester, 'blatt-schmal');
      expect(tester.takeException(), isNull);
    });
  });
}
