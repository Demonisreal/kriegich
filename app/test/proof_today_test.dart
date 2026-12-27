import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/data/late.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/history/day_screen.dart';
import 'package:schritt/features/history/labels.dart' show doneYesterday;
import 'package:schritt/features/household/household_screen.dart';
import 'package:schritt/features/household/rooms.dart';
import 'package:schritt/features/proof/focus_screen.dart';
import 'package:schritt/features/proof/place_sheet.dart';
import 'package:schritt/features/proof/proof_sheet.dart';
import 'package:schritt/features/proof/proofs_screen.dart';
import 'package:schritt/features/map/ways.dart' show Ways;
import 'package:schritt/features/shell/camera_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/tasks/count_stepper.dart';
import 'package:schritt/features/tasks/editor_screen.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/features/today/today_screen.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/notify/notifier.dart' show rowPayload;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/remind.dart' show PingKind;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/walk/walk.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';
import 'walker.dart';

const day = '2026-12-23';
const zone = 'Europe/Berlin';

void main() {
  late DatedDb db;
  late Directory dir;
  late FakeLens lens;
  late DateTime now;
  late FakeNotifier notifier;
  late Replanner replanner;
  late FakeWalker walker;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nachweis');
    lens = FakeLens();
    lensCloser.forget();
    db = (await bareDb(dir: dir))..day = day;
    now = berlin(day, 7);
    notifier = FakeNotifier();
    walker = FakeWalker();
    replanner = Replanner(
      db,
      notifier,
      FakeCalendars(),
      waker: FakeWaker(),
      vision: FakeVision(),
      dir: dir,
      now: () => now,
    );
    await db.savePrefs(const SettingsCompanion(onboarded: Value(true)));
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
    Proof proof = Proof.note,
    int? minutes = 10,
    List<String> steps = const [],
    String from = day,
    RepeatKind kind = RepeatKind.daily,
  }) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      repeatKind: Value(kind),
      startDay: Value(from),
      proofMode: Value(proof),
      timerMin: Value(minutes),
    ),
    [for (final s in steps) StepDraft(s)],
  );

  Future<List<Completion>> ticks() => db.liveCompletions();

  // nicht settled(): das fragt die Datenbank und hinge an einer Transaktion des Planers, die erst pump weiterführt
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 420));
  }

  void phone(WidgetTester tester, {double scale = 1, Size size = const Size(412, 1400)}) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  Future<void> page(WidgetTester tester, Widget home, {double scale = 1, Brightness look = Brightness.light}) async {
    phone(tester, scale: scale);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: buildTheme(look),
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: home,
      ),
    );
    await settle(tester);
  }

  Widget app({Ways? ways}) => Shell(
    ways: ways,
    db: db,
    notifier: notifier,
    calendars: FakeCalendars(),
    unlocker: FakeUnlocker(),
    replanner: replanner,
    kit: PhotoKit(waker: FakeWaker(), lens: () => lens, shrink: (jpeg, _) async => jpeg),
    now: () => now,
    boegen: () async => const [],
  );

  Future<void> show(WidgetTester tester) => page(tester, app());

  final sheet = find.byType(NoteSheet);
  final done = find.widgetWithText(FilledButton, 'Abhaken');
  // Zeile und Mini-Player tragen denselben Haken, die Zeile kommt zuerst
  Finder ring(String title) => find.bySemanticsLabel('$title abhaken').first;

  // Schreiben und Löschen von Fotos braucht mehrere Runden
  Future<void> until(WidgetTester tester, bool Function() there) async {
    for (var i = 0; i < 40 && !there(); i++) {
      await settle(tester);
    }
    expect(there(), isTrue);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  // die Sperre gegen Doppeltipps läuft auf der echten Uhr
  Future<void> rest(WidgetTester tester, [int ms = 360]) =>
      tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));

  group('Notiz', () {
    testWidgets('am schweren Tag: Haken, „Abhaken“, fertig, ohne Nachweis und ohne Hinweis darauf', (tester) async {
      await run(tester, () => task('Zähne putzen'));
      await show(tester);
      await tap(tester, ring('Zähne putzen'));
      expect(sheet, findsOneWidget);
      expect(await run(tester, ticks), isEmpty);
      await tap(tester, done);
      expect(sheet, findsNothing);
      expect(find.text('Erledigt: Zähne putzen'), findsOneWidget);
      expect((await run(tester, ticks)).single.proofType, Proof.none);
      expect(await run(tester, () => db.select(db.proofs).get()), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('mit Text zählt es doppelt und steht unter „Nachweise ansehen“', (tester) async {
      final id = await run(tester, () async {
        for (var i = 1; i <= 7; i++) {
          final past = await task('Brief $i', proof: Proof.none, from: '2026-12-22', kind: RepeatKind.once);
          await db.complete(past, '2026-12-22', zone);
        }
        return task('Zähne putzen');
      });
      Future<int> points() => run(tester, () async => (await loadToday(db, day)).standing!.points);
      expect(await points(), 7);
      await show(tester);
      await tap(tester, ring('Zähne putzen'));
      await tester.enterText(find.widgetWithText(TextField, 'Was hast du gemacht?'), 'Morgens und abends');
      await tester.pump();
      await tap(tester, done);
      expect((await run(tester, () => db.proofsOf(id))).single.note, 'Morgens und abends');
      expect(await points(), 9);

      await tap(tester, find.text('Zähne putzen').first);
      await tester.scrollUntilVisible(
        find.text('Nachweise ansehen'),
        300,
        scrollable: find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first,
      );
      await tap(tester, find.text('Nachweise ansehen'));
      expect(find.byType(ProofsScreen), findsOneWidget);
      expect(find.text('Morgens und abends'), findsOneWidget);
    });

    testWidgets('beim letzten Teilschritt im Mini-Player: zugezogen bleibt er offen, sonst beides zusammen', (
      tester,
    ) async {
      final id = await run(tester, () => task('Zähne putzen', steps: ['Bürste', 'Spülen']));
      Future<List<bool>> steps() =>
          run(tester, () async => [for (final s in await db.steps(taskId: id)) s.donePeriod != null]);
      await show(tester);
      await tap(tester, find.bySemanticsLabel('Teilschritt Bürste abhaken'));
      expect(sheet, findsNothing);
      expect(await steps(), [true, false]);

      await rest(tester);
      final last = find.bySemanticsLabel('Teilschritt Spülen abhaken');
      await tap(tester, last);
      expect(sheet, findsOneWidget);
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      expect(sheet, findsNothing);
      expect(await steps(), [true, false]);
      expect(await run(tester, ticks), isEmpty);

      await tap(tester, last);
      await tap(tester, done);
      expect(await steps(), [true, true]);
      expect(await run(tester, ticks), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      expect(await steps(), [true, false]);
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('fragt auch bei „Nur eine Sache“', (tester) async {
      await run(tester, () async {
        await task('Zähne putzen');
        await task('Lüften', proof: Proof.none);
        await db.dismissHint(day, oneThingKey);
      });
      await show(tester);
      expect(find.text('Alle zeigen'), findsOneWidget);
      await tap(tester, ring('Zähne putzen'));
      expect(sheet, findsOneWidget);
    });

    testWidgets('scheitert das Schreiben, bleiben Sheet und Text', (tester) async {
      await run(tester, () => task('Zähne putzen'));
      await show(tester);
      await tap(tester, ring('Zähne putzen'));
      final field = find.byType(TextField);
      await tester.enterText(field, 'Morgens');
      await tester.pump();
      await run(
        tester,
        () => db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, done);
      expect(sheet, findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'Morgens');
      expect(await run(tester, ticks), isEmpty);
      await run(tester, () => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, done);
      expect((await run(tester, ticks)).single.proofType, Proof.note);
    });

    testWidgets('zwei schnelle Tipps öffnen ein Sheet und haken einmal ab', (tester) async {
      await run(tester, () => task('Zähne putzen'));
      await show(tester);
      await tester.tap(ring('Zähne putzen'));
      await tester.tap(find.bySemanticsLabel('Zähne putzen abhaken').last, warnIfMissed: false);
      await settle(tester);
      expect(sheet, findsOneWidget);
      await tester.tap(done);
      await tester.tap(done, warnIfMissed: false);
      await settle(tester);
      expect(sheet, findsNothing);
      expect(await run(tester, ticks), hasLength(1));
    });

    testWidgets('verschwindet das Blatt beim Schreiben, gibt es trotzdem „Rückgängig“', (tester) async {
      await run(tester, () => task('Zähne putzen'));
      await show(tester);
      await tap(tester, ring('Zähne putzen'));
      final busy = Completer<void>();
      final other = db.transaction(() => busy.future);
      await tester.tap(done);
      await tester.pump();
      Navigator.of(tester.element(sheet)).popUntil((route) => route.isFirst);
      await settle(tester);
      expect(sheet, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      busy.complete();
      await settle(tester);
      await other;
      expect(find.text('Erledigt: Zähne putzen'), findsOneWidget);
      expect(await run(tester, ticks), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('über 04:00 offen: es zählt der Tag des Tipps', (tester) async {
      await run(tester, () => task('Zähne putzen'));
      await show(tester);
      await tap(tester, ring('Zähne putzen'));
      db.day = '2026-12-24';
      await tap(tester, done);
      expect((await run(tester, ticks)).single.localDay, day);
    });

    testWidgets('voller Haken: mit Nachweis gibt es Rückgängig, ohne nicht', (tester) async {
      final (kept, plain) = await run(tester, () async {
        final kept = await task('Zähne putzen');
        final plain = await task('Lüften', proof: Proof.none);
        await db.complete(kept, day, zone, proof: ProofDraft.note('Nur kurz'));
        await db.complete(plain, day, zone);
        return (kept, plain);
      });
      await show(tester);
      Finder full(String title) => find.bySemanticsLabel('$title, erledigt. Zurücknehmen');
      await tap(tester, full('Lüften'));
      expect(find.byType(SnackBar), findsNothing);
      expect((await run(tester, ticks)).single.taskId, kept);

      await rest(tester);
      await tap(tester, full('Zähne putzen'));
      expect(find.text('Zurückgenommen: Zähne putzen'), findsOneWidget);
      expect(await run(tester, ticks), isEmpty);
      await tap(tester, find.text('Rückgängig'));
      expect((await run(tester, () => db.proofsOf(kept))).single.note, 'Nur kurz');
      expect(await run(tester, () => db.proofsOf(plain)), isEmpty);
    });
  });

  group('Foto', () {
    final camera = find.byType(PhotoCameraScreen<ProofDraft>);
    final shutter = find.byType(Shutter);

    List<File> photos() {
      final folder = Directory('${dir.path}/$proofPhotos');
      return folder.existsSync() ? folder.listSync().cast<File>() : const [];
    }

    testWidgets('beim letzten Teilschritt: Schritt, Abschluss und Datei zusammen', (tester) async {
      final id = await run(tester, () => task('Wäsche waschen', proof: Proof.photo, steps: ['Aufhängen']));
      await show(tester);
      await tap(tester, find.bySemanticsLabel('Teilschritt Aufhängen abhaken'));
      expect(camera, findsOneWidget);
      expect(find.text('Wäsche waschen'), findsOneWidget);
      await tap(tester, shutter);
      await until(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
      expect(camera, findsNothing);
      expect(find.text('Erledigt: Wäsche waschen'), findsOneWidget);
      final proof = (await run(tester, () => db.proofsOf(id))).single;
      expect('${dir.path}/${proof.photo}', photos().single.path);
      expect((await run(tester, () => db.steps(taskId: id))).single.donePeriod, isNotNull);
    });

    testWidgets('ohne Kamera-Recht geht es mit „Ohne Foto abhaken“, eine Datei bleibt nicht', (tester) async {
      lens.allowed = false;
      await run(tester, () => task('Kochen', proof: Proof.photo));
      await show(tester);
      await tap(tester, ring('Kochen'));
      expect(find.text('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      expect(find.text('In Android öffnen'), findsOneWidget);
      await tap(tester, find.text('Ohne Foto abhaken'));
      expect(find.text('Erledigt: Kochen'), findsOneWidget);
      expect((await run(tester, ticks)).single.proofType, Proof.none);
      expect(photos(), isEmpty);
    });

    testWidgets('Zurück ändert nichts, gleich danach geht der Haken wieder', (tester) async {
      await run(tester, () => task('Kochen', proof: Proof.photo));
      await show(tester);
      await tap(tester, ring('Kochen'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(camera, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(await run(tester, ticks), isEmpty);
      await tap(tester, ring('Kochen'));
      expect(camera, findsOneWidget);
    });

    testWidgets('scheitert das Schreiben, bleibt keine Datei und die Aufgabe offen', (tester) async {
      await run(tester, () async {
        await task('Kochen', proof: Proof.photo);
        await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
      });
      await show(tester);
      await tap(tester, ring('Kochen'));
      await tap(tester, shutter);
      await until(tester, () => find.text(notSaved).evaluate().isNotEmpty);
      expect(lens.shots, 1);
      expect(photos(), isEmpty);
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('zurückgenommen und wieder da, das Foto auch', (tester) async {
      final id = await run(tester, () => task('Wäsche waschen', proof: Proof.photo));
      await show(tester);
      await tap(tester, ring('Wäsche waschen'));
      await tap(tester, shutter);
      await until(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
      await rest(tester, 1000);
      await tap(tester, find.bySemanticsLabel('Wäsche waschen, erledigt. Zurücknehmen'));
      expect(await run(tester, ticks), isEmpty);
      expect(photos(), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      expect((await run(tester, () => db.proofsOf(id))).single.photo, isNotNull);
    });

    testWidgets('gelöscht unter „Nachweise ansehen“: Datei weg, Punkte bleiben, Rückgängig holt es zurück', (
      tester,
    ) async {
      final id = await run(tester, () async {
        final id = await task('Kochen', proof: Proof.photo, from: '2026-12-20');
        for (final on in ['2026-12-20', '2026-12-21', '2026-12-22']) {
          final path = await PhotoFiles(dir).save(proofPhotos, Uint8List.fromList([1, 2, 3]));
          await db.complete(id, on, zone, proof: ProofDraft.photo(path));
        }
        return id;
      });
      Future<int> points() => run(tester, () async => (await loadToday(db, day)).standing!.points);
      final before = await points();
      await show(tester);
      await tap(tester, find.text('Kochen').first);
      final list = find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.text('Nachweise ansehen'), 300, scrollable: list);
      await tap(tester, find.text('Nachweise ansehen'));
      await tap(tester, find.text('Foto löschen').first);
      await until(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
      expect(find.text('Foto gelöscht'), findsOneWidget);
      expect(photos(), hasLength(2));
      expect(await points(), before);
      await tap(tester, find.text('Rückgängig'));
      await until(tester, () => find.text('Foto gelöscht').evaluate().isEmpty);
      expect(photos(), hasLength(3));
      expect(await run(tester, () => db.proofsOf(id)), hasLength(3));
    });
  });

  group('Timer', () {
    final screen = find.byType(FocusScreen);
    final timerSheet = find.byType(TimerSheet);
    const open = 'Rausgehen, Timer läuft. Öffnen';

    Future<String> walk({List<String> steps = const []}) => task('Rausgehen', proof: Proof.timer, steps: steps);
    Future<FocusRun?> session(WidgetTester tester) => run(tester, db.focusRun);
    int pings() => notifier.scheduled.where((p) => p.kind == PingKind.focus).length;

    Future<void> begin(WidgetTester tester, String title) async {
      await tap(tester, ring(title));
      await tap(tester, find.text('Los'));
      expect(screen, findsOneWidget);
    }

    // als hätte Mika sie gestartet und die App verlassen
    Future<void> started(String id, {String on = day, Subtask? step}) async {
      final today = await loadToday(db, on, now: () => now);
      await db.startFocus(today.open.firstWhere((t) => t.task.id == id), lastStep: step, day: on, now: now);
    }

    Future<void> life(WidgetTester tester, AppLifecycleState state) async {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }

    Future<void> hide(WidgetTester tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        await life(tester, state);
      }
    }

    Future<void> back(WidgetTester tester) async {
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        await life(tester, state);
      }
      await settle(tester);
    }

    testWidgets('„Los“ startet, der Ping steht sofort, abgebrochen ist er wieder weg', (tester) async {
      await run(tester, walk);
      await show(tester);
      await tap(tester, ring('Rausgehen'));
      expect(find.textContaining('10\u00a0Minuten. Danach hakt Kriegich'), findsOneWidget);
      await tap(tester, find.text('Los'));
      expect(screen, findsOneWidget);
      expect((await session(tester))!.minutes, 10);
      // niemand hört auf db.changes, das kommt vom Start selbst
      await until(tester, () => pings() == 1);
      expect(notifier.asked, 0);

      await tap(tester, find.text('Timer abbrechen'));
      expect(screen, findsNothing);
      expect(await session(tester), isNull);
      expect(await run(tester, ticks), isEmpty);
      // in runAsync käme er nicht weiter, er hängt an der Uhr des Tests
      replanner.replan().ignore();
      await until(tester, () => pings() == 0);
      expect(ring('Rausgehen'), findsOneWidget);
    });

    testWidgets('Recht abgelehnt: gefragt wird beim Start, und er läuft trotzdem', (tester) async {
      notifier = _Mute();
      await run(tester, walk);
      await show(tester);
      await begin(tester, 'Rausgehen');
      expect(notifier.asked, 1);
      expect(await session(tester), isNotNull);
    });

    testWidgets('gleich danach gesperrt, der Ping steht trotzdem', (tester) async {
      await run(tester, walk);
      await show(tester);
      await tap(tester, ring('Rausgehen'));
      await tester.tap(find.text('Los'));
      for (var i = 0; i < 100 && screen.evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
      replanner.held = true;
      await until(tester, () => pings() == 1);
    });

    testWidgets('mit Teilschritt: läuft ab, während Kriegich zu ist, und zählt beim Öffnen genau einmal', (
      tester,
    ) async {
      final id = await run(tester, () async {
        final id = await walk(steps: ['Schuhe']);
        await started(id, step: (await db.steps(taskId: id)).single);
        return id;
      });
      final end = now.add(const Duration(minutes: 10));
      now = now.add(const Duration(minutes: 25));
      await show(tester);
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
      final tick = (await run(tester, ticks)).single;
      expect((tick.proofType, tick.doneAt.isAtSameMomentAs(end)), (Proof.timer, true));
      expect((await run(tester, () => db.proofsOf(id))).single.minutes, 10);
      expect(await session(tester), isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, ticks), isEmpty);
      expect((await run(tester, () => db.steps(taskId: id))).single.donePeriod, isNull);
    });

    testWidgets('über die Tagesgrenze zählt der Tag, an dem er begann', (tester) async {
      await run(tester, () async {
        final id = await task('Rausgehen', proof: Proof.timer, from: '2026-12-20');
        now = berlin(day, 3, 55);
        await started(id, on: '2026-12-22');
      });
      now = berlin(day, 9);
      await show(tester);
      final tick = (await run(tester, ticks)).single;
      expect(tick.localDay, '2026-12-22');
      expect(enteredLater(tick, 240), isFalse);
      expect(ring('Rausgehen'), findsOneWidget);
    });

    testWidgets('die Zeile sagt, bis wann; der Haken öffnet ihn wieder, früher fertig zählt ohne Nachweis', (
      tester,
    ) async {
      now = berlin(day, 14, 22);
      await run(tester, () async => started(await walk()));
      await show(tester);
      final until = now.add(const Duration(minutes: 10)).toIso8601String().substring(11, 16);
      expect(find.text('läuft bis $until'), findsNWidgets(2));
      for (final ring in [find.bySemanticsLabel(open).first, find.bySemanticsLabel(open).last]) {
        await tap(tester, ring);
        expect(screen, findsOneWidget);
        await tester.pageBack();
        await settle(tester);
        await rest(tester, 1000);
      }
      expect(await session(tester), isNotNull);
      await tap(tester, find.bySemanticsLabel(open).first);
      await tap(tester, find.text('Jetzt abhaken'));
      expect(screen, findsNothing);
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
      expect((await run(tester, ticks)).single.proofType, Proof.none);
      expect(await session(tester), isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('läuft die Zeit auf dem Bildschirm ab, geht er zu und „Heute“ hakt ab', (tester) async {
      await run(tester, walk);
      await show(tester);
      await begin(tester, 'Rausgehen');
      now = now.add(const Duration(minutes: 11));
      await tester.pump(const Duration(minutes: 11));
      await settle(tester);
      expect(screen, findsNothing);
      expect((await run(tester, ticks)).single.proofType, Proof.timer);
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
    });

    testWidgets('während „Heute“ offen ist, hakt es zum Ende ab', (tester) async {
      await run(tester, () async => started(await walk()));
      await show(tester);
      now = now.add(const Duration(minutes: 10, seconds: 1));
      await tester.pump(const Duration(minutes: 10, seconds: 1));
      await settle(tester);
      expect(await run(tester, ticks), hasLength(1));
    });

    testWidgets('lädt „Heute“ in der Sekunde nach dem Ende neu, hakt es trotzdem ab', (tester) async {
      await run(tester, () async => started(await walk()));
      await show(tester);
      now = now.add(const Duration(minutes: 10, milliseconds: 300));
      await run(tester, () => task('Lüften', proof: Proof.none));
      await settle(tester);
      expect(find.text('Lüften'), findsWidgets);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect((await run(tester, ticks)).single.proofType, Proof.timer);
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
    });

    testWidgets('für eine zweite Aufgabe gibt es solange kein „Los“', (tester) async {
      await run(tester, () async {
        await started(await walk());
        await task('Aufräumen', proof: Proof.timer);
      });
      await show(tester);
      await tap(tester, ring('Aufräumen'));
      expect(find.text('Gerade läuft schon ein Timer für „Rausgehen“.'), findsOneWidget);
      expect(find.text('Los'), findsNothing);
      await tap(tester, find.text('Ohne Timer abhaken'));
      expect(timerSheet, findsNothing);
      expect((await run(tester, ticks)).single.proofType, Proof.none);
      expect(await session(tester), isNotNull);
    });

    testWidgets('Sheet zugezogen: nichts läuft, nichts ist abgehakt', (tester) async {
      await run(tester, walk);
      await show(tester);
      await tap(tester, ring('Rausgehen'));
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      expect(timerSheet, findsNothing);
      expect(screen, findsNothing);
      expect(await session(tester), isNull);
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('im Hintergrund abgelaufen, auch unter dem Wecker: erst beim Zurückkommen, dann einmal', (
      tester,
    ) async {
      await run(tester, walk);
      await show(tester);
      await begin(tester, 'Rausgehen');
      final end = now.add(const Duration(minutes: 10));
      await hide(tester);
      now = now.add(const Duration(minutes: 30));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      expect(await run(tester, ticks), isEmpty);
      await back(tester);
      expect(screen, findsNothing);
      expect((await run(tester, ticks)).single.doneAt.isAtSameMomentAs(end), isTrue);
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
    });

    testWidgets('unter der Sperre nichts, nach dem Entsperren mit Meldung', (tester) async {
      await run(tester, () async => started(await walk()));
      now = now.add(const Duration(minutes: 30));
      replanner.held = true;
      final locked = ValueNotifier(true);
      addTearDown(locked.dispose);
      await page(
        tester,
        ValueListenableBuilder(
          valueListenable: locked,
          builder: (_, shut, today) => TickerMode(enabled: !shut, child: today!),
          child: app(),
        ),
      );
      expect(await run(tester, ticks), isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      replanner.held = false;
      locked.value = false;
      await settle(tester);
      expect(await run(tester, ticks), hasLength(1));
      expect(find.text('Erledigt: Rausgehen'), findsOneWidget);
    });

    testWidgets('zwei „Heute“ übereinander: ein Abschluss, eine Meldung', (tester) async {
      final id = await run(tester, walk);
      await run(tester, () => started(id));
      await show(tester);
      Navigator.push(
        tester.element(find.byType(TodayScreen)),
        MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Hilfe'))),
      ).ignore();
      await settle(tester);
      notifier.tapped.add('$rowPayload$id');
      await settle(tester);
      expect(find.byType(TodayScreen, skipOffstage: false), findsNWidgets(2));
      now = now.add(const Duration(minutes: 11));
      await tester.pump(const Duration(minutes: 11));
      await settle(tester);
      expect(await run(tester, ticks), hasLength(1));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('ein Neuladen schließt nichts ab, gelöscht ist nur die Sitzung weg', (tester) async {
      final id = await run(tester, walk);
      await run(tester, () => started(id));
      await show(tester);
      now = now.add(const Duration(minutes: 11));
      await run(tester, () => task('Lüften', proof: Proof.none));
      await settle(tester);
      expect(find.text('Lüften'), findsWidgets);
      expect(await run(tester, ticks), isEmpty);
      await run(tester, () => db.deleteTask(id));
      await settle(tester);
      expect(await session(tester), isNull);
      await hide(tester);
      await back(tester);
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('in der kleineren Ansicht öffnet der Haken den laufenden trotzdem', (tester) async {
      await run(tester, () async {
        await started(await walk());
        await db.startSmallView(day, 3);
        await db.dismissHint(day, calmOpenKey);
      });
      await show(tester);
      await tap(tester, find.bySemanticsLabel(open).first);
      expect(screen, findsOneWidget);
    });
  });

  group('Ort', () {
    const Fix studio = (lat: 0.01, lon: 0.02, accuracyM: 40);
    const Fix rough = (lat: 0.01, lon: 0.02, accuracyM: 300);
    // gut zwei Kilometer weiter nördlich
    const Fix away = (lat: 0.0284, lon: 0.02, accuracyM: 20);
    final placeSheet = find.byType(PlaceSheet);

    Future<String> gym({bool known = true}) async {
      final id = await task('Fitnessstudio', proof: Proof.place);
      if (known) await db.savePlace(id, 'Fitnessstudio', studio);
      return id;
    }

    Future<Ways> go(WidgetTester tester, {bool walking = false}) async {
      final ways = await run(tester, () async => Ways(db, walker));
      addTearDown(ways.dispose);
      if (walking) await run(tester, ways.begin);
      await page(tester, app(ways: ways));
      await tap(tester, ring('Fitnessstudio'));
      expect(placeSheet, findsOneWidget);
      return ways;
    }

    Future<void> spot(WidgetTester tester, Fix at) async {
      walker.spots.add(at);
      await settle(tester);
    }

    Future<List<PlaceRow>> places(WidgetTester tester) => run(tester, () => db.select(db.places).get());

    testWidgets('zum ersten Mal: Recht gefragt, der erste genaue Standort wird gemerkt und hakt ab', (tester) async {
      walker.right = WalkRight.denied;
      final id = await run(tester, () => gym(known: false));
      await go(tester);
      expect(find.text('Noch kein Ort gemerkt. Bist du gerade dort?'), findsOneWidget);
      await tap(tester, find.text('Hier merken und abhaken'));
      expect(walker.calls, ['ask']);
      await spot(tester, rough);
      expect(await places(tester), isEmpty);
      await spot(tester, studio);
      expect(placeSheet, findsNothing);
      expect(walker.spots.hasListener, isFalse);
      final place = (await places(tester)).single;
      expect((place.name, place.lat, place.lon), ('Fitnessstudio', 0.01, 0.02));
      expect((await run(tester, () => db.task(id))).placeId, place.id);
      expect((await run(tester, () => db.proofsOf(id))).single.placeId, place.id);
      expect(find.text('Erledigt: Fitnessstudio'), findsOneWidget);
    });

    testWidgets('unterwegs noch nicht, am Ort von selbst', (tester) async {
      await run(tester, gym);
      await go(tester);
      await spot(tester, away);
      expect(await run(tester, ticks), isEmpty);
      await spot(tester, studio);
      expect(placeSheet, findsNothing);
      expect((await run(tester, ticks)).single.proofType, Proof.place);
    });

    testWidgets('eine laufende Wegaufnahme geht bei der Suche weiter, ihr Weg bleibt ganz', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(mapOn: Value(true)));
        await gym();
      });
      final ways = await go(tester, walking: true);
      final id = walker.now;
      walker.track = trackAlong(ahornweg);
      await spot(tester, away);
      await spot(tester, studio);
      expect(placeSheet, findsNothing);
      expect(walker.spots.hasListener, isFalse);
      expect(walker.calls, ['start']);
      expect((walker.now, ways.running), (id, id));
      await run(tester, ways.finish);
      await settle(tester);
      final walk = (await run(tester, () => db.select(db.walks).get())).single;
      final points = [for (final part in jsonDecode(walk.line) as List) ...part as List];
      expect(walk.id, id);
      expect(
        [points.first, points.last],
        [
          [0.01, 0.02],
          [0.01, 0.0204],
        ],
      );
    });

    testWidgets('zu weit weg: nach 20 Sekunden steht es da, ohne Nachweis geht es trotzdem', (tester) async {
      await run(tester, gym);
      await go(tester);
      await spot(tester, away);
      await tester.pump(const Duration(seconds: 20));
      await settle(tester);
      expect(find.text('Du bist noch etwa 2\u00a0km weg.'), findsOneWidget);
      await tap(tester, find.text('Ohne Nachweis abhaken'));
      expect((await run(tester, ticks)).single.proofType, Proof.none);
      expect(await places(tester), hasLength(1));
    });

    testWidgets('scheitert das Schreiben, ist weder ein Ort gemerkt noch abgehakt', (tester) async {
      final id = await run(tester, () async {
        await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
        return gym(known: false);
      });
      await go(tester);
      await tap(tester, find.text('Hier merken und abhaken'));
      await spot(tester, studio);
      expect(placeSheet, findsOneWidget);
      expect(find.text(notSaved), findsOneWidget);
      expect(await places(tester), isEmpty);
      expect((await run(tester, () => db.task(id))).placeId, isNull);
      expect(await run(tester, ticks), isEmpty);
    });

    testWidgets('neu merken: weggewischt gilt der alte, gemerkt löst der neue ihn ab', (tester) async {
      final id = await run(tester, gym);
      final old = (await places(tester)).single.id;
      Future<void> renew() async {
        await spot(tester, away);
        await tester.pump(const Duration(seconds: 20));
        await settle(tester);
        await tap(tester, find.text('Ort neu merken'));
      }

      await go(tester);
      await renew();
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      expect((await run(tester, () => db.task(id))).placeId, old);

      await tap(tester, ring('Fitnessstudio'));
      await renew();
      await tap(tester, find.text('Hier merken und abhaken'));
      await spot(tester, away);
      expect(await run(tester, () => db.place(old)), isNull);
      expect((await run(tester, () => db.proofsOf(id))).single.placeId, isNot(old));
    });
  });

  group('Ohne Frage', () {
    Future<void> straight(WidgetTester tester, String title) async {
      await tap(tester, ring(title));
      expect(find.byType(BottomSheet), findsNothing);
      expect((await run(tester, ticks)).last.proofType, Proof.none);
    }

    testWidgets('in der kleineren Ansicht', (tester) async {
      await run(tester, () async {
        await task('Zähne putzen');
        await db.startSmallView(day, 3);
        await db.dismissHint(day, calmOpenKey);
      });
      await show(tester);
      await straight(tester, 'Zähne putzen');
    });

    testWidgets('nach „Heute geht nichts“', (tester) async {
      await run(tester, () async {
        await task('Zähne putzen', from: '2026-12-20');
        await db.addTokenEvent(TokenKind.quiet, forDay: day, onDay: day);
        await db.dismissHint(day, calmOpenKey);
      });
      await show(tester);
      await straight(tester, 'Zähne putzen');
    });

    testWidgets('was eine Vorlage mitgebracht hat, bis Mika es im Editor wählt', (tester) async {
      await run(tester, () => task('Zähne putzen', minutes: null));
      await show(tester);
      await straight(tester, 'Zähne putzen');
    });

    testWidgets('eine Haushaltssache, in „Heute“ und unter Haushalt', (tester) async {
      await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        final room = await db.addRoom('Bad');
        for (final title in ['Waschbecken putzen', 'Spiegel putzen']) {
          final id = await addChore(db, room, (title: title, every: 7, minutes: 5));
          await (db.update(db.tasks)..where((t) => t.id.equals(id))).write(
            const TasksCompanion(proofMode: Value(Proof.note), timerMin: Value(10)),
          );
        }
      });
      await show(tester);
      final row = find.bySemanticsLabel(RegExp(r'putzen abhaken$'));
      await tap(tester, row.first);
      expect(find.byType(BottomSheet), findsNothing);
      expect(await run(tester, ticks), hasLength(1));

      await page(tester, HouseholdScreen(db: db));
      await tap(tester, row.first);
      expect(find.byType(BottomSheet), findsNothing);
      expect(await run(tester, ticks), hasLength(2));
    });

    testWidgets('gestern nachgetragen', (tester) async {
      await run(tester, () async {
        await task('Zähne putzen', from: '2026-12-20');
      });
      await page(tester, DayScreen(db: db, day: '2026-12-22'));
      await tester.ensureVisible(find.text(doneYesterday).first);
      await tester.pumpAndSettle();
      await tap(tester, find.text(doneYesterday).first);
      expect(find.byType(BottomSheet), findsNothing);
      expect((await run(tester, ticks)).single.localDay, '2026-12-22');
    });
  });

  group('Editor', () {
    final list = find.descendant(of: find.byType(EditorScreen), matching: find.byType(Scrollable)).first;
    final card = find.text('Nachweis');

    Future<void> edit(WidgetTester tester, String? id, {double scale = 1, Brightness look = Brightness.light}) async {
      final (prefs, row, steps) = await run(
        tester,
        () async => (await db.prefs(), id == null ? null : await db.task(id), await db.steps(taskId: id ?? '')),
      );
      await page(
        tester,
        Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<Edited>(
                  builder: (_) => EditorScreen(db: db, prefs: prefs, task: row, steps: steps),
                ),
              ),
              child: const Text('auf'),
            ),
          ),
        ),
        scale: scale,
        look: look,
      );
      await tap(tester, find.text('auf'));
    }

    Future<void> reach(WidgetTester tester, Finder what) async {
      await tester.scrollUntilVisible(what, 300, scrollable: list);
      await tester.ensureVisible(what);
      await tester.pumpAndSettle();
    }

    testWidgets('Foto gewählt und gespeichert, danach fragt Kriegich; keiner schaltet es wieder aus', (tester) async {
      final id = await run(tester, () => task('Lüften', proof: Proof.none, minutes: null));
      Future<Proof> asked() => run(tester, () async => askedProof(await db.task(id)));
      for (final (word, kind) in [('Foto', Proof.photo), ('keiner', Proof.none)]) {
        await edit(tester, id);
        await reach(tester, find.widgetWithText(ChoiceChip, word));
        await tap(tester, find.widgetWithText(ChoiceChip, word));
        expect(find.textContaining('Beim Abhaken fragt'), kind == Proof.none ? findsNothing : findsOneWidget);
        await tap(tester, find.text('Speichern'));
        expect(await asked(), kind);
      }
    });

    testWidgets('die Art aus einer Vorlage steht auf „keiner“ und bleibt beim Speichern liegen', (tester) async {
      final id = await run(tester, () => task('Lüften', proof: Proof.photo, minutes: null));
      await edit(tester, id);
      await reach(tester, card);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'keiner')).selected, isTrue);
      await tap(tester, find.text('Speichern'));
      final row = await run(tester, () => db.task(id));
      expect((row.proofMode, row.timerMin), (Proof.photo, null));
    });

    testWidgets('Minuten nur beim Timer, geändert fragt Zurück nach', (tester) async {
      final id = await run(tester, () => task('Rausgehen', proof: Proof.timer));
      await edit(tester, id);
      await reach(tester, find.byType(CountStepper));
      expect(find.text('10\u00a0Minuten'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Notiz'));
      expect(find.byType(CountStepper), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Timer'));
      await reach(tester, find.byTooltip('Eine Minute mehr'));
      await tap(tester, find.text('25\u00a0min'));
      await tap(tester, find.byTooltip('Eine Minute mehr'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Änderungen verwerfen?'), findsOneWidget);
      await tap(tester, find.text('Weiter bearbeiten'));
      await tap(tester, find.text('Speichern'));
      expect((await run(tester, () => db.task(id))).timerMin, 26);
    });

    testWidgets('„Ort vergessen“ gilt sofort, Speichern holt ihn nicht zurück, Rückgängig schon', (tester) async {
      final id = await run(tester, () async {
        final id = await task('Fitnessstudio', proof: Proof.place);
        final place = await db.savePlace(id, 'Fitnessstudio', (lat: 0.01, lon: 0.02, accuracyM: 40));
        await db.complete(id, day, zone, proof: ProofDraft.place(place));
        return id;
      });
      Future<String?> place() => run(tester, () async => (await db.task(id)).placeId);
      await edit(tester, id);
      await reach(tester, find.text('Ort vergessen'));
      expect(find.text('Ort gemerkt'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Notiz'));
      expect(find.text('Ort gemerkt'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Ort'));
      await tap(tester, find.text('Ort vergessen'));
      expect(find.text('Ort gemerkt'), findsNothing);
      expect(await place(), isNull);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Ort gemerkt'), findsOneWidget);
      expect(await place(), isNotNull);
      await tap(tester, find.text('Ort vergessen'));
      await tap(tester, find.text('Nachweise ansehen'));
      expect(find.text('Am gemerkten Ort'), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      await tap(tester, find.text('Speichern'));
      expect(await place(), isNull);
    });

    testWidgets('mit Raum gibt es keine Karte, und die Art geht auf keiner', (tester) async {
      final id = await run(tester, () async {
        await db.savePrefs(const SettingsCompanion(householdOn: Value(true)));
        await db.addRoom('Bad');
        final id = await task('Lüften');
        await db.complete(id, day, zone, proof: ProofDraft.note('Nur kurz'));
        return id;
      });
      await edit(tester, id);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Haushalt'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Bad'));
      await tester.drag(list, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(find.text('Aufgabe löschen'), findsOneWidget);
      expect(card, findsNothing);
      await tap(tester, find.text('Speichern'));
      expect((await run(tester, () => db.task(id))).proofMode, Proof.none);
      expect(await run(tester, () => db.proofsOf(id)), hasLength(1));
    });

    testWidgets('„Nachweise ansehen“ nur, wenn es welche gibt, auch bei keiner', (tester) async {
      final (empty, kept) = await run(tester, () async {
        final kept = await task('Lüften', proof: Proof.none);
        await db.complete(kept, day, zone, proof: ProofDraft.note('Nur kurz'));
        return (await task('Zähne putzen'), kept);
      });
      for (final (id, there) in [(empty, findsNothing), (kept, findsOneWidget)]) {
        await edit(tester, id);
        await tester.drag(list, const Offset(0, -2000));
        await tester.pumpAndSettle();
        expect(card, findsOneWidget);
        expect(find.text('Nachweise ansehen'), there);
      }
    });

    for (final (look, scale) in [(Brightness.light, 1.0), (Brightness.dark, 1.0), (Brightness.light, 2.0)]) {
      testWidgets('Karte passt, ${look.name} $scale', (tester) async {
        final semantics = tester.ensureSemantics();
        final id = await run(tester, () async {
          final id = await task('Rausgehen', proof: Proof.timer);
          await db.complete(id, day, zone, proof: ProofDraft.note('Nur kurz'));
          return id;
        });
        await edit(tester, id, scale: scale, look: look);
        await reach(tester, find.text('Nachweise ansehen'));
        await takePicture(tester, 'nachweis-karte-${look.name}-$scale');
        expect(find.bySemanticsLabel('25\u00a0Minuten'), findsOneWidget);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await run(tester, () => db.savePlace(id, 'Rausgehen', (lat: 0.01, lon: 0.02, accuracyM: 40)));
        await settle(tester);
        await tap(tester, find.widgetWithText(ChoiceChip, 'Ort'));
        await reach(tester, find.text('Ort vergessen'));
        await takePicture(tester, 'nachweis-ort-${look.name}-$scale');
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        semantics.dispose();
      });
    }
  });
}

// Mika lehnt ab
class _Mute extends FakeNotifier {
  @override
  Future<bool> permitted() async => false;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return false;
  }
}
