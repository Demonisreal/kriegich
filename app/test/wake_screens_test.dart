import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show CheckedState, Tristate;

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, SemanticsAction, SemanticsData, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/wake/alarm_editor_screen.dart';
import 'package:schritt/features/wake/labels.dart'
    show behindLine, clashLines, cutLine, gapSteps, ringClock, ringLine, ringTimes, timeLeft;
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/wake/ring_main.dart' show RingSignals, ringMain;
import 'package:schritt/features/wake/ring_screen.dart';
import 'package:schritt/features/wake/target_screen.dart';
import 'package:schritt/features/wake/tones_screen.dart';
import 'package:schritt/features/wake/wake_screen.dart';
import 'package:schritt/src/rust/api/wake.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/wake/wake.dart'
    show Ahead, Heard, Locked, PluginWaker, ToneFault, WakeTone, standardTone, wakeAlarm, wakeFailed;
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// Mittwoch, 09:30 in Berlin
final wednesday = DateTime.utc(2026, 12, 9, 8, 30);

// gerechnet wird in Berlin, angezeigt in der Zone des Rechners wie auf dem Handy
String shown(String day, int hour, [int min = 0]) => ringClock(berlin(day, hour, min).millisecondsSinceEpoch);

final RingTarget coffee = (
  name: 'Kaffeemaschine',
  refs: [
    Float32List.fromList([1, 2, 3]),
  ],
  threshold: 0.7,
  photos: const <File>[],
);

void main() {
  // schon beim Aufbau der Gruppen gebraucht, nicht erst in setUpAll
  tzdata.initializeTimeZones();
  late AppDb db;
  late Directory dir;
  late FakeWaker waker;
  late FakeVision vision;
  late FakeLens lens;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    final figtree = FontLoader('Figtree');
    for (final cut in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      figtree.addFont(rootBundle.load('assets/fonts/Figtree-$cut.ttf'));
    }
    await figtree.load();
  });

  setUp(() async {
    // ein Schließen aus dem Test davor kommt in dessen Zone nie an
    lensCloser.forget();
    dir = await Directory.systemTemp.createTemp('schritt_wake_ui');
    db = await bareDb(dir: dir);
    waker = FakeWaker();
    vision = FakeVision();
    lens = FakeLens();
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  // DB, Rust und Dateien laufen echt asynchron, dazwischen muss der Test Frames zeichnen
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Widget app(Widget home, {Brightness look = Brightness.light}) => MaterialApp(
    theme: buildTheme(look),
    locale: const Locale('de'),
    supportedLocales: const [Locale('de')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  );

  Future<String> target(WidgetTester tester, [String name = 'Kaffeemaschine']) async => (await tester.runAsync(
    () => db.saveTarget(
      name: name,
      refs: [
        for (var i = 0; i < 3; i++)
          RefDraft(
            id: newId(),
            thumbPath: 'wake/thumbs/$name$i.jpg',
            embedding: Float32List.fromList([i.toDouble(), 1, 2]),
            model: 'mnv2-1',
          ),
      ],
      threshold: 0.7,
    ),
  ))!;

  Future<String> alarm(
    WidgetTester tester,
    String targetId, {
    int at = 6 * 60 + 30,
    int days = 31,
    int count = 1,
    int gap = 5,
    bool shuffle = false,
  }) async => (await tester.runAsync(
    () => db.saveAlarm(
      AlarmsCompanion(
        timeMin: Value(at),
        weekdays: Value(days),
        targetId: Value(targetId),
        count: Value(count),
        gapMin: Value(gap),
        shuffle: Value(shuffle),
      ),
    ),
  ))!;

  Future<void> block(WidgetTester tester, String on, String table) => tester.runAsync(
    () => db.customStatement("CREATE TRIGGER voll BEFORE $on ON $table BEGIN SELECT RAISE(ABORT, 'voll'); END"),
  );
  Future<void> unblock(WidgetTester tester) => tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));

  // hinter dieser Transaktion wartet jedes Schreiben
  Future<Completer<void>> holdDb(WidgetTester tester) async => (await tester.runAsync(() async {
    final begun = Completer<void>(), go = Completer<void>();
    unawaited(
      db.transaction(() async {
        await db.customSelect('SELECT 1').get();
        begun.complete();
        await go.future;
      }),
    );
    await begun.future;
    return go;
  }))!;

  // so hoch, dass der ganze Editor gebaut ist
  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 4800);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  void phone(WidgetTester tester, [Size size = const Size(360, 780)]) {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Future<void> showWake(
    WidgetTester tester, {
    DateTime Function()? now,
    Future<bool> Function()? arm,
    ValueNotifier<int?>? fresh,
  }) async {
    await tester.pumpWidget(
      app(
        WakeScreen(
          arm: arm ?? () async => true,
          fresh: fresh,
          db: db,
          notifier: FakeNotifier(),
          waker: waker,
          vision: vision,
          lens: () => lens,
          now: now ?? () => wednesday,
        ),
      ),
    );
    await settle(tester);
  }

  Future<List<String>> showRing(
    WidgetTester tester, {
    RingTarget? target,
    bool noTarget = false,
    ValueNotifier<bool>? escape,
    int left = 2,
    ValueNotifier<int?>? quiet,
    ValueNotifier<bool>? ended,
    // je Öffnen eine eigene Linse statt immer derselben
    Lens Function()? make,
    // so antwortet Kotlin auf stop: true, false oder eine PlatformException
    FutureOr<bool> Function(String how)? answer,
    DateTime Function()? now,
  }) async {
    final stops = <String>[];
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: app(
          RingScreen(
            target: noTarget ? null : target ?? coffee,
            escape: escape ?? ValueNotifier(false),
            emergencyLeft: left,
            quietUntil: quiet ?? ValueNotifier(null),
            ended: ended ?? ValueNotifier(false),
            escapeAt: DateTime(2026, 12, 10, 6, 35),
            vision: vision,
            stop: (how) async {
              stops.add(how);
              return answer == null || await answer(how);
            },
            lens: make ?? () => lens,
            now: now ?? () => DateTime(2026, 12, 10, 6, 30),
          ),
          look: Brightness.dark,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return stops;
  }

  group('Wecker-Bildschirm', () {
    testWidgets('leer, Setup komplett, Schalter aus', (tester) async {
      await showWake(tester);
      expect(find.textContaining('Noch keine Wecker.'), findsOneWidget);
      expect(find.text('Rechte sind alle da.'), findsOneWidget);
      expect(find.textContaining('Notabschaltung'), findsNothing);
      // vor dem ersten Wecker ist der Schalter aus, erst Speichern schaltet ihn ein
      expect(find.text('Aus. Kein Wecker klingelt.'), findsOneWidget);

      await tester.tap(find.text('Wecker in Kriegich'));
      await settle(tester);
      expect(find.text('Aus. Kein Wecker klingelt.'), findsNothing);
      expect((await tester.runAsync(db.prefs))!.wakeOn, isTrue);
    });

    testWidgets('nicht gestellte Wecker stehen da, bis es klappt', (tester) async {
      await showWake(tester);
      expect(find.textContaining('vielleicht nicht gestellt'), findsNothing);
      wakeFailed.value = true;
      addTearDown(() => wakeFailed.value = false);
      await tester.pump();
      expect(find.textContaining('vielleicht nicht gestellt'), findsOneWidget);
      wakeFailed.value = false;
      await tester.pump();
      expect(find.textContaining('vielleicht nicht gestellt'), findsNothing);
    });

    testWidgets('Liste mit Metazeile, Kontingent und offenen Punkten', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester));
      waker
        ..emergencies = 1
        ..dnd = false
        ..camera = false;
      await showWake(tester);

      expect(find.text('06:30'), findsOneWidget);
      expect(find.text('Klingelt morgen um ${shown('2026-12-10', 6, 30)},\nin 21 Stunden'), findsOneWidget);
      expect(find.text('Mo–Fr'), findsOneWidget);
      expect(find.text('Kaffeemaschine'), findsOneWidget);
      expect(find.text('Notabschaltung: noch 1 im Dezember'), findsOneWidget);
      expect(find.text('Rechte sind alle da.'), findsNothing);
      expect(find.textContaining('„Nicht stören“ lässt gerade keine Wecker durch.'), findsOneWidget);
      expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      expect(find.text('In Android öffnen'), findsOneWidget);
    });

    testWidgets('nicht über anderen Apps erlaubt: Folge, Knopf und Hilfe bei grauem Schalter', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester));
      waker.overlay = false;
      await showWake(tester);
      expect(find.textContaining('Kriegich darf nicht über anderen Apps erscheinen.'), findsOneWidget);
      expect(find.textContaining('Tipp in der Liste auf Kriegich'), findsOneWidget);
      expect(find.textContaining('„Eingeschränkte Einstellungen zulassen“'), findsOneWidget);
      expect(find.text('Rechte sind alle da.'), findsNothing);
      await tester.tap(find.text('In Android öffnen'));
      expect(waker.overlayAsked, 1);
      // zurück aus den Einstellungen
      waker.overlay = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.textContaining('über anderen Apps'), findsNothing);
      expect(find.text('Rechte sind alle da.'), findsOneWidget);
    });

    group('in der nächsten Stunde', () {
      final ten = berlin('2026-12-09', 10);
      final said = 'Klingelt heute um ${shown('2026-12-09', 10)}, in 30 Minuten.';

      testWidgets('eingeschaltet klingelt er noch heute und sagt es', (tester) async {
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false))));
        await showWake(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(find.text(said), findsOneWidget);
      });

      testWidgets('die Snackbar kommt erst, wenn der Wecker gestellt ist', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        var armed = Completer<bool>();
        var asked = 0;
        await showWake(
          tester,
          arm: () {
            asked++;
            return armed.future;
          },
        );
        Future<void> after(Finder said) async {
          await settle(tester);
          expect(find.byType(SnackBar), findsNothing);
          armed.complete(true);
          await settle(tester);
          expect(said, findsOneWidget);
          ScaffoldMessenger.of(tester.element(find.byType(WakeScreen))).removeCurrentSnackBar();
          await tester.pumpAndSettle();
          armed = Completer();
        }

        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Speichern'));
        await after(find.text(said));

        // aus und wieder an
        waker.ahead.add((alarmId: id, atMs: ten.millisecondsSinceEpoch, lastMs: ten.millisecondsSinceEpoch));
        await tester.tap(find.byType(Switch).first);
        await after(find.textContaining('ist aus, auch an den nächsten Tagen.'));
        waker.ahead.clear();
        await tester.tap(find.byType(Switch).first);
        await after(find.text(said));

        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Wecker löschen'));
        await tester.pumpAndSettle();
        await after(find.text('Gelöscht: Wecker um 10:00'));
        expect(asked, 4);
      });

      testWidgets('ließ er sich nicht stellen, steht da keine Klingelzeit', (tester) async {
        tall(tester);
        await alarm(tester, await target(tester), at: 10 * 60);
        addTearDown(() => wakeFailed.value = false);
        await showWake(tester, arm: () async => !(wakeFailed.value = true));
        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(find.text('Gespeichert, aber nicht gestellt. Schließ Kriegich und öffne es neu.'), findsOneWidget);
        expect(find.textContaining('Klingelt heute'), findsNothing);
      });

      testWidgets('kurz vor einem gesperrten gestellt: der gesperrte übernimmt, und das steht da', (tester) async {
        tall(tester);
        final t = await target(tester);
        final first = await alarm(tester, t, at: 10 * 60, days: 127);
        await alarm(tester, t, at: 9 * 60 + 55, days: 127);
        waker.frozen.add(held(first, t, ten.millisecondsSinceEpoch));
        await showWake(tester);
        const line = 'Diesmal übernimmt der Wecker um 10:00, sobald er dran ist. Dann zählt nur sein Gegenstand.';
        await tester.tap(find.text('09:55'));
        await settle(tester);
        expect(find.text(line.replaceFirst('10:00', shown('2026-12-09', 10))), findsOneWidget);
        await tester.binding.handlePopRoute();
        await settle(tester);
        // der gesperrte selbst wird von niemandem unterbrochen
        await tester.tap(find.text('10:00'));
        await settle(tester);
        expect(find.textContaining('Diesmal übernimmt'), findsNothing);
      });

      testWidgets('neu gestellt: Editor und Snackbar sagen, wann, und um 10:00 heißt es morgen', (tester) async {
        tall(tester);
        final t = await target(tester);
        await alarm(tester, t, at: 10 * 60);
        final row = (await tester.runAsync(db.liveAlarms))!.single;
        var clock = wednesday;
        await showWake(tester, now: () => clock);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        expect(find.text(said), findsOneWidget);
        // TalkBack läse die Restzeit sonst jede Minute vor
        expect(tester.getSemantics(find.text(said)).label, 'Klingelt heute um ${shown('2026-12-09', 10)}.');
        clock = wednesday.add(const Duration(minutes: 1));
        await tester.pump(const Duration(seconds: 61));
        await settle(tester);
        expect(find.text('Klingelt heute um ${shown('2026-12-09', 10)}, in 29 Minuten.'), findsOneWidget);
        clock = ten;
        await tester.pump(const Duration(seconds: 61));
        await settle(tester);
        expect(find.text('Klingelt morgen um ${shown('2026-12-10', 10)}, in 24 Stunden.'), findsOneWidget);
        clock = wednesday;
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(find.text(said), findsOneWidget);
        expect((await tester.runAsync(db.liveAlarms))!.single.timeMin, row.timeMin);
      });

      testWidgets('gesperrt und verschoben: die neue Zeit gilt sofort', (tester) async {
        tall(tester);
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60);
        waker.frozen.add(held(id, t, ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        expect(find.text(said), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Uhrzeit 10:00, ändern'));
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(TimePickerDialog))).pop(const TimeOfDay(hour: 10, minute: 10));
        await settle(tester);
        final moved = 'Klingelt heute um ${shown('2026-12-09', 10, 10)}, in 40 Minuten.';
        expect(find.text(moved), findsOneWidget);
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(waker.released, [id]);
        expect(find.text(moved), findsOneWidget);
      });

      testWidgets('nur der Gegenstand geändert: der gesperrte bleibt, wie er ist', (tester) async {
        tall(tester);
        final t = await target(tester);
        await target(tester, 'Kühlschrank');
        final id = await alarm(tester, t, at: 10 * 60);
        waker.frozen.add(held(id, t, ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Kühlschrank'));
        await tester.pump();
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(waker.released, isEmpty);
        expect(
          find.text(
            'Der Wecker um ${shown('2026-12-09', 10)} klingelt noch wie bisher, '
            'danach morgen um ${shown('2026-12-10', 10)}.',
          ),
          findsOneWidget,
        );
      });

      testWidgets('gelöscht und der Hauptschalter: beides gibt frei', (tester) async {
        tall(tester);
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60);
        waker.frozen.add(held(id, t, ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        expect(waker.released, [null]);
        expect(find.textContaining('klingelt noch'), findsNothing);
        expect(find.text('Aus. Kein Wecker klingelt.'), findsOneWidget);
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Wecker löschen'));
        await settle(tester);
        expect(waker.released, [null, null, id]);
        expect(find.text('Gelöscht: Wecker um 10:00'), findsOneWidget);
      });

      testWidgets('Freigeben klemmt: die Seite sagt, dass er noch klingelt', (tester) async {
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60);
        waker.frozen.add(held(id, t, ten.millisecondsSinceEpoch));
        waker.releaseFails = true;
        await showWake(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(
          find.text('Der Wecker um ${shown('2026-12-09', 10)} klingelt noch. Die Änderung gilt danach.'),
          findsOneWidget,
        );
      });

      testWidgets('vorab abgeschaltet: der Editor verspricht heute nichts', (tester) async {
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        expect(find.text('Klingelt morgen um ${shown('2026-12-10', 10)}, in 24 Stunden 30 Minuten.'), findsOneWidget);
      });

      testWidgets('eine laufende Reihe verschluckt ihn: Hinweis wie im Editor statt der Uhrzeit', (tester) async {
        tall(tester);
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60, days: 127);
        await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false))));
        final start = berlin('2026-12-09', 9).millisecondsSinceEpoch;
        waker.frozen.add(held('reihe', t, start, nextMs: start + 7200000, lastMs: start + 7200000));
        await showWake(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(
          find.descendant(of: find.byType(SnackBar), matching: find.textContaining('Klingelt heute')),
          findsNothing,
        );
        expect(
          find.text('Dieser Wecker klingelt nur, wenn der Wecker um ${shown('2026-12-09', 9)} dann schon vorbei ist.'),
          findsOneWidget,
        );
      });

      testWidgets('verschoben, dann den alten Termin abgeschaltet: der neue steht überall', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60 + 10);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        final at = shown('2026-12-09', 10, 10);
        expect(find.text('Klingelt heute um $at,\nin 40 Minuten'), findsOneWidget);
        await tester.tap(find.text('10:10'));
        await settle(tester);
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(find.text('Klingelt heute um $at, in 40 Minuten.'), findsOneWidget);
      });
    });

    group('vor dem Klingeln ausmachen', () {
      final ten = berlin('2026-12-09', 10);
      Ahead rings(String id, DateTime at, [int minutes = 0]) => (
        alarmId: id,
        atMs: at.millisecondsSinceEpoch,
        lastMs: at.add(Duration(minutes: minutes)).millisecondsSinceEpoch,
      );
      final off = find.text('Für heute ausmachen');
      final bar = find.byType(SnackBar);

      testWidgets('ein Tipp, dann steht es an der Karte des Weckers, und es geht zurück', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.ahead.add(rings(id, ten));
        var armed = 0;
        await showWake(
          tester,
          arm: () async {
            armed++;
            return true;
          },
        );
        expect(find.text('Klingelt heute um'), findsOneWidget);
        expect(find.bySemanticsLabel('Wecker um ${shown('2026-12-09', 10)} für heute ausmachen'), findsOneWidget);
        // als Erstes auf der Seite
        expect(tester.getTopLeft(off).dy, lessThan(tester.getTopLeft(find.text('Wecker').last).dy));

        await tester.tap(off);
        await settle(tester);
        expect(waker.gone, [(alarmId: id, atMs: ten.millisecondsSinceEpoch)]);
        expect(armed, 1);
        expect(off, findsNothing);
        final again = 'morgen um ${shown('2026-12-10', 10)}';
        expect(
          find.text('Der Wecker um ${shown('2026-12-09', 10)} ist aus und klingelt wieder $again.'),
          findsOneWidget,
        );
        expect(find.text('Heute aus, wieder $again'), findsOneWidget);
        // er selbst bleibt an
        expect((await tester.runAsync(db.liveAlarms))!.single.on, isTrue);

        await tester.tap(find.text('Rückgängig'));
        await settle(tester);
        expect(waker.gone, isEmpty);
        expect(off, findsOneWidget);
        expect(find.textContaining('Heute aus'), findsNothing);
        expect(find.text('Klingelt heute um ${shown('2026-12-09', 10)}, in 30 Minuten.'), findsOneWidget);
      });

      testWidgets('auch später an der Karte zurückzunehmen', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        // in der Vorab-Meldung ausgemacht, während die Seite offen war
        waker.ahead.add(rings(id, ten));
        await showWake(tester);
        await waker.turnOff((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await settle(tester);
        expect(off, findsNothing);
        expect(find.textContaining('Heute aus, wieder morgen'), findsOneWidget);
        await tester.tap(find.text('Doch klingeln'));
        await settle(tester);
        expect(waker.gone, isEmpty);
        expect(off, findsOneWidget);
        expect(bar, findsOneWidget);
      });

      testWidgets('danach steht der nächste da, ein Doppeltipp trifft ihn nicht', (tester) async {
        tall(tester);
        final t = await target(tester);
        final first = await alarm(tester, t, at: 10 * 60);
        final second = await alarm(tester, t, at: 11 * 60, count: 4);
        waker.ahead.addAll([rings(first, ten), rings(second, berlin('2026-12-09', 11), 15)]);
        await showWake(tester);
        await tester.tap(off);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        await tester.tap(off, warnIfMissed: false);
        await settle(tester);
        expect(waker.gone.single.alarmId, first);
        final eleven = shown('2026-12-09', 11);
        expect(
          find.text('Der Wecker um ${shown('2026-12-09', 10)} ist aus. Um $eleven klingelt noch einer.'),
          findsOneWidget,
        );
        expect(find.text('Klingelt heute von'), findsOneWidget);
        expect(find.text('$eleven bis ${shown('2026-12-09', 11, 15)}'), findsWidgets);
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(off);
        await settle(tester);
        expect(waker.gone, hasLength(2));
        expect(off, findsNothing);
      });

      testWidgets('zwei auf derselben Minute: der andere rückt nach und steht da', (tester) async {
        tall(tester);
        final t = await target(tester);
        final a = await alarm(tester, t, at: 10 * 60);
        final b = await alarm(tester, t, at: 10 * 60);
        waker.ahead.add(rings(a, ten));
        await showWake(
          tester,
          arm: () async {
            if (waker.ahead.isEmpty) waker.ahead.add(rings(b, ten));
            return true;
          },
        );
        await tester.tap(off);
        await settle(tester);
        expect(off, findsOneWidget);
        expect(find.textContaining('klingelt noch einer.'), findsOneWidget);
      });

      testWidgets('im selben Moment losgeklingelt oder Kanal klemmt: ein Satz, nichts behauptet', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.ahead.add(rings(id, ten));
        waker.late = true;
        await showWake(tester);
        await tester.tap(off);
        await settle(tester);
        expect(find.text('Zu spät, seine Uhrzeit ist schon da.'), findsOneWidget);
        expect(find.textContaining('ist aus'), findsNothing);
        waker
          ..late = false
          ..armFails = true;
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(off);
        await settle(tester);
        expect(find.text('Das hat nicht geklappt. Tipp noch mal.'), findsOneWidget);
        expect(off, findsOneWidget);
      });

      testWidgets('ausgeschaltet: gilt auch morgen, „Nur heute“ lässt ihn an', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.ahead.add(rings(id, ten));
        await showWake(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(waker.released, [id]);
        expect(
          find.text('Der Wecker um ${shown('2026-12-09', 10)} ist aus, auch an den nächsten Tagen.'),
          findsOneWidget,
        );
        expect((await tester.runAsync(db.liveAlarms))!.single.on, isFalse);
        await tester.tap(find.text('Nur heute'));
        await settle(tester);
        expect((await tester.runAsync(db.liveAlarms))!.single.on, isTrue);
        expect(waker.gone.single.alarmId, id);
        expect(find.textContaining('Heute aus, wieder morgen'), findsOneWidget);
      });

      testWidgets('aus und wieder an: er klingelt heute doch', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        expect(find.textContaining('Heute aus'), findsOneWidget);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(waker.released, [id, id]);
        expect(waker.gone, isEmpty);
        expect(find.textContaining('Heute aus'), findsNothing);
        expect(find.text('Klingelt heute um ${shown('2026-12-09', 10)}, in 30 Minuten.'), findsOneWidget);
      });

      testWidgets('auch „Wecker in Kriegich“ aus und an hebt es auf', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        // das Freigeben beim Ausschalten ging verloren
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        expect(waker.released, [null, null]);
        expect(waker.gone, isEmpty);
      });

      testWidgets('nur der Gegenstand geändert: er bleibt heute aus', (tester) async {
        tall(tester);
        final t = await target(tester);
        await target(tester, 'Kühlschrank');
        final id = await alarm(tester, t, at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.text('10:00'));
        await settle(tester);
        await tester.tap(find.text('Kühlschrank'));
        await tester.pump();
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(waker.released, isEmpty);
        expect(find.textContaining('Heute aus'), findsOneWidget);
      });

      testWidgets('verschoben und zurück auf die alte Zeit: er klingelt heute', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        for (final (from, to) in [('10:00', 10), ('10:10', 0)]) {
          await tester.tap(find.text(from));
          await settle(tester);
          await tester.tap(find.bySemanticsLabel('Uhrzeit $from, ändern'));
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(TimePickerDialog))).pop(TimeOfDay(hour: 10, minute: to));
          await settle(tester);
          await tester.tap(find.text('Speichern'));
          await settle(tester);
        }
        expect(waker.gone, isEmpty);
        expect(find.text('Klingelt heute um ${shown('2026-12-09', 10)}, in 30 Minuten.'), findsOneWidget);
      });

      testWidgets('ausgemacht und ein zweiter auf derselben Minute: oben steht der zweite', (tester) async {
        final t = await target(tester);
        final first = await alarm(tester, t, at: 16 * 60);
        await alarm(tester, t, at: 16 * 60);
        waker.gone.add((alarmId: first, atMs: berlin('2026-12-09', 16).millisecondsSinceEpoch));
        await showWake(tester);
        expect(find.text('Klingelt heute um ${shown('2026-12-09', 16)},\nin 6 Stunden 30 Minuten'), findsOneWidget);
      });

      testWidgets('klingelt derselbe Wecker gerade, gibt es kein „Doch klingeln“', (tester) async {
        tall(tester);
        final t = await target(tester);
        final id = await alarm(tester, t, at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        waker.frozen.add(held(id, t, wednesday.millisecondsSinceEpoch - 60000));
        await showWake(tester);
        expect(find.textContaining('Heute aus'), findsOneWidget);
        expect(find.text('Doch klingeln'), findsNothing);
      });

      testWidgets('Doppeltipp auf „Doch klingeln“ sagt nicht „Zu spät“', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        await tester.tap(find.text('Doch klingeln'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Doch klingeln'));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
          expect(find.textContaining('Zu spät'), findsNothing);
        }
        await settle(tester);
        expect(waker.gone, isEmpty);
      });

      testWidgets('Schalter nicht gespeichert: er springt zurück und sagt es', (tester) async {
        tall(tester);
        await alarm(tester, await target(tester), at: 10 * 60);
        await showWake(tester);
        for (final (toggle, table) in [(find.byType(Switch).last, 'settings'), (find.byType(Switch).first, 'alarms')]) {
          await block(tester, 'UPDATE', table);
          await tester.tap(toggle);
          await settle(tester);
          expect(tester.widget<Switch>(toggle).value, isTrue);
          expect(find.text(notSaved), findsOneWidget);
          expect(find.text('Aus, keiner klingelt'), findsNothing);
          expect(waker.released, isEmpty);
          await unblock(tester);
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
        }
      });

      testWidgets('kurz vor Mitternacht heißt es morgen', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 5 * 60, days: 127);
        waker.ahead.add(rings(id, berlin('2026-12-10', 5)));
        await showWake(tester, now: () => berlin('2026-12-09', 23, 40));
        expect(find.text('Klingelt morgen um'), findsOneWidget);
        await tester.tap(find.text('Für morgen ausmachen'));
        await settle(tester);
        expect(find.text('Morgen aus, wieder am Freitag um ${shown('2026-12-11', 5)}'), findsOneWidget);
      });

      testWidgets('kommt erst sechs Stunden vorher und geht zur Uhrzeit wieder', (tester) async {
        tall(tester);
        final id = await alarm(tester, await target(tester), at: 16 * 60);
        final four = berlin('2026-12-09', 16);
        var clock = wednesday;
        await showWake(tester, now: () => clock);
        expect(off, findsNothing);
        waker.ahead.add(rings(id, four));
        clock = berlin('2026-12-09', 10);
        await tester.pump(const Duration(minutes: 30, seconds: 2));
        await settle(tester);
        expect(off, findsOneWidget);
        await tester.tap(off);
        await settle(tester);
        expect(find.textContaining('Heute aus'), findsOneWidget);
        waker.gone.clear();
        clock = four;
        await tester.pump(const Duration(hours: 6, seconds: 2));
        await settle(tester);
        expect(find.textContaining('Heute aus'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('hinter der Zeit eines geänderten Weckers steht kein altes „Heute aus“', (tester) async {
        final id = await alarm(tester, await target(tester), at: 10 * 60 + 10);
        waker.gone.add((alarmId: id, atMs: ten.millisecondsSinceEpoch));
        await showWake(tester);
        expect(find.textContaining('Heute aus'), findsNothing);
      });

      for (final (look, scale) in [
        for (final look in Brightness.values)
          for (final scale in [1.0, 2.0]) (look, scale),
      ]) {
        testWidgets('Karte und Rücknahme bei ${(scale * 100).round()} %, ${look.name}', (tester) async {
          phone(tester);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final semantics = tester.ensureSemantics();
          final t = await target(tester);
          final a = await alarm(tester, t, at: 10 * 60);
          final b = await alarm(tester, t, at: 11 * 60, count: 4);
          waker.ahead.add(rings(b, berlin('2026-12-09', 11), 15));
          waker.gone.add((alarmId: a, atMs: ten.millisecondsSinceEpoch));
          await tester.pumpWidget(
            RepaintBoundary(
              key: pictureFrame,
              child: app(
                look: look,
                WakeScreen(
                  arm: () async => true,
                  db: db,
                  notifier: FakeNotifier(),
                  waker: waker,
                  vision: vision,
                  lens: () => lens,
                  now: () => wednesday,
                ),
              ),
            ),
          );
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.ancestor(of: off, matching: find.byType(FilledButton))).height,
            greaterThanOrEqualTo(60),
          );
          final name = 'vorher-aus-${look.name}-${(scale * 100).round()}';
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, '$name-oben');
          await tester.scrollUntilVisible(find.text('Doch klingeln'), 150, scrollable: find.byType(Scrollable).first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await takePicture(tester, '$name-unten');
          semantics.dispose();
        });
      }
    });

    test('mehrere gesperrte: der früheste übernimmt, eine Reihe heißt Reihe', () {
      final early = berlin('2026-12-09', 10).millisecondsSinceEpoch;
      final late = early + 600000;
      final ring = (
        atMs: early - 60000,
        before: const <Locked>[],
        behind: const <Locked>[],
        cut: [
          held('b', 't', late),
          held('a', 't', early, lastMs: late),
        ],
      );
      expect(
        cutLine(ring),
        'Diesmal übernimmt die Reihe um ${ringClock(early)}, sobald sie dran ist. Dann zählt nur ihr Gegenstand.',
      );
      expect(cutLine((atMs: early, before: const [], cut: const [], behind: const [])), isNull);
    });

    testWidgets('noch laufende Reihe: ein einzelner fällt aus, eine längere Reihe wartet', (tester) async {
      final nine = berlin('2026-12-09', 9).millisecondsSinceEpoch;
      final late = nine + 90 * 60000;
      final ring = (
        atMs: nine + 60 * 60000,
        before: const <Locked>[],
        cut: const <Locked>[],
        behind: [held('r', 't', nine, lastMs: late)],
      );
      await alarm(tester, await target(tester), at: 10 * 60, days: 127);
      final own = (await tester.runAsync(db.liveAlarms))!.single;
      expect(behindLine(ring, own), startsWith('Dieser Wecker klingelt nur, wenn der Wecker um ${ringClock(nine)}'));
      expect(behindLine(ring, own.copyWith(count: 2, gapMin: 30)), startsWith('Diese Reihe klingelt nur, wenn'));
      expect(
        behindLine(ring, own.copyWith(count: 3, gapMin: 60)),
        'Diese Reihe wartet, solange der Wecker um ${ringClock(nine)} noch läuft. Ein Foto beendet dann beide.',
      );
    });

    test('wann er klingelt: Tag, Uhrzeit und Restzeit', () {
      String line(DateTime at) =>
          ringLine((atMs: at.millisecondsSinceEpoch, before: const [], cut: const [], behind: const []), wednesday);
      expect(line(wednesday.add(const Duration(seconds: 20))), endsWith(', in weniger als 1 Minute.'));
      expect(line(berlin('2026-12-09', 10, 30)), endsWith(', in 1 Stunde.'));
      expect(line(berlin('2026-12-09', 11, 31)), endsWith(', in 2 Stunden 1 Minute.'));
      expect(line(berlin('2026-12-10', 6, 30)), 'Klingelt morgen um ${shown('2026-12-10', 6, 30)}, in 21 Stunden.');
      expect(line(berlin('2026-12-12', 9)), 'Klingelt am Samstag um ${shown('2026-12-12', 9)}, in 3 Tagen.');
      expect(line(berlin('2026-12-16', 9)), 'Klingelt nächsten Mittwoch um ${shown('2026-12-16', 9)}, in 7 Tagen.');
    });

    test('Restzeit: aufgerundet, Einzahl und Mehrzahl, ab übermorgen in Tagen', () {
      String left(Duration ahead) => timeLeft(wednesday.add(ahead).millisecondsSinceEpoch, wednesday);
      expect(left(const Duration(seconds: 59)), 'in weniger als 1 Minute');
      expect(left(Duration.zero), 'in weniger als 1 Minute');
      expect(left(const Duration(minutes: 1)), 'in 1 Minute');
      expect(left(const Duration(minutes: 3, seconds: 1)), 'in 4 Minuten');
      expect(left(const Duration(minutes: 59, seconds: 1)), 'in 1 Stunde');
      expect(left(const Duration(minutes: 61)), 'in 1 Stunde 1 Minute');
      expect(left(const Duration(hours: 7, minutes: 20)), 'in 7 Stunden 20 Minuten');
      expect(left(const Duration(hours: 37)), 'in 37 Stunden');
      expect(left(const Duration(hours: 45)), 'in 2 Tagen');
      expect(left(const Duration(days: 7)), 'in 7 Tagen');
    });

    test('in der Nacht der Zeitumstellung zählt die echte Zeit', () {
      String left(DateTime from, DateTime at) => timeLeft(at.millisecondsSinceEpoch, from);
      expect(left(berlin('2027-03-27', 23), berlin('2027-03-28', 6, 30)), 'in 6 Stunden 30 Minuten');
      expect(left(berlin('2027-10-30', 23), berlin('2027-10-31', 6, 30)), 'in 8 Stunden 30 Minuten');
    });

    group('Restzeit oben', () {
      final four = berlin('2026-12-09', 16);
      String head(String left) => 'Klingelt heute um ${shown('2026-12-09', 16)},\n$left';

      testWidgets('läuft zur vollen Minute mit, TalkBack liest sie nicht von selbst', (tester) async {
        await alarm(tester, await target(tester), at: 16 * 60);
        var clock = wednesday.add(const Duration(seconds: 40));
        await showWake(tester, now: () => clock);
        final line = find.text(head('in 6 Stunden 30 Minuten'));
        expect(line, findsOneWidget);
        expect(tester.getSemantics(line), isSemantics(label: head('in 6 Stunden 30 Minuten'), isLiveRegion: false));
        clock = wednesday.add(const Duration(seconds: 59));
        await tester.pump(const Duration(seconds: 19));
        expect(line, findsOneWidget);
        clock = wednesday.add(const Duration(minutes: 1));
        await tester.pump(const Duration(seconds: 2));
        expect(find.text(head('in 6 Stunden 29 Minuten')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('in den sechs Stunden davor steht sie nur in der Karte', (tester) async {
        final id = await alarm(tester, await target(tester), at: 10 * 60);
        final ten = berlin('2026-12-09', 10);
        waker.ahead.add((alarmId: id, atMs: ten.millisecondsSinceEpoch, lastMs: ten.millisecondsSinceEpoch));
        var clock = wednesday;
        await showWake(tester, now: () => clock);
        expect(find.text('in 30 Minuten'), findsOneWidget);
        expect(find.textContaining('Klingelt'), findsOneWidget);
        expect(find.text('Keiner gestellt'), findsNothing);
        expect(
          tester.getSemantics(find.text('in 30 Minuten')),
          isSemantics(label: 'Klingelt heute um\n${shown('2026-12-09', 10)}\nin 30 Minuten', isLiveRegion: false),
        );
        clock = ten.subtract(const Duration(seconds: 59));
        await tester.pump(const Duration(seconds: 61));
        expect(find.text('in weniger als 1 Minute'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('ruht unsichtbar und stimmt danach sofort', (tester) async {
        await alarm(tester, await target(tester), at: 16 * 60);
        var clock = wednesday;
        var asked = 0;
        await showWake(
          tester,
          now: () {
            asked++;
            return clock;
          },
        );
        for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
        var before = asked;
        clock = wednesday.add(const Duration(minutes: 5));
        await tester.pump(const Duration(minutes: 5));
        expect(asked, before);
        for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump();
        expect(find.text(head('in 6 Stunden 25 Minuten')), findsOneWidget);
        await settle(tester);

        final nav = Navigator.of(tester.element(find.byType(WakeScreen)));
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())));
        await tester.pumpAndSettle();
        before = asked;
        clock = wednesday.add(const Duration(minutes: 9));
        await tester.pump(const Duration(minutes: 4));
        expect(asked, before);
        nav.pop();
        await tester.pump();
        await tester.pump();
        expect(find.text(head('in 6 Stunden 21 Minuten')), findsOneWidget);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('nicht gestellt: dann verspricht die Seite keine Zeit', (tester) async {
        await alarm(tester, await target(tester), at: 16 * 60);
        await showWake(tester);
        expect(find.textContaining('Klingelt heute'), findsOneWidget);
        wakeFailed.value = true;
        addTearDown(() => wakeFailed.value = false);
        await tester.pump();
        expect(find.textContaining('Klingelt heute'), findsNothing);
        expect(find.text('Keiner gestellt'), findsNothing);
      });

      testWidgets('die Uhr zurückgestellt: nach der Rückkehr stimmen Tag und Restzeit', (tester) async {
        await alarm(tester, await target(tester), at: 16 * 60);
        var clock = wednesday;
        await showWake(tester, now: () => clock);
        clock = berlin('2026-12-08', 9, 30);
        waker.upcoming = four.millisecondsSinceEpoch;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await settle(tester);
        expect(find.text('Klingelt morgen um ${shown('2026-12-09', 16)},\nin 30 Stunden 30 Minuten'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      for (final scale in [1.0, 2.0]) {
        testWidgets('nichts rutscht, wenn sie kürzer wird, bei ${(scale * 100).round()} %', (tester) async {
          phone(tester);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await alarm(tester, await target(tester), at: 17 * 60);
          var clock = wednesday.add(const Duration(minutes: 29));
          await showWake(tester, now: () => clock);
          final add = find.byIcon(Icons.add_rounded);
          final at = tester.getTopLeft(add);
          expect(find.textContaining('in 7 Stunden 1 Minute'), findsOneWidget);
          clock = wednesday.add(const Duration(minutes: 30));
          await tester.pump(const Duration(seconds: 61));
          expect(find.textContaining(RegExp(r'in 7 Stunden$')), findsOneWidget);
          expect(tester.getTopLeft(add), at);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        });
      }
    });

    testWidgets('Kanal klemmt: Nächster aus Dart allein, Liste steht', (tester) async {
      await alarm(tester, await target(tester), at: 10 * 60);
      waker.lockedFails = true;
      await showWake(tester);
      expect(find.text('Mo–Fr'), findsOneWidget);
      expect(find.text('Kaffeemaschine'), findsOneWidget);
      expect(find.text('Klingelt heute um ${shown('2026-12-09', 10)},\nin 30 Minuten'), findsOneWidget);
    });

    testWidgets('Schalter aus mit gesperrtem Termin: „Aus ab …“', (tester) async {
      final t = await target(tester);
      final id = await alarm(tester, t, at: 10 * 60);
      await tester.runAsync(() => db.setWakeOn(false));
      waker.frozen.add(held(id, t, berlin('2026-12-09', 10).millisecondsSinceEpoch));
      await showWake(tester);
      expect(find.text('Aus ab ${shown('2026-12-09', 10, 1)}.'), findsOneWidget);
      expect(find.text('Aus. Kein Wecker klingelt.'), findsNothing);
    });

    testWidgets('Kontingent klemmt: Liste steht, Zeile Notabschaltung fehlt', (tester) async {
      await alarm(tester, await target(tester));
      waker.quotaFails = true;
      await showWake(tester);
      expect(find.text('Mo–Fr'), findsOneWidget);
      expect(find.text('Kaffeemaschine'), findsOneWidget);
      expect(find.textContaining('Notabschaltung:'), findsNothing);
    });

    testWidgets('zurückgeholter Wecker ohne Gegenstand: „Gegenstand fehlt“', (tester) async {
      final t = await target(tester);
      final id = await alarm(tester, t);
      await tester.runAsync(() async {
        await db.deleteAlarm(id);
        await db.deleteTarget(t, model: 'mnv2-1');
        await db.restoreAlarm(id);
      });
      await showWake(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Gegenstand fehlt'), findsOneWidget);
    });

    testWidgets('Speichern oder Löschen scheitert: Satz da, Eingabe da, der zweite Tipp klappt', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester));
      await showWake(tester);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.text('Mo'));
      await block(tester, 'UPDATE', 'alarms');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('Montag')), isSemantics(isSelected: false));
      expect((await tester.runAsync(db.liveAlarms))!.single.weekdays, 31);
      await unblock(tester);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.byType(AlarmEditorScreen), findsNothing);
      expect(find.text(notSaved), findsNothing);
      expect((await tester.runAsync(db.liveAlarms))!.single.weekdays, 30);

      await tester.tap(find.text('06:30'));
      await settle(tester);
      await block(tester, 'UPDATE', 'alarms');
      await tester.tap(find.text('Wecker löschen'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.byType(AlarmEditorScreen), findsOneWidget);
      await unblock(tester);
      await tester.tap(find.text('Wecker löschen'));
      await settle(tester);
      expect(await tester.runAsync(db.liveAlarms), isEmpty);
    });

    testWidgets('gespeichert, aber nicht gestellt: der Editor geht zu, und niemand sagt, es sei nichts gespeichert', (
      tester,
    ) async {
      tall(tester);
      await alarm(tester, await target(tester));
      await showWake(tester, arm: () async => false);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.text('Mo'));
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.byType(AlarmEditorScreen), findsNothing);
      expect(find.text('Gespeichert, aber nicht gestellt. Schließ Kriegich und öffne es neu.'), findsOneWidget);
      expect(find.text(notSaved), findsNothing);
      expect((await tester.runAsync(db.liveAlarms))!.single.weekdays, 30);
    });

    testWidgets('Zurück mitten im Speichern: weder zu noch gefragt', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester));
      await showWake(tester);
      // erst unverändert, dann mit einem Tag weniger
      for (final change in [false, true]) {
        await tester.tap(find.text('06:30'));
        await settle(tester);
        if (change) await tester.tap(find.text('Mo'));
        await tester.pump();
        final go = await holdDb(tester);
        await tester.tap(find.text('Speichern'));
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Änderungen verwerfen?'), findsNothing);
        expect(find.byType(AlarmEditorScreen), findsOneWidget);
        go.complete();
        await settle(tester);
        expect(find.byType(AlarmEditorScreen), findsNothing);
        expect(find.byType(WakeScreen), findsOneWidget);
        expect((await tester.runAsync(db.liveAlarms))!.single.weekdays, change ? 30 : 31);
      }
    });

    testWidgets('neuer Wecker, beim Speichern auf die Uhrzeit getippt: keine Uhr, kein zweiter Wecker', (tester) async {
      final speech = tester.ensureSemantics();
      tall(tester);
      await target(tester);
      await showWake(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
      final time = find.bySemanticsLabel(RegExp(r'^Uhrzeit .*, ändern$'));
      final go = await holdDb(tester);
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      await tester.tap(time, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(TimePickerDialog), findsNothing);
      expect(tester.getSemantics(time).getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      go.complete();
      await settle(tester);
      expect(find.text(notSaved), findsNothing);
      expect(find.byType(AlarmEditorScreen), findsNothing);
      expect(find.byType(WakeScreen), findsOneWidget);
      expect(await tester.runAsync(db.liveAlarms), hasLength(1));
      speech.dispose();
    });

    const everyDay = 'Klingelt jeden Tag. Tipp Tage an, wenn er nur dann klingeln soll.';

    testWidgets('Editor sperrt ohne Gegenstand; ohne angetippten Tag klingelt er jeden Tag', (tester) async {
      tall(tester);
      await showWake(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
      expect(find.text('„Geht heute nicht“ nach'), findsOneWidget);
      expect(find.textContaining('Notausgang'), findsNothing);

      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.text('Richte noch einen Gegenstand ein.'), findsOneWidget);
      expect(find.text('Richte dafür zuerst einen Gegenstand ein.'), findsOneWidget);
      expect(await tester.runAsync(db.liveAlarms), isEmpty);

      await tester.binding.handlePopRoute();
      await settle(tester);
      await target(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
      expect(find.text(everyDay), findsOneWidget);
      expect(tester.getSemantics(find.text(everyDay)), isSemantics(isLiveRegion: true));
      for (final day in ['Montag', 'Sonntag']) {
        expect(tester.getSemantics(find.bySemanticsLabel(day)), isSemantics(isSelected: false));
      }
      expect(find.text('Klingelt morgen um ${shown('2026-12-10', 6, 30)}, in 21 Stunden.'), findsOneWidget);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final saved = (await tester.runAsync(db.liveAlarms))!.single;
      expect((saved.weekdays, saved.timeMin), (127, 6 * 60 + 30));
      expect((await tester.runAsync(db.prefs))!.wakeOn, isTrue);
      expect(find.text('täglich · 4-mal alle 5\u00a0min'), findsOneWidget);
    });

    testWidgets('Tage antippen und wieder leeren, ein täglicher öffnet ohne angetippten Tag', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester), days: 127);
      await showWake(tester);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      expect(find.text(everyDay), findsOneWidget);
      await tester.tap(find.text('Mo'));
      await settle(tester);
      expect(find.text(everyDay), findsNothing);
      expect(tester.getSemantics(find.bySemanticsLabel('Montag')), isSemantics(isSelected: true));
      expect(find.text('Klingelt am Montag um ${shown('2026-12-14', 6, 30)}, in 5 Tagen.'), findsOneWidget);
      await tester.tap(find.text('Mo'));
      await settle(tester);
      expect(find.text(everyDay), findsOneWidget);
      // wieder wie vorher, also nichts zu verwerfen
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(AlarmEditorScreen), findsNothing);

      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.text('Mo'));
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect((await tester.runAsync(db.liveAlarms))!.single.weekdays, 1);
      expect(find.text('Mo'), findsOneWidget);
    });

    testWidgets('ohne angetippten Tag zählt der Zusammenstoß an jedem Tag', (tester) async {
      tall(tester);
      final t = await target(tester);
      await alarm(tester, t, at: 6 * 60 + 40, days: 64);
      await tester.pumpWidget(
        app(
          AlarmEditorScreen(
            db: db,
            waker: waker,
            vision: vision,
            shelf: ToneShelf(waker, db),
            lens: () => lens,
            now: () => wednesday,
          ),
        ),
      );
      await settle(tester);
      expect(find.textContaining('06:40 klingelt nur, wenn'), findsOneWidget);
    });

    testWidgets('fester Gegenstand ist weg: „Such dir noch einen Gegenstand aus.“', (tester) async {
      tall(tester);
      final t = await target(tester);
      await target(tester, 'Kühlschrank');
      final id = await alarm(tester, t);
      await tester.runAsync(() async {
        await db.deleteAlarm(id);
        await db.deleteTarget(t, model: 'mnv2-1');
        await db.restoreAlarm(id);
      });
      await showWake(tester);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.text('Such dir noch einen Gegenstand aus.'), findsOneWidget);
      expect(find.byType(AlarmEditorScreen), findsOneWidget);
    });

    testWidgets('Sperrfrist: später „Geht heute nicht“ gilt erst danach, Ausschalten sofort', (tester) async {
      tall(tester);
      final t = await target(tester);
      final id = await alarm(tester, t);
      waker.frozen.add(held(id, t, berlin('2026-12-10', 6, 30).millisecondsSinceEpoch));
      await showWake(tester);

      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.byTooltip('Eine Minute mehr'));
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(
        find.text(
          'Der Wecker um ${shown('2026-12-10', 6, 30)} klingelt noch wie bisher, '
          'danach am Freitag um ${shown('2026-12-11', 6, 30)}.',
        ),
        findsOneWidget,
      );
      expect((await tester.runAsync(db.liveAlarms))!.single.escapeMin, 6);

      ScaffoldMessenger.of(tester.element(find.byType(WakeScreen))).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch).first);
      await settle(tester);
      expect(find.textContaining('klingelt noch'), findsNothing);
      expect((await tester.runAsync(db.liveAlarms))!.single.on, isFalse);
    });

    testWidgets('Hauptschalter aus: Einrichtung und Speichern sagen, dass nichts klingelt', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester));
      await tester.runAsync(() => db.setWakeOn(false));
      await showWake(tester);
      expect(find.text('Rechte sind alle da.'), findsOneWidget);
      expect(find.text('Alle Wecker sind ausgeschaltet.'), findsOneWidget);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.tap(find.byTooltip('Eine Minute mehr'));
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text('Klingelt erst, wenn „Wecker in Kriegich“ an ist.'), findsNothing);
      expect(find.text('Gespeichert. Klingelt erst, wenn „Wecker in Kriegich“ an ist.'), findsOneWidget);

      ScaffoldMessenger.of(tester.element(find.byType(WakeScreen))).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Einschalten'));
      await settle(tester);
      expect(find.text('Alle Wecker sind ausgeschaltet.'), findsNothing);
      expect((await tester.runAsync(db.prefs))!.wakeOn, isTrue);
    });

    testWidgets('Löschen mit Rückgängig', (tester) async {
      await alarm(tester, await target(tester));
      await showWake(tester);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.scrollUntilVisible(find.text('Wecker löschen'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Wecker löschen'));
      await settle(tester);
      expect(find.text('Gelöscht: Wecker um 06:30'), findsOneWidget);
      expect(find.textContaining('Noch keine Wecker.'), findsOneWidget);

      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(find.text('06:30'), findsOneWidget);
    });

    testWidgets('200 % Schrift: Bildschirm und Editor ohne Überlauf', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await alarm(tester, await target(tester, 'Kaffeemaschine in der Küche hinten links'));
      waker.camera = false;
      await showWake(tester);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('06:30'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      final more = find.byTooltip('Eine Minute mehr');
      await tester.scrollUntilVisible(more, 200, scrollable: find.byType(Scrollable).first);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(more), const Size(48, 48));
    });
  });

  group('Jedes Mal etwas anderes', () {
    const label = 'Jedes Mal etwas anderes';

    Future<void> things(WidgetTester tester, [int n = 3]) async {
      for (final name in ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken'].take(n)) {
        await target(tester, name);
      }
    }

    Future<void> newAlarm(WidgetTester tester) async {
      tall(tester);
      await showWake(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
    }

    Future<AlarmRow> saved(WidgetTester tester) async {
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      return (await tester.runAsync(db.liveAlarms))!.single;
    }

    SemanticsNode row(WidgetTester tester, String name) => tester.getSemantics(find.text(name));

    testWidgets('ist beim neuen Wecker gewählt und steht so in der Liste, ohne Namen und Foto', (tester) async {
      await things(tester);
      await newAlarm(tester);
      expect(row(tester, label), isSemantics(isChecked: true, isInMutuallyExclusiveGroup: true));
      expect(row(tester, 'Kühlschrank'), isSemantics(isChecked: false, isInMutuallyExclusiveGroup: true));
      expect(
        find.text('Jeden Tag einer von deinen 3 Gegenständen. Welcher, siehst du erst beim Klingeln.'),
        findsOneWidget,
      );

      expect((await saved(tester)).shuffle, isTrue);
      expect(find.text(label), findsOneWidget);
      expect(find.byIcon(Icons.shuffle_rounded), findsOneWidget);
      expect(find.byType(RefThumb), findsNothing);
      expect(find.text('Kaffeemaschine'), findsNothing);
    });

    testWidgets('nur an manchen Tagen heißt es „Jedes Mal einer“', (tester) async {
      await things(tester);
      await newAlarm(tester);
      await tester.tap(find.text('Mo'));
      await settle(tester);
      expect(
        find.text('Jedes Mal einer von deinen 3 Gegenständen. Welcher, siehst du erst beim Klingeln.'),
        findsOneWidget,
      );
    });

    testWidgets('zwei Gegenstände wechseln sich ab, und so steht es da', (tester) async {
      await things(tester, 2);
      await newAlarm(tester);
      expect(
        find.text('Die beiden wechseln sich ab. Ab dem dritten weißt du vorher nicht, welcher kommt.'),
        findsOneWidget,
      );
    });

    testWidgets('fest gewählt sagt die Zeile „Jedes Mal dieser.“', (tester) async {
      await things(tester);
      await newAlarm(tester);
      expect(find.text('Jedes Mal dieser.'), findsNothing);
      await tester.tap(find.text('Kühlschrank'));
      await tester.pump();
      expect(find.text('Jedes Mal dieser.'), findsOneWidget);
      expect(tester.getSemantics(find.text('Kühlschrank')).label, contains('Jedes Mal dieser.'));
      await tester.tap(find.text(label));
      await tester.pump();
      expect(find.text('Jedes Mal dieser.'), findsNothing);
    });

    // so hinterlässt es das Umstellen auf Fassung 8
    Future<void> newsOpen() =>
        db.into(db.hintsDismissed).insert(HintsDismissedCompanion.insert(day: '9999-12-31', what: 'shuffle-news'));

    testWidgets('ohne Umstellen kein Hinweis', (tester) async {
      await things(tester);
      final first = (await tester.runAsync(db.liveTargets))!.first.$1.id;
      await alarm(tester, first, shuffle: true);
      await showWake(tester);
      expect(find.textContaining('wechselt jetzt'), findsNothing);
    });

    testWidgets('einmaliger Hinweis bei vorhandenen Weckern, mit Weg zu den Gegenständen', (tester) async {
      tall(tester);
      await things(tester);
      final first = (await tester.runAsync(db.liveTargets))!.first.$1.id;
      await alarm(tester, first, shuffle: true);
      await tester.runAsync(newsOpen);
      await showWake(tester);
      String news(int n) =>
          'Dein Wecker wechselt jetzt zwischen deinen $n Gegenständen. Lösch, was es nicht mehr gibt.';
      expect(find.text(news(3)), findsOneWidget);
      await tester.tap(find.text('Gegenstände'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Waschbecken'));
      await settle(tester);
      await tester.tap(find.text('Gegenstand löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Löschen'));
      await settle(tester);
      expect(find.text(news(2)), findsOneWidget);
      await tester.tap(find.text('Alles klar'));
      await settle(tester);
      expect(find.textContaining('wechselt jetzt'), findsNothing);
      // räumt das „Nein danke“ eines anderen Tages auf, bleibt er trotzdem weg
      await tester.runAsync(() => db.dismissHint('2026-12-20', 'wake-row'));
      await tester.pumpWidget(const SizedBox());
      await showWake(tester);
      expect(find.textContaining('wechselt jetzt'), findsNothing);
    });

    testWidgets('kein Hinweis bei einem Gegenstand oder nur festen Weckern', (tester) async {
      await things(tester, 1);
      final first = (await tester.runAsync(db.liveTargets))!.first.$1.id;
      final id = await alarm(tester, first, shuffle: true);
      await tester.runAsync(newsOpen);
      await showWake(tester);
      expect(find.textContaining('wechselt jetzt'), findsNothing);
      await target(tester, 'Kühlschrank');
      await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(id), shuffle: const Value(false))));
      await tester.pumpWidget(const SizedBox());
      await showWake(tester);
      expect(find.textContaining('wechselt jetzt'), findsNothing);
    });

    testWidgets('ein fester Gegenstand geht weiter, und zurück', (tester) async {
      await things(tester);
      await newAlarm(tester);
      await tester.tap(find.text('Kühlschrank'));
      await tester.pump();
      final fixed = await saved(tester);
      final fridge = (await tester.runAsync(db.liveTargets))!.firstWhere((t) => t.$1.name == 'Kühlschrank').$1.id;
      expect((fixed.shuffle, fixed.targetId), (false, fridge));
      expect(find.text('Kühlschrank'), findsOneWidget);

      await tester.tap(find.text('06:30 bis 06:45'));
      await settle(tester);
      await tester.tap(find.text(label));
      await tester.pump();
      final back = await saved(tester);
      expect((back.shuffle, back.targetId), (true, fridge));
    });

    testWidgets('ein einziger Gegenstand: die App sagt es im Editor und in der Liste', (tester) async {
      await things(tester, 1);
      await newAlarm(tester);
      expect(find.text('Bisher hast du einen Gegenstand. Mit einem zweiten wechselt es ab.'), findsOneWidget);
      await saved(tester);
      expect(find.text('Bisher nur ein Gegenstand'), findsOneWidget);
      expect(find.text(label), findsNothing);
    });

    testWidgets('zurückgeholter Wecker ohne jeden Gegenstand: „Gegenstand fehlt“', (tester) async {
      final t = await target(tester);
      final id = await alarm(tester, t, shuffle: true);
      await tester.runAsync(() async {
        await db.deleteAlarm(id);
        await db.deleteTarget(t, model: 'mnv2-1');
        await db.restoreAlarm(id);
      });
      await showWake(tester);
      expect(find.text('Gegenstand fehlt'), findsOneWidget);
    });

    testWidgets('gespeicherter Gegenstand gelöscht: Zurück fragt nicht, Speichern geht', (tester) async {
      tall(tester);
      final t = await target(tester);
      await target(tester, 'Kühlschrank');
      await alarm(tester, t, shuffle: true);
      await tester.runAsync(() => db.deleteTarget(t, model: 'mnv2-1'));
      await showWake(tester);
      await tester.tap(find.text('06:30'));
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      expect(find.byType(AlarmEditorScreen), findsNothing);

      await tester.tap(find.text('06:30'));
      await settle(tester);
      final kept = await saved(tester);
      expect((kept.shuffle, kept.targetId), (true, (await tester.runAsync(db.liveTargets))!.single.$1.id));
    });

    testWidgets('Bearbeiten fragt, welchen, und lässt die Wahl stehen', (tester) async {
      await things(tester);
      await newAlarm(tester);
      await tester.tap(find.text('Bearbeiten'));
      await tester.pumpAndSettle();
      expect(find.text('Welchen bearbeiten?'), findsOneWidget);
      await tester.tap(find.text('Kühlschrank').last);
      await settle(tester);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Kühlschrank');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(row(tester, label), isSemantics(isChecked: true));
      expect((await saved(tester)).shuffle, isTrue);
    });

    testWidgets('mit einem Gegenstand geht Bearbeiten direkt auf', (tester) async {
      await things(tester, 1);
      await newAlarm(tester);
      await tester.tap(find.text('Bearbeiten'));
      await settle(tester);
      expect(find.byType(TargetScreen), findsOneWidget);
    });

    for (final name in ['Kaffeemaschine', 'Kühlschrank']) {
      testWidgets('$name in der Sperrfrist geändert: der Hinweis verrät den gewürfelten nicht', (tester) async {
        await things(tester, 2);
        final targets = (await tester.runAsync(db.liveTargets))!;
        final id = await alarm(tester, targets.first.$1.id, shuffle: true);
        waker.frozen.add(held(id, targets.first.$1.id, berlin('2026-12-10', 6, 30).millisecondsSinceEpoch));
        // auf einen festen umgestellt und gelöscht, klingelt in dieser Stunde trotzdem noch
        await tester.runAsync(() async {
          await db.saveAlarm(AlarmsCompanion(id: Value(id), shuffle: const Value(false)));
          await db.deleteAlarm(id);
        });
        tall(tester);
        await tester.pumpWidget(
          app(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => TargetScreen(
                        db: db,
                        vision: vision,
                        waker: waker,
                        target: targets.firstWhere((t) => t.$1.name == name),
                        lens: () => lens,
                      ),
                    ),
                  ),
                  child: const Text('auf'),
                ),
              ),
            ),
          ),
        );
        final note = 'Der Wecker um ${shown('2026-12-10', 6, 30)} klingelt noch. Die Änderung gilt danach.';
        await tester.tap(find.text('auf'));
        await settle(tester);
        await tester.tap(find.text('Speichern'));
        await settle(tester);
        expect(find.text(note), findsOneWidget);
        ScaffoldMessenger.of(tester.element(find.text('auf'))).hideCurrentSnackBar();
        await tester.pumpAndSettle();

        await tester.tap(find.text('auf'));
        await settle(tester);
        await tester.tap(find.text('Gegenstand löschen'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, 'Löschen'));
        await settle(tester);
        expect(find.text(note), findsOneWidget);
      });
    }

    for (final (scale, look) in [(1.0, Brightness.light), (2.0, Brightness.light), (2.0, Brightness.dark)]) {
      testWidgets('ohne Überlauf bei ${(scale * 100).round()} %, ${look.name}', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await things(tester);
        final id = await alarm(tester, (await tester.runAsync(db.liveTargets))!.first.$1.id, days: 127, shuffle: true);
        await tester.runAsync(newsOpen);
        await showWake(tester);
        await tester.scrollUntilVisible(find.text('Alles klar'), 200, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.widgetWithText(TextButton, 'Alles klar')).height, greaterThanOrEqualTo(48));
        final one = (await tester.runAsync(db.liveAlarms))!.singleWhere((a) => a.id == id);
        await tester.pumpWidget(
          app(
            AlarmEditorScreen(
              db: db,
              waker: waker,
              vision: vision,
              shelf: ToneShelf(waker, db),
              alarm: one,
              lens: () => lens,
            ),
            look: look,
          ),
        );
        await settle(tester);
        await tester.scrollUntilVisible(find.text('Bearbeiten'), 200, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first).height,
          greaterThanOrEqualTo(48),
        );
        // ein vom Rand halb verdeckter Knopf hätte sonst zu wenig Kontrast
        if (scale == 1) {
          await tester.scrollUntilVisible(find.text('Wecker löschen'), 200, scrollable: find.byType(Scrollable).first);
        }
        await tester.ensureVisible(find.text(scale == 1 ? 'Wecker löschen' : label));
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tester.ensureVisible(find.text('Bearbeiten'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bearbeiten'));
        await tester.pumpAndSettle();
        expect(find.text('Welchen bearbeiten?'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      });
    }
  });

  group('Weckerreihe', () {
    Future<void> showEditor(WidgetTester tester, [AlarmRow? row]) async {
      tall(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        app(
          AlarmEditorScreen(
            db: db,
            waker: waker,
            vision: vision,
            shelf: ToneShelf(waker, db),
            alarm: row,
            lens: () => lens,
            now: () => wednesday,
          ),
        ),
      );
      await settle(tester);
    }

    // was TalkBack angesagt bekommt
    List<String> Function() listen(WidgetTester tester) {
      final said = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (msg) async {
        final event = msg! as Map;
        if (event['type'] == 'announce') said.add((event['data'] as Map)['message'] as String);
        return null;
      });
      addTearDown(() => messenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, null));
      return () => said;
    }

    Future<AlarmRow> row(WidgetTester tester, String id) async =>
        (await tester.runAsync(db.liveAlarms))!.singleWhere((a) => a.id == id);

    Future<void> tap(WidgetTester tester, String tip, [int times = 1]) async {
      for (var i = 0; i < times; i++) {
        await tester.tap(find.byTooltip(tip));
        await tester.pump();
      }
      await settle(tester);
    }

    // CountStepper hält alle Werte bereit, sichtbar ist nur einer
    Finder value(String text) => find.text(text).hitTestable();

    testWidgets('neuer Wecker ist mit 4-mal alle 5 Minuten vorbelegt und steht so in der Liste', (tester) async {
      tall(tester);
      await target(tester);
      await showWake(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
      expect(value('4-mal'), findsOneWidget);
      expect(value('alle 5 Minuten'), findsOneWidget);
      expect(find.text('06:30, 06:35, 06:40, 06:45'), findsOneWidget);

      await tester.tap(find.text('Kaffeemaschine'));
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final saved = (await tester.runAsync(db.liveAlarms))!.single;
      expect((saved.timeMin, saved.weekdays, saved.count, saved.gapMin), (6 * 60 + 30, 127, 4, 5));
      expect(find.text('06:30 bis 06:45'), findsOneWidget);
      expect(find.text('täglich · 4-mal alle 5\u00a0min'), findsOneWidget);
      expect(find.byType(Switch), findsNWidgets(2));
    });

    testWidgets('alter Wecker bleibt „einmal“, ohne Abstand und ohne Vorschau', (tester) async {
      final id = await alarm(tester, await target(tester));
      await showEditor(tester, await row(tester, id));
      expect(value('einmal'), findsOneWidget);
      expect(find.text('Abstand'), findsNothing);
      expect(find.textContaining('06:35'), findsNothing);
      expect(find.text('So lange klingelt es, bevor „Geht heute nicht“ erscheint.'), findsOneWidget);

      await tap(tester, 'Einmal mehr');
      expect(find.text('Abstand'), findsOneWidget);
      expect(find.text('06:30, 06:35'), findsOneWidget);
      expect(find.textContaining('nach der ersten Weckzeit'), findsOneWidget);
      await tap(tester, 'Einmal weniger');
      expect(find.text('Abstand'), findsNothing);
    });

    testWidgets('größerer Abstand kürzt die Anzahl auf zwei Stunden', (tester) async {
      final id = await alarm(tester, await target(tester), count: 25);
      final said = listen(tester);
      await showEditor(tester, await row(tester, id));
      expect(value('25-mal'), findsOneWidget);
      expect(find.text('06:30, 06:35, 06:40, 06:45, 06:50, 06:55 … bis 08:30'), findsOneWidget);
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.add_rounded).first).onPressed, isNull);

      await tap(tester, 'Größerer Abstand');
      expect(value('alle 6 Minuten'), findsOneWidget);
      expect(value('21-mal'), findsOneWidget);
      expect(said(), ['Jetzt 21-mal.']);
      await tap(tester, 'Größerer Abstand');
      expect(value('18-mal'), findsOneWidget);
      // „Wie oft“ blieb unberührt, also war der Tipp nur zu weit
      await tap(tester, 'Kleinerer Abstand', 2);
      expect(value('25-mal'), findsOneWidget);
      expect(said().last, 'Jetzt 25-mal.');

      await tap(tester, 'Größerer Abstand');
      await tap(tester, 'Einmal weniger');
      await tap(tester, 'Kleinerer Abstand');
      expect(value('20-mal'), findsOneWidget);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final saved = await row(tester, id);
      expect((saved.count, saved.gapMin), (20, 5));
    });

    test('Abstände und Grenzen passen zu Rust', () {
      expect((gapSteps.first, gapSteps.last), (3, 60));
      expect(gapSteps.every((g) => wakeSeriesFits(count: 1, gapMin: g)), isTrue);
      expect(wakeSeriesFits(count: 1, gapMin: 2), isFalse);
      expect(wakeSeriesFits(count: 1, gapMin: 61), isFalse);
    });

    test('Vorschau: sechs Weckzeiten, ab der siebten nur noch das Ende, auch über Mitternacht', () {
      expect(ringTimes(390, 6, 10), '06:30, 06:40, 06:50, 07:00, 07:10, 07:20');
      expect(ringTimes(390, 7, 10), '06:30, 06:40, 06:50, 07:00, 07:10, 07:20 … bis 07:30');
      expect(ringTimes(23 * 60 + 50, 3, 10), '23:50, 00:00, 00:10');
    });

    testWidgets('neuer Wecker beginnt mit einer freien Uhrzeit, ohne Hinweis auf Zusammenstöße', (tester) async {
      tall(tester);
      final t = await target(tester);
      await alarm(tester, t, count: 4, days: 127);
      await showWake(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Wecker'));
      await settle(tester);
      expect(find.text('07:30, 07:35, 07:40, 07:45'), findsOneWidget);
      expect(find.textContaining('klingelt nur'), findsNothing);
      expect(find.textContaining('wartet'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('Neuer Wecker'), findsNothing);
    });

    testWidgets('mit vorgegebener Uhrzeit geht der Editor von selbst auf, einmal und ohne zu speichern', (
      tester,
    ) async {
      tall(tester);
      await target(tester);
      final fresh = ValueNotifier<int?>(8 * 60 + 30);
      await showWake(tester, fresh: fresh);
      expect(find.text('08:30, 08:35, 08:40, 08:45'), findsOneWidget);
      expect(fresh.value, isNull);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('Neuer Wecker'), findsNothing);
      expect(await tester.runAsync(db.liveAlarms), isEmpty);
      fresh.value = 9 * 60;
      await settle(tester);
      expect(find.text('09:00, 09:05, 09:10, 09:15'), findsOneWidget);
    });

    testWidgets('Überschneidung steht auf beiden Seiten', (tester) async {
      final t = await target(tester);
      final series = await alarm(tester, t, count: 4);
      final single = await alarm(tester, t, at: 6 * 60 + 35);
      await showEditor(tester, await row(tester, series));
      expect(find.text('Der Wecker um 06:35 klingelt nur, wenn die Reihe dann schon vorbei ist.'), findsOneWidget);
      await showEditor(tester, await row(tester, single));
      expect(find.text('Dieser Wecker klingelt nur, wenn der Wecker um 06:30 dann schon vorbei ist.'), findsOneWidget);
      // an anderen Tagen kommen sie sich nicht in die Quere
      for (final day in ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa']) {
        await tester.tap(find.text(day));
      }
      await settle(tester);
      expect(find.textContaining('klingelt nur, wenn'), findsNothing);
    });

    testWidgets('Überschneidung über Mitternacht, Sonntag auf Montag', (tester) async {
      final t = await target(tester);
      final sunday = await alarm(tester, t, at: 23 * 60 + 50, days: 64, count: 2);
      final monday = await alarm(tester, t, at: 10, days: 1);
      await showEditor(tester, await row(tester, sunday));
      expect(find.text('Der Wecker um 00:10 klingelt nur, wenn die Reihe dann schon vorbei ist.'), findsOneWidget);
      await showEditor(tester, await row(tester, monday));
      expect(find.text('Dieser Wecker klingelt nur, wenn der Wecker um 23:50 dann schon vorbei ist.'), findsOneWidget);
    });

    testWidgets('mehrere Überschneidungen in einem Satz, dieselbe Minute sagt, wer klingelt', (tester) async {
      final t = await target(tester);
      await alarm(tester, t);
      await alarm(tester, t, at: 6 * 60 + 40);
      await alarm(tester, t, at: 6 * 60 + 50);
      await showEditor(tester);
      expect(
        find.text('Die Wecker um 06:40 und 06:50 klingeln nur, wenn die Reihe dann schon vorbei ist.'),
        findsOneWidget,
      );
      expect(
        find.text('Um 06:30 gibt es schon einen Wecker. Am selben Tag klingelt nur der mit mehr Weckzeiten.'),
        findsOneWidget,
      );
      await tap(tester, 'Einmal weniger', 3);
      expect(find.text('Um 06:30 gibt es schon einen Wecker. Am selben Tag klingelt nur der ältere.'), findsOneWidget);
    });

    testWidgets('spätere Reihe wartet auf den früheren Wecker, je Paar genau ein Hinweis', (tester) async {
      final t = await target(tester);
      final single = await alarm(tester, t, at: 6 * 60 + 20);
      final series = await alarm(tester, t, count: 3, gap: 60);
      final alarms = (await tester.runAsync(db.liveAlarms))!;
      AlarmRow of(String id) => alarms.singleWhere((a) => a.id == id);
      expect(clashLines(wakeAlarm(of(series)), alarms), [
        'Diese Reihe wartet, solange der Wecker um 06:20 noch läuft. Ein Foto beendet dann beide.',
      ]);
      expect(clashLines(wakeAlarm(of(single)), alarms), [
        'Die Reihe um 06:30 wartet, solange dieser Wecker noch läuft. Ein Foto beendet dann beide.',
      ]);
      expect(clashLines(wakeAlarm(of(single).copyWith(on: false)), alarms), isEmpty);
    });

    testWidgets('mehrere Reihen und Einzelwecker werden getrennt genannt', (tester) async {
      final t = await target(tester);
      final own = await alarm(tester, t, count: 4);
      await alarm(tester, t, at: 6 * 60 + 35);
      await alarm(tester, t, at: 6 * 60 + 40, count: 2);
      await alarm(tester, t, at: 6 * 60 + 50, count: 2);
      final alarms = (await tester.runAsync(db.liveAlarms))!;
      expect(clashLines(wakeAlarm(alarms.singleWhere((a) => a.id == own)), alarms), [
        'Die Wecker um 06:35, 06:40 und 06:50 klingeln nur, wenn die Reihe dann schon vorbei ist.',
      ]);
      final last = alarms.singleWhere((a) => a.timeMin == 6 * 60 + 50);
      expect(clashLines(wakeAlarm(last), alarms), [
        'Diese Reihe klingelt nur, wenn die Wecker um 06:30, 06:35 und 06:40 dann schon vorbei sind.',
      ]);
    });

    testWidgets('eine Reihe wartet nur, wenn danach noch eine Weckzeit übrig ist', (tester) async {
      final t = await target(tester);
      final single = await alarm(tester, t, at: 6 * 60 + 20);
      final series = await alarm(tester, t, count: 4);
      Future<List<String>> lines(String id, {int count = 4}) async {
        await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(series), count: Value(count))));
        final alarms = (await tester.runAsync(db.liveAlarms))!;
        return clashLines(wakeAlarm(alarms.singleWhere((a) => a.id == id)), alarms);
      }

      // 06:20 klingelt bis 06:50, die Reihe endet um 06:45
      expect(await lines(series), ['Diese Reihe klingelt nur, wenn der Wecker um 06:20 dann schon vorbei ist.']);
      expect(await lines(single), ['Der Wecker um 06:30 klingelt nur, wenn dieser dann schon vorbei ist.']);
      expect(await lines(series, count: 5), [
        'Diese Reihe wartet, solange der Wecker um 06:20 noch läuft. Ein Foto beendet dann beide.',
      ]);
      expect(await lines(single, count: 5), [
        'Die Reihe um 06:30 wartet, solange dieser Wecker noch läuft. Ein Foto beendet dann beide.',
      ]);
    });

    testWidgets('wartende und ausfallende Wecker werden getrennt genannt', (tester) async {
      final t = await target(tester);
      final own = await alarm(tester, t, count: 4);
      await alarm(tester, t, at: 6 * 60 + 35);
      await alarm(tester, t, at: 6 * 60 + 40, count: 3, gap: 20);
      await alarm(tester, t, at: 6 * 60 + 50, count: 3, gap: 30);
      final alarms = (await tester.runAsync(db.liveAlarms))!;
      expect(clashLines(wakeAlarm(alarms.singleWhere((a) => a.id == own)), alarms), [
        'Der Wecker um 06:35 klingelt nur, wenn die Reihe dann schon vorbei ist.',
        'Die Reihen um 06:40 und 06:50 warten, solange diese Reihe noch läuft. Ein Foto beendet dann alle.',
      ]);
      expect(clashLines(wakeAlarm(alarms.singleWhere((a) => a.timeMin == 6 * 60 + 40)), alarms), [
        'Die Reihe um 06:50 wartet, solange diese Reihe noch läuft. Ein Foto beendet dann beide.',
        'Diese Reihe wartet, solange die Wecker um 06:30 und 06:35 noch laufen. Ein Foto beendet dann alle.',
      ]);
    });

    testWidgets('ausgeschalteter Wecker zeigt im Editor keine Überschneidung', (tester) async {
      final t = await target(tester);
      final id = await alarm(tester, t);
      await alarm(tester, t, at: 6 * 60 + 40);
      await showEditor(tester, await row(tester, id));
      expect(find.textContaining('klingelt nur, wenn'), findsOneWidget);
      await tester.runAsync(() => db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false))));
      await showEditor(tester, await row(tester, id));
      expect(find.textContaining('klingelt nur, wenn'), findsNothing);
    });

    testWidgets('der nächste kommt aus Kotlin, gefragt mit dem Plan aus der Datenbank', (tester) async {
      final t = await target(tester);
      await alarm(tester, t, at: 9 * 60 + 40);
      final gone = await alarm(tester, t, at: 9 * 60 + 35);
      final next = berlin('2026-12-09', 10, 20).millisecondsSinceEpoch;
      waker.upcoming = next;
      await tester.runAsync(() => db.deleteAlarm(gone));
      await showWake(tester);
      expect(find.text('Klingelt heute um ${ringClock(next)},\nin 50 Minuten'), findsOneWidget);
      expect(waker.asked.last.first.atMs, berlin('2026-12-09', 9, 40).millisecondsSinceEpoch);
      expect(waker.asked.last.any((s) => s.alarmId == gone), isFalse);
    });

    testWidgets('der nächste rückt weiter, wenn die gezeigte Weckzeit vorbei ist', (tester) async {
      final t = await target(tester);
      await alarm(tester, t, at: 9 * 60 + 20, count: 3, gap: 15);
      final start = berlin('2026-12-09', 9, 20).millisecondsSinceEpoch;
      int nth(int i) => start + i * 15 * 60000;
      waker.upcoming = nth(1);
      var clock = wednesday;
      await showWake(tester, now: () => clock);
      expect(find.text('Klingelt heute um ${ringClock(nth(1))},\nin 5 Minuten'), findsOneWidget);

      waker.upcoming = nth(2);
      clock = wednesday.add(const Duration(minutes: 5, seconds: 1));
      await tester.pump(const Duration(minutes: 5, seconds: 2));
      await settle(tester);
      expect(find.text('Klingelt heute um ${ringClock(nth(2))},\nin 15 Minuten'), findsOneWidget);
      // nichts darf nach dem Schließen weiterlaufen
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Schalter aus, die letzte Weckzeit klingelt gerade: keine falsche Uhrzeit', (tester) async {
      final t = await target(tester);
      final id = await alarm(tester, t, at: 9 * 60 + 15, count: 4);
      await tester.runAsync(() => db.setWakeOn(false));
      waker.frozen.add(
        held(
          id,
          t,
          berlin('2026-12-09', 9, 15).millisecondsSinceEpoch,
          over: true,
          lastMs: berlin('2026-12-09', 9, 30).millisecondsSinceEpoch,
        ),
      );
      await showWake(tester);
      expect(find.text('Aus. Der laufende Wecker klingelt noch.'), findsOneWidget);

      Future<void> minute() async {
        await tester.pump(const Duration(seconds: 62));
        await settle(tester);
      }

      await minute();
      expect(find.text('Aus. Der laufende Wecker klingelt noch.'), findsOneWidget);
      waker.frozen.clear();
      await minute();
      expect(find.text('Aus. Kein Wecker klingelt.'), findsOneWidget);
    });

    group('mitten in der Reihe', () {
      final start = berlin('2026-12-09', 9, 20).millisecondsSinceEpoch;
      final next = berlin('2026-12-09', 9, 35).millisecondsSinceEpoch;
      final last = berlin('2026-12-09', 9, 50).millisecondsSinceEpoch;

      testWidgets('Ausschalten nennt das Ende der Reihe', (tester) async {
        tall(tester);
        final t = await target(tester);
        final id = await alarm(tester, t, at: 9 * 60 + 20, count: 3, gap: 15);
        waker.frozen.add(held(id, t, start, nextMs: next, lastMs: last));
        await showWake(tester);
        await tester.tap(find.byType(Switch).first);
        await settle(tester);
        expect(find.text('Die Reihe bis ${ringClock(last)} klingelt noch. Die Änderung gilt danach.'), findsOneWidget);
        await tester.tap(find.byType(Switch).last);
        await settle(tester);
        expect(find.text('Aus ab ${ringClock(last + 60000)}.'), findsOneWidget);
      });
    });

    testWidgets('gelöschte Reihe heißt in der Snackbar wie in der Liste', (tester) async {
      tall(tester);
      await alarm(tester, await target(tester), count: 4);
      await showWake(tester);
      await tester.tap(find.text('06:30 bis 06:45'));
      await settle(tester);
      await tester.tap(find.text('Wecker löschen'));
      await settle(tester);
      expect(find.text('Gelöscht: Wecker 06:30 bis 06:45'), findsOneWidget);
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('ohne Überlauf bei ${(scale * 100).round()} %: Liste und Editor mit Hinweisen', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final t = await target(tester);
        final id = await alarm(tester, t, count: 25);
        await alarm(tester, t, at: 6 * 60 + 40);
        await showWake(tester);
        expect(tester.takeException(), isNull);
        final meta = tester.renderObject<RenderParagraph>(find.text('Mo–Fr · 25-mal alle 5\u00a0min'));
        expect(meta.didExceedMaxLines, isFalse);

        final saved = await row(tester, id);
        await tester.pumpWidget(
          app(
            AlarmEditorScreen(
              db: db,
              waker: waker,
              vision: vision,
              shelf: ToneShelf(waker, db),
              alarm: saved,
              now: () => wednesday,
            ),
          ),
        );
        await settle(tester);
        await tester.drag(find.byType(ListView), const Offset(0, -400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }

    group('Kanal', () {
      const wake = MethodChannel('schritt/wake');
      final calls = <MethodCall>[];
      Object? answer;

      setUp(() {
        calls.clear();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(wake, (call) async {
          calls.add(call);
          return answer;
        });
      });
      tearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(wake, null),
      );

      test('arm schickt Anzahl und Abstand mit', () async {
        answer = null;
        await PluginWaker().arm(const [
          WakeSlot(alarmId: 'a', targetId: 't', atMs: 1000, escapeMin: 5, count: 4, gapMin: 10),
        ]);
        expect(calls.single.arguments, [
          {'alarmId': 'a', 'targetId': 't', 'atMs': 1000, 'escapeMin': 5, 'count': 4, 'gapMin': 10},
        ]);
      });

      test('arm und nextRing sagen, welcher ein Extra-Wecker ist', () async {
        answer = null;
        const slots = [
          WakeSlot(alarmId: 'a', targetId: 't', atMs: 1000, escapeMin: 5, count: 1, gapMin: 5),
          WakeSlot(alarmId: 'x', targetId: 't', atMs: 2000, escapeMin: 5, count: 1, gapMin: 5),
        ];
        await PluginWaker().arm(slots, extras: {'x'});
        await PluginWaker().nextRing(slots, extras: {'x'});
        for (final call in calls) {
          expect([for (final s in call.arguments as List) (s as Map)['extra']], [null, true]);
        }
      });

      test('arm schickt den Gegenstand mit, unbekannt fehlt er', () async {
        answer = null;
        await PluginWaker().arm(const [
          WakeSlot(alarmId: 'a', targetId: 't', atMs: 1000, escapeMin: 5, count: 1, gapMin: 5),
          WakeSlot(alarmId: 'a', targetId: 'weg', atMs: 2000, escapeMin: 5, count: 1, gapMin: 5),
        ], name: (s) => s.targetId == 't' ? 'Wasserkocher' : null);
        final sent = (calls.single.arguments as List).cast<Map<Object?, Object?>>();
        expect([for (final s in sent) s['name']], ['Wasserkocher', null]);
        expect(sent.last.containsKey('name'), isFalse);
      });

      test('locked: nextMs null heißt keine Weckzeit mehr, fehlende Felder heißen Einzelwecker', () async {
        answer = [
          {'alarmId': 'a', 'targetId': 't', 'atMs': 1000, 'nextMs': 2000, 'lastMs': 3000},
          {'alarmId': 'b', 'targetId': 't', 'atMs': 1000, 'nextMs': null, 'lastMs': 3000},
          {'alarmId': 'c', 'targetId': 't', 'atMs': 1000},
        ];
        expect(await PluginWaker().locked(), [
          held('a', 't', 1000, nextMs: 2000, lastMs: 3000),
          held('b', 't', 1000, over: true, lastMs: 3000),
          held('c', 't', 1000),
        ]);
      });

      test('dropped liest Wecker und Termin', () async {
        answer = [
          {'alarmId': 'a', 'atMs': 1000},
        ];
        expect(await PluginWaker().dropped(), [(alarmId: 'a', atMs: 1000)]);
        expect(calls.single.method, 'dropped');
      });

      test('near liest beide Listen, turnOff, turnOn und release schicken den Termin', () async {
        answer = {
          'rings': [
            {'alarmId': 'a', 'atMs': 1000, 'lastMs': 3000},
          ],
          'off': [
            {'alarmId': 'b', 'atMs': 2000, 'lastMs': 2000},
          ],
        };
        final near = await PluginWaker().near();
        expect(near.rings, [(alarmId: 'a', atMs: 1000, lastMs: 3000)]);
        expect(near.off, [(alarmId: 'b', atMs: 2000)]);
        answer = true;
        expect(await PluginWaker().turnOff((alarmId: 'a', atMs: 1000)), isTrue);
        answer = false;
        expect(await PluginWaker().turnOn((alarmId: 'a', atMs: 1000)), isFalse);
        answer = null;
        await PluginWaker().release(null);
        expect([for (final c in calls) c.method], ['near', 'turnOff', 'turnOn', 'release']);
        expect(calls[1].arguments, {'alarmId': 'a', 'atMs': 1000});
        expect(calls[2].arguments, {'alarmId': 'a', 'atMs': 1000});
        expect(calls[3].arguments, isNull);
      });

      test('nextRing schickt den Plan mit, null heißt keine Weckzeit', () async {
        answer = 5000;
        const slot = WakeSlot(alarmId: 'a', targetId: 't', atMs: 1000, escapeMin: 5, count: 4, gapMin: 10);
        expect(await PluginWaker().nextRing(const [slot]), 5000);
        expect(calls.single.method, 'nextRing');
        expect(calls.single.arguments, [
          {'alarmId': 'a', 'targetId': 't', 'atMs': 1000, 'escapeMin': 5, 'count': 4, 'gapMin': 10},
        ]);
        answer = null;
        expect(await PluginWaker().nextRing(const []), isNull);
      });

      test('ringing und phase: Pause, wieder Ton, nach ended zählt nichts mehr', () async {
        final signals = RingSignals()..read({'emergencyLeft': 1, 'escapeOpen': false, 'quietUntil': 5000});
        expect((signals.quietUntil.value, signals.left, signals.escape.value), (5000, 1, false));
        await signals.on(const MethodCall('phase'));
        expect(signals.quietUntil.value, isNull);
        await signals.on(const MethodCall('phase', 9000));
        await signals.on(const MethodCall('escapeOpen'));
        expect((signals.quietUntil.value, signals.left, signals.escape.value), (9000, 1, true));
        await signals.on(const MethodCall('ended'));
        await signals.on(const MethodCall('phase'));
        expect(signals.quietUntil.value, 9000);
      });

      test('ringing ohne quietUntil klingelt', () {
        final signals = RingSignals()..read({'emergencyLeft': 2});
        expect((signals.quietUntil.value, signals.escape.value), (null, false));
      });
    });
  });

  group('Weckmusik', () {
    const songs = <WakeTone>[
      (id: 'a', name: 'Morgen.mp3', bytes: 4200000),
      (id: 'b', name: 'Regen auf dem Dach.ogg', bytes: 812000),
      (id: 'c', name: 'Küche.flac', bytes: 31960000),
    ];

    Future<void> showTones(WidgetTester tester) async {
      await tester.pumpWidget(app(TonesScreen(shelf: ToneShelf(waker, db))));
      await settle(tester);
    }

    testWidgets('Zeile auf dem Wecker-Bildschirm zählt mit', (tester) async {
      tall(tester);
      await showWake(tester);
      expect(find.text('Standardton'), findsOneWidget);
      waker.picked = (added: [songs.first], failed: const []);
      await tester.tap(find.text('Weckmusik'));
      await settle(tester);
      expect(find.text('Ohne eigene Lieder klingelt der Standardton.'), findsOneWidget);
      await tester.tap(find.text('Lieder wählen'));
      await settle(tester);
      expect(find.text('Morgen'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('1 Lied'), findsOneWidget);
      waker.songs.add(songs[1]);
      await showWake(tester);
      await tester.pumpWidget(const SizedBox());
      await showWake(tester);
      expect(find.text('2 Lieder'), findsOneWidget);
    });

    testWidgets('klemmt der Kanal, steht die Zeile ohne Zahl da', (tester) async {
      tall(tester);
      waker.tonesFail = true;
      await showWake(tester);
      expect(find.text('Weckmusik'), findsOneWidget);
      expect(find.text('Standardton'), findsNothing);
      await showTones(tester);
      expect(find.textContaining('lassen sich gerade nicht lesen. Die Wecker klingeln trotzdem.'), findsOneWidget);
    });

    testWidgets('Name und Größe je Lied in der Reihenfolge der Liste', (tester) async {
      waker.songs.addAll(songs);
      await showTones(tester);
      expect(find.text('4,2\u00a0MB'), findsOneWidget);
      expect(find.text('812\u00a0KB'), findsOneWidget);
      expect(find.text('32,0\u00a0MB'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Morgen')).dy,
        lessThan(tester.getTopLeft(find.text('Regen auf dem Dach')).dy),
      );
      for (final cross in find.byType(IconButton).evaluate()) {
        expect(cross.size!.shortestSide, greaterThanOrEqualTo(48));
      }
    });

    test('Liedname ohne Endung, Punkte im Namen bleiben', () {
      for (final (file, title) in [
        ('Morgenlied.wav', 'Morgenlied'),
        ('02. Lied Nr. Eins.M4A', '02. Lied Nr. Eins'),
        ('Sommer 12.07.2026.mp3', 'Sommer 12.07.2026'),
        ('Lied', 'Lied'),
        ('Nr.5', 'Nr.5'),
        ('Lied Nr. Eins', 'Lied Nr. Eins'),
        ('.mp3', '.mp3'),
      ]) {
        expect(toneTitle(file), title);
      }
    });

    testWidgets('Entfernen mit Rückgängig, das Lied steht wieder an seinem Platz', (tester) async {
      waker.songs.addAll(songs);
      await showTones(tester);
      await tester.tap(find.byTooltip('Morgen entfernen'));
      await settle(tester);
      expect(find.text('Morgen'), findsNothing);
      expect(find.text('Entfernt: Morgen'), findsOneWidget);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(waker.songs, songs);
      expect(find.text('Morgen'), findsOneWidget);
    });

    testWidgets('Rückgängig kommt zu spät: die Seite sagt es', (tester) async {
      waker
        ..songs.addAll(songs)
        ..tidied = true;
      await showTones(tester);
      await tester.tap(find.byTooltip('Morgen entfernen'));
      await settle(tester);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(find.text('Morgen ist schon weg. Wähl das Lied noch mal aus.'), findsOneWidget);
    });

    testWidgets('beim Kopieren steht es da und der Knopf ruht, danach je Fehler ein Satz', (tester) async {
      final semantics = tester.ensureSemantics();
      waker
        ..songs.add(songs[1])
        ..choosing = Completer()
        ..copying = Completer()
        ..picked = (
          added: [songs.first],
          failed: const [
            (name: 'Notiz.mp3', why: ToneFault.unplayable),
            (name: 'Ping.mp3', why: ToneFault.tooShort),
            (name: 'Cloud.mp3', why: ToneFault.unreadable),
            (name: 'Groß.flac', why: ToneFault.noSpace),
            (name: 'Größer.flac', why: ToneFault.noSpace),
          ],
        );
      await showTones(tester);
      await tester.tap(find.text('Lieder wählen'));
      await settle(tester);
      // solange nur die Auswahl offen ist, wird nichts kopiert
      expect(find.text('Wird kopiert …'), findsNothing);
      expect(tester.widget<OutlinedButton>(find.bySubtype<OutlinedButton>()).onPressed, isNull);
      waker.choosing!.complete();
      await settle(tester);
      expect(tester.getSemantics(find.text('Wird kopiert …')), isSemantics(isLiveRegion: true));
      expect(tester.widget<OutlinedButton>(find.bySubtype<OutlinedButton>()).onPressed, isNull);
      expect(tester.widget<IconButton>(find.byType(IconButton)).onPressed, isNull);
      waker.copying!.complete();
      await settle(tester);
      expect(find.text('Wird kopiert …'), findsNothing);
      expect(find.text('Morgen'), findsOneWidget);
      final said = find.text(
        'Notiz lässt sich nicht abspielen.\nPing ist kürzer als 10 Sekunden.\nCloud lässt sich nicht lesen.\nZu wenig Platz auf dem Handy.',
      );
      expect(tester.getSemantics(said), isSemantics(isLiveRegion: true));
      semantics.dispose();

      // die nächste Auswahl räumt die alten Sätze weg
      waker.picked = (added: const [], failed: const []);
      await tester.tap(find.text('Lieder wählen'));
      await settle(tester);
      expect(said, findsNothing);
      expect(find.text('Wird kopiert …'), findsNothing);
      expect(find.text('Morgen'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byType(IconButton).first).onPressed, isNotNull);
    });

    testWidgets('Seite beim Kopieren verlassen: es steht noch da, Liste, Zahl und Fehler kommen an', (tester) async {
      tall(tester);
      waker
        ..copying = Completer()
        ..picked = (added: [songs.first], failed: const [(name: 'Notiz.mp3', why: ToneFault.unplayable)]);
      await showWake(tester);
      Future<void> tapOn(Finder what) async {
        await tester.tap(what);
        await settle(tester);
      }

      await tapOn(find.text('Weckmusik'));
      await tapOn(find.text('Lieder wählen'));
      await tapOn(find.byType(BackButton));
      await tapOn(find.text('Weckmusik'));
      expect(find.text('Wird kopiert …'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.bySubtype<OutlinedButton>()).onPressed, isNull);

      // fertig wird es, während Mika auf dem Wecker-Bildschirm ist
      await tapOn(find.byType(BackButton));
      waker.copying!.complete();
      await settle(tester);
      expect(find.text('1 Lied'), findsOneWidget);
      await tapOn(find.text('Weckmusik'));
      expect(find.text('Morgen'), findsOneWidget);
      expect(find.text('Wird kopiert …'), findsNothing);
      expect(find.text('Notiz lässt sich nicht abspielen.'), findsOneWidget);
      await tapOn(find.byType(BackButton));
      await tapOn(find.text('Weckmusik'));
      expect(find.text('Notiz lässt sich nicht abspielen.'), findsNothing);
    });

    testWidgets('Rückgängig nach dem Verlassen der Seite: die Zahl stimmt', (tester) async {
      tall(tester);
      waker.songs.addAll(songs);
      await showWake(tester);
      await tester.tap(find.text('Weckmusik'));
      await settle(tester);
      await tester.tap(find.byTooltip('Morgen entfernen'));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('2 Lieder'), findsOneWidget);
      await tester.tap(find.text('Rückgängig'));
      await settle(tester);
      expect(find.text('3 Lieder'), findsOneWidget);
    });

    testWidgets('Auswahl geht nicht auf: ein Satz, der Knopf bleibt', (tester) async {
      await showTones(tester);
      waker.tonesFail = true;
      await tester.tap(find.text('Lieder wählen'));
      await settle(tester);
      expect(find.text('Das hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.bySubtype<OutlinedButton>()).onPressed, isNotNull);
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('ohne Überlauf bei ${(scale * 100).round()} %, auch mit langem Dateinamen', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        waker
          ..songs.addAll([...songs, (id: 'd', name: '${'2019-11-03_Aufnahme_' * 8}.m4a', bytes: 900)])
          ..picked = (added: const [], failed: const [(name: 'Notiz.mp3', why: ToneFault.unplayable)]);
        await showTones(tester);
        await tester.scrollUntilVisible(find.text('Lieder wählen'), 200);
        await tester.ensureVisible(find.text('Lieder wählen'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Lieder wählen'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Notiz lässt sich nicht abspielen.'), findsOneWidget);
      });
    }

    group('Vorhören', () {
      Finder hear(String name) => find.bySemanticsLabel('$name anhören');
      Finder stop(String name) => find.bySemanticsLabel('$name stoppen');

      Future<void> tapOn(WidgetTester tester, Finder what) async {
        await tester.tap(what);
        await settle(tester);
      }

      testWidgets('der Knopf wird zu „Stopp“ und springt am Ende zurück', (tester) async {
        final semantics = tester.ensureSemantics();
        waker.songs.addAll(songs);
        await showTones(tester);
        expect(find.text('Anhören'), findsNWidgets(4));
        await tapOn(tester, hear('Küche'));
        expect(waker.heard, ['c']);
        expect(find.text('Stopp'), findsOneWidget);
        expect(stop('Küche'), findsOneWidget);
        waker.end();
        await settle(tester);
        expect(find.text('Stopp'), findsNothing);
        expect(find.text('Anhören'), findsNWidgets(4));

        await tapOn(tester, hear('Küche'));
        await tapOn(tester, stop('Küche'));
        expect(waker.hearing, isNull);
        expect(find.text('Stopp'), findsNothing);
        semantics.dispose();
      });

      testWidgets('der Standardton geht auch ohne eigene Lieder und wenn die Liste klemmt', (tester) async {
        final semantics = tester.ensureSemantics();
        await showTones(tester);
        await tapOn(tester, hear('Standardton'));
        expect(waker.heard, [standardTone]);
        expect(find.byType(IconButton), findsNothing);
        waker.tonesFail = true;
        await tester.pumpWidget(const SizedBox());
        await showTones(tester);
        expect(hear('Standardton'), findsOneWidget);
        semantics.dispose();
      });

      testWidgets('schnell umgeschaltet: nur das letzte steht auf „Stopp“', (tester) async {
        final semantics = tester.ensureSemantics();
        waker.songs.addAll(songs);
        await showTones(tester);
        // ohne Frame dazwischen
        await tester.tap(hear('Morgen'));
        await tester.tap(hear('Küche'));
        await tester.tap(hear('Regen auf dem Dach'));
        await settle(tester);
        expect(waker.heard, ['a', 'c', 'b']);
        expect(find.text('Stopp'), findsOneWidget);
        expect(stop('Regen auf dem Dach'), findsOneWidget);

        // Doppeltipp: an und wieder aus, danach geht es ganz normal
        await tester.tap(hear('Morgen'));
        await tester.tap(hear('Morgen'));
        await settle(tester);
        expect(find.text('Stopp'), findsNothing);
        expect(waker.hearing, isNull);
        await tapOn(tester, hear('Morgen'));
        expect(stop('Morgen'), findsOneWidget);
        semantics.dispose();
      });

      testWidgets('geht es nicht, sagt die Zeile warum, und der nächste Versuch räumt den Satz weg', (tester) async {
        final semantics = tester.ensureSemantics();
        waker.songs.addAll(songs);
        await showTones(tester);
        for (final (heard, line) in [
          (Heard.failed, 'Lässt sich nicht abspielen.'),
          (Heard.alarm, 'Gerade läuft ein Wecker.'),
          (Heard.busy, 'Geht gerade nicht, zum Beispiel während eines Anrufs.'),
        ]) {
          waker.refuse = heard;
          await tapOn(tester, hear('Morgen'));
          expect(tester.getSemantics(find.text(line)), isSemantics(isLiveRegion: true));
          expect(
            tester.getTopLeft(find.text(line)).dy,
            lessThan(tester.getTopLeft(find.text('Regen auf dem Dach')).dy),
          );
          expect(find.text('Stopp'), findsNothing);
        }
        waker.refuse = null;
        await tapOn(tester, hear('Küche'));
        expect(find.text('Geht gerade nicht, zum Beispiel während eines Anrufs.'), findsNothing);
        // mittendrin kaputt
        waker.end(Heard.failed);
        await settle(tester);
        expect(find.text('Lässt sich nicht abspielen.'), findsOneWidget);
        semantics.dispose();
      });

      testWidgets('hört beim Verlassen auf, nicht erst nach der Bewegung', (tester) async {
        final semantics = tester.ensureSemantics();
        tall(tester);
        waker.songs.addAll(songs);
        await showWake(tester);
        await tapOn(tester, find.text('Weckmusik'));
        await tapOn(tester, hear('Morgen'));
        expect(waker.hearing, isNotNull);
        await tester.tap(find.byType(BackButton));
        await tester.pump();
        expect(waker.hearing, isNull);
        await settle(tester);

        // eine andere Seite schiebt sich darüber
        await tapOn(tester, find.text('Weckmusik'));
        await tapOn(tester, hear('Morgen'));
        final context = tester.element(find.byType(TonesScreen));
        unawaited(Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SizedBox())));
        await tester.pump();
        expect(waker.hearing, isNull);
        await settle(tester);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });

      testWidgets('hört auf, wenn das Lied entfernt wird, ein anderes läuft weiter', (tester) async {
        final semantics = tester.ensureSemantics();
        waker.songs.addAll(songs);
        await showTones(tester);
        await tapOn(tester, hear('Morgen'));
        await tapOn(tester, find.byTooltip('Küche entfernen'));
        expect(stop('Morgen'), findsOneWidget);
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        expect(waker.hearing, isNull);
        expect(find.text('Stopp'), findsNothing);
        semantics.dispose();
      });
    });

    group('Lied je Wecker', () {
      Future<void> tapOn(WidgetTester tester, Finder what) async {
        await tester.tap(what);
        await settle(tester);
      }

      Future<String> wakeWith(WidgetTester tester, {int at = 6 * 60 + 30}) async {
        final things = (await tester.runAsync(db.liveTargets))!;
        return alarm(tester, things.isEmpty ? await target(tester) : things.first.$1.id, at: at);
      }

      testWidgets('neuer Wecker: „Alle Lieder im Wechsel“ vorgegeben, Lied wählen, in der Liste steht es', (
        tester,
      ) async {
        tall(tester);
        waker.songs.addAll(songs);
        await target(tester);
        await showWake(tester);
        await tapOn(tester, find.widgetWithText(FilledButton, 'Wecker'));
        expect(find.text('Alle Lieder im Wechsel'), findsOneWidget);
        expect(find.text('Bei jedem Klingeln ist das nächste Lied dran.'), findsOneWidget);
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Regen auf dem Dach'));
        // ein Tipp schließt die Seite nicht
        expect(find.text('Neuer Wecker'), findsNothing);
        await tapOn(tester, find.text('Fertig'));
        expect(find.text('Neuer Wecker'), findsOneWidget);
        expect(find.text('Regen auf dem Dach'), findsOneWidget);
        expect(find.text('Bei jedem Klingeln dieses Lied.'), findsOneWidget);
        expect(waker.choices, isEmpty);
        await tapOn(tester, find.text('Speichern'));
        final id = (await tester.runAsync(db.liveAlarms))!.single.id;
        expect(waker.choices, {
          id: {'b'},
        });
        expect(find.text('Musik: Regen auf dem Dach'), findsOneWidget);
      });

      testWidgets('ohne Änderung an der Musik wird keine geschrieben', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        waker.choices[id] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        expect(find.text('Morgen'), findsOneWidget);
        await tapOn(tester, find.byTooltip('Eine Minute mehr'));
        await tapOn(tester, find.text('Speichern'));
        expect(waker.steps, isEmpty);
        expect(waker.choices, {
          id: {'a'},
        });
      });

      testWidgets('Standardton und zurück zu „Alle Lieder im Wechsel“', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Standardton'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {standardTone},
        });
        expect(find.text('Musik: Standardton'), findsOneWidget);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Standardton'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, isEmpty);
        expect(find.textContaining('Musik: '), findsNothing);
      });

      testWidgets('mehrere Lieder ankreuzen, in Editor und Liste steht die Anzahl', (tester) async {
        final semantics = tester.ensureSemantics();
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        bool on(String row) =>
            tester.getSemantics(find.bySemanticsLabel(RegExp('^$row'))).flagsCollection.isChecked ==
            CheckedState.isTrue;
        expect(on('Alle Lieder im Wechsel'), isTrue);
        await tapOn(tester, find.text('Standardton'));
        expect((on('Alle Lieder im Wechsel'), on('Standardton, ')), (false, true));
        await tapOn(tester, find.text('Küche'));
        await tapOn(tester, find.text('Morgen'));
        expect(
          (on('Standardton, '), on('Küche, '), on('Morgen, '), on('Regen auf dem Dach, ')),
          (false, true, true, false),
        );
        // die Zurück-Geste übernimmt genauso
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.text('2 Lieder'), findsOneWidget);
        expect(find.text('Bei jedem Klingeln ist das nächste davon dran.'), findsOneWidget);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'a', 'c'},
        });
        expect(find.text('Musik: 2 Lieder'), findsOneWidget);
        semantics.dispose();
      });

      testWidgets('das letzte abgewählt: wieder alle im Wechsel; zurückgewählt ist nichts geändert', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        waker.choices[id] = {'a', 'b'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('2 Lieder'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.byType(BackButton));
        expect(find.text('Änderungen verwerfen?'), findsNothing);

        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('2 Lieder'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Regen auf dem Dach'));
        await tapOn(tester, find.text('Fertig'));
        expect(find.text('Alle Lieder im Wechsel'), findsOneWidget);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, isEmpty);
      });

      testWidgets('Seite zu, während noch kopiert wird: das neue Lied ist trotzdem gewählt', (tester) async {
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const [])
          ..copying = Completer();
        final id = await wakeWith(tester);
        waker.choices[id] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Lieder hinzufügen'));
        await tapOn(tester, find.text('Fertig'));
        waker.copying!.complete();
        await settle(tester);
        expect(find.text('2 Lieder'), findsOneWidget);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'a', 'b'},
        });
      });

      // Musik eines Weckers offen, das Kopieren von „Regen auf dem Dach“ läuft
      Future<String> whileCopying(WidgetTester tester, Set<String> kept, String row) async {
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const [])
          ..copying = Completer();
        final id = await wakeWith(tester);
        if (kept.isNotEmpty) waker.choices[id] = kept;
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text(row));
        await tapOn(tester, find.text('Lieder hinzufügen'));
        return id;
      }

      VoidCallback? save(WidgetTester tester) =>
          tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Speichern')).onPressed;

      testWidgets('gespeichert wird erst, wenn das Kopieren fertig ist', (tester) async {
        final id = await whileCopying(tester, const {}, 'Alle Lieder im Wechsel');
        await tapOn(tester, find.text('Fertig'));
        expect(find.text('Wird kopiert …'), findsOneWidget);
        expect(save(tester), isNull);
        await tapOn(tester, find.text('Speichern'));
        expect(find.text('Wecker bearbeiten'), findsOneWidget);
        waker.copying!.complete();
        await settle(tester);
        expect(find.text('Wird kopiert …'), findsNothing);
        expect(find.text('Regen auf dem Dach'), findsOneWidget);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'b'},
        });
      });

      testWidgets('bricht das Kopieren ab, geht Speichern wieder', (tester) async {
        final id = await whileCopying(tester, {'a'}, 'Morgen');
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.byTooltip('Eine Minute mehr'));
        expect(save(tester), isNull);
        waker.copying!.completeError(PlatformException(code: 'failed'));
        await settle(tester);
        expect(find.text('Wird kopiert …'), findsNothing);
        await tapOn(tester, find.text('Speichern'));
        expect((await tester.runAsync(db.liveAlarms))!.single.escapeMin, 6);
        expect(waker.choices, {
          id: {'a'},
        });
      });

      test('auch nach einem unerwarteten Fehler wartet niemand mehr aufs Kopieren', () async {
        waker
          ..picked = (added: [songs.first], failed: const [])
          ..copying = Completer();
        final shelf = ToneShelf(waker, db);
        final chosen = ValueNotifier(const <String>{});
        final copy = shelf.pick(into: chosen);
        await pumpEventQueue();
        expect(shelf.copyingFor(chosen), isTrue);
        waker.copying!.completeError(StateError('kaputt'));
        await expectLater(copy, throwsStateError);
        expect((shelf.busy, shelf.copyingFor(chosen)), (false, false));
      });

      for (final (single, kept) in [
        ('Standardton', {standardTone}),
        ('Alle Lieder im Wechsel', <String>{}),
      ]) {
        testWidgets('„$single“ während des Kopierens angetippt bleibt', (tester) async {
          // „Alle Lieder im Wechsel“ steht hier schon auf Ja, der Tipp zählt trotzdem
          final id = await whileCopying(tester, const {}, 'Alle Lieder im Wechsel');
          await tapOn(tester, find.text(single));
          await tapOn(tester, find.text('Fertig'));
          // für diesen Wecker steht nichts mehr aus
          expect(save(tester), isNotNull);
          waker.copying!.complete();
          await settle(tester);
          expect(find.text(single), findsOneWidget);
          await tapOn(tester, find.text('Speichern'));
          expect(waker.choices, {if (kept.isNotEmpty) id: kept});
          expect(waker.songs, hasLength(2));
        });
      }

      testWidgets('danach doch ein Lied angekreuzt: das neue kommt dazu', (tester) async {
        final id = await whileCopying(tester, const {}, 'Alle Lieder im Wechsel');
        await tapOn(tester, find.text('Standardton'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        expect(save(tester), isNull);
        waker.copying!.complete();
        await settle(tester);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'a', 'b'},
        });
      });

      testWidgets('kopiert „Weckmusik“, lässt sich ein Wecker trotzdem speichern', (tester) async {
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const [])
          ..copying = Completer();
        await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('Weckmusik'));
        await tapOn(tester, find.text('Lieder wählen'));
        await tapOn(tester, find.byType(BackButton));
        await tapOn(tester, find.text('06:30'));
        expect(find.text('Wird kopiert …'), findsNothing);
        expect(save(tester), isNotNull);
        waker.copying!.complete();
        await settle(tester);
        expect(find.text('Alle Lieder im Wechsel'), findsOneWidget);
      });

      testWidgets('mehrere Lieder auf einen Tipp weg: „Rückgängig“ holt sie zurück, auch im Editor', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a', 'b'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('2 Lieder'));
        await tapOn(tester, find.text('Standardton'));
        expect(find.text('2 Lieder abgewählt'), findsOneWidget);
        // ein Lied, das inzwischen dazukam, bleibt
        await tapOn(tester, find.text('Küche'));
        await tapOn(tester, find.text('Rückgängig'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        expect(find.text('3 Lieder abgewählt'), findsOneWidget);
        await tapOn(tester, find.text('Fertig'));
        expect(find.text('Alle Lieder im Wechsel'), findsOneWidget);
        await tapOn(tester, find.text('Rückgängig'));
        expect(find.text('3 Lieder'), findsOneWidget);
      });

      testWidgets('nur ein Lied oder gar keins weg: keine Meldung', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Standardton'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        expect(find.text('Rückgängig'), findsNothing);
      });

      testWidgets('ist auch der Wecker schon zu, bleibt es bei der gespeicherten Wahl', (tester) async {
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const [])
          ..copying = Completer();
        waker.choices[await wakeWith(tester)] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Lieder hinzufügen'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.byType(BackButton));
        waker.copying!.complete();
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Musik: Morgen'), findsOneWidget);
      });

      testWidgets('geändert und zurück: erst nach Rückfrage, gespeichert ist nichts', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.byType(BackButton));
        expect(find.text('Änderungen verwerfen?'), findsOneWidget);
        await tapOn(tester, find.text('Verwerfen'));
        expect(waker.choices, isEmpty);
      });

      testWidgets('in der Auswahl anhören und Lieder hinzufügen, danach ist es still', (tester) async {
        final semantics = tester.ensureSemantics();
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const []);
        await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        expect(find.text('Bisher hast du ein Lied. Mit einem zweiten wechselt es ab.'), findsOneWidget);
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        expect(find.byTooltip('Morgen entfernen'), findsNothing);
        await tapOn(tester, find.text('Lieder hinzufügen'));
        await tapOn(tester, find.bySemanticsLabel('Regen auf dem Dach anhören'));
        expect(waker.heard, ['b']);
        final old = find.bySemanticsLabel(RegExp('^Morgen, 4,2'));
        final fresh = find.bySemanticsLabel(RegExp('^Regen auf dem Dach, '));
        Matcher box({required bool on}) =>
            isSemantics(isInMutuallyExclusiveGroup: false, hasCheckedState: true, isChecked: on, hasTapAction: true);
        // das neue ist gleich angekreuzt, anhören ändert daran nichts
        expect(tester.getSemantics(fresh), box(on: true));
        expect(tester.getSemantics(old), box(on: false));
        await tapOn(tester, find.bySemanticsLabel('Morgen anhören'));
        expect(tester.getSemantics(old), box(on: false));
        expect(
          tester.getSemantics(find.bySemanticsLabel(RegExp('^Standardton, '))),
          isSemantics(isInMutuallyExclusiveGroup: true, hasCheckedState: true, isChecked: false),
        );
        // Doppeltipp: der Wecker darunter bleibt offen
        await tester.tap(find.text('Fertig'));
        await tester.tap(find.text('Fertig'), warnIfMissed: false);
        await tester.pump();
        expect(waker.hearing, isNull);
        await settle(tester);
        expect(find.text('Wecker bearbeiten'), findsOneWidget);
        expect(find.text('Regen auf dem Dach'), findsOneWidget);
        semantics.dispose();
      });

      testWidgets('die Musik geht zuerst raus; scheitert sie, steht der Wecker trotzdem', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        await wakeWith(tester);
        var armed = 0;
        await showWake(
          tester,
          arm: () async {
            armed++;
            waker.steps.add('arm');
            return true;
          },
        );
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        waker.choicesFail = true;
        await tapOn(tester, find.text('Speichern'));
        expect(armed, 1);
        expect(waker.steps, ['choose a', 'arm']);
        expect(find.text('Der Wecker ist gespeichert, die Musik nicht. Wähl sie noch mal aus.'), findsOneWidget);
      });

      testWidgets('hängt die Musik, wird trotzdem gestellt, beim Speichern und beim Rückgängig', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        await showWake(
          tester,
          arm: () async {
            waker.steps.add('arm');
            return true;
          },
        );
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        waker.stuck = Completer();
        await tapOn(tester, find.text('Speichern'));
        expect(waker.steps, ['choose a', 'arm']);
        waker.stuck!.complete();
        await settle(tester);
        expect(waker.choices, {
          id: {'a'},
        });

        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Wecker löschen'));
        waker.steps.clear();
        waker.stuck = Completer();
        await tapOn(tester, find.text('Rückgängig'));
        expect(waker.steps, ['restore', 'arm']);
        waker.stuck!.complete();
        await settle(tester);
        expect(waker.choices, {
          id: {'a'},
        });
      });

      testWidgets('ließ er sich nicht stellen, wird die Musik trotzdem gespeichert', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        await showWake(tester, arm: () async => false);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'a'},
        });
        expect(find.textContaining('nicht gestellt'), findsOneWidget);
      });

      testWidgets('gesperrt: die Meldung ist dieselbe wie bei den anderen Feldern', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        final t = (await tester.runAsync(db.liveTargets))!.single.$1.id;
        waker.frozen.add(held(id, t, berlin('2026-12-10', 6, 30).millisecondsSinceEpoch));
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        await tapOn(tester, find.text('Morgen'));
        await tapOn(tester, find.text('Fertig'));
        await tapOn(tester, find.text('Speichern'));
        expect(
          find.text(
            'Der Wecker um ${shown('2026-12-10', 6, 30)} klingelt noch wie bisher, '
            'danach am Freitag um ${shown('2026-12-11', 6, 30)}.',
          ),
          findsOneWidget,
        );
      });

      testWidgets('Löschen räumt die Wahl weg, „Rückgängig“ bringt sie zurück', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        waker.choices[id] = {'a'};
        await showWake(tester);
        expect(find.text('Musik: Morgen'), findsOneWidget);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Wecker löschen'));
        expect(waker.choices, isEmpty);
        await tapOn(tester, find.text('Rückgängig'));
        expect(waker.choices, {
          id: {'a'},
        });
        expect(find.text('Musik: Morgen'), findsOneWidget);
      });

      testWidgets('kommt die Musik beim Rückgängig nicht zurück, sagt es ein Satz', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Wecker löschen'));
        waker.choicesFail = true;
        await tapOn(tester, find.text('Rückgängig'));
        expect(find.text('06:30'), findsOneWidget);
        expect(find.text('Der Wecker ist wieder da, seine Musik nicht. Wähl sie noch mal aus.'), findsOneWidget);
      });

      testWidgets('Lied entfernt und sofort zurück: Meldung und „Rückgängig“ kommen trotzdem', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('Weckmusik'));
        waker.removing = Completer();
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        await tapOn(tester, find.byType(BackButton));
        expect(find.byType(TonesScreen), findsNothing);
        waker.removing!.complete();
        await settle(tester);
        expect(find.text('Entfernt. Dein Wecker um 06:30 spielt jetzt alle Lieder im Wechsel.'), findsOneWidget);
        waker.tidied = true;
        await tapOn(tester, find.text('Rückgängig'));
        expect(find.text('Morgen ist schon weg. Wähl das Lied noch mal aus.'), findsOneWidget);
      });

      testWidgets('klemmt die Liste nach der Auswahl, bleibt die Wahl', (tester) async {
        tall(tester);
        waker
          ..songs.add(songs.first)
          ..picked = (added: [songs[1]], failed: const []);
        final id = await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        await tapOn(tester, find.text('Alle Lieder im Wechsel'));
        waker.listFails = true;
        await tapOn(tester, find.text('Lieder hinzufügen'));
        await tapOn(tester, find.byType(BackButton));
        // den Namen kennt der Editor noch nicht
        expect(find.text('Alle Lieder im Wechsel'), findsNothing);
        expect(find.textContaining('Der Wecker klingelt trotzdem.'), findsOneWidget);
        await tapOn(tester, find.text('Speichern'));
        expect(waker.choices, {
          id: {'b'},
        });
      });

      testWidgets('festes Lied entfernt: die Meldung nennt den Wecker, „Rückgängig“ stellt beides her', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        final id = await wakeWith(tester);
        waker.choices[id] = {'a'};
        await showWake(tester);
        await tapOn(tester, find.text('Weckmusik'));
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        expect(find.text('Entfernt. Dein Wecker um 06:30 spielt jetzt alle Lieder im Wechsel.'), findsOneWidget);
        await tapOn(tester, find.byType(BackButton));
        expect(find.textContaining('Musik: '), findsNothing);
        await tapOn(tester, find.text('Rückgängig'));
        expect(waker.songs, songs);
        expect(find.text('Musik: Morgen'), findsOneWidget);
      });

      testWidgets('eins von mehreren entfernt: der Wecker behält die anderen', (tester) async {
        tall(tester);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a', 'b'};
        await showWake(tester);
        expect(find.text('Musik: 2 Lieder'), findsOneWidget);
        await tapOn(tester, find.text('Weckmusik'));
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        expect(find.text('Entfernt: Morgen'), findsOneWidget);
        await tapOn(tester, find.byTooltip('Regen auf dem Dach entfernen'));
        expect(find.text('Entfernt. Dein Wecker um 06:30 spielt jetzt alle Lieder im Wechsel.'), findsOneWidget);
      });

      testWidgets('mehrere Wecker und das letzte Lied', (tester) async {
        waker.songs.addAll(songs.take(2));
        for (final (at, tone) in [(7 * 60, 'a'), (6 * 60 + 30, 'a'), (8 * 60, 'b')]) {
          waker.choices[await wakeWith(tester, at: at)] = {tone};
        }
        await showTones(tester);
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        expect(
          find.text('Entfernt. Deine Wecker um 06:30 und 07:00 spielen jetzt alle Lieder im Wechsel.'),
          findsOneWidget,
        );
        await tapOn(tester, find.byTooltip('Regen auf dem Dach entfernen'));
        expect(find.text('Entfernt. Dein Wecker um 08:00 spielt jetzt den Standardton.'), findsOneWidget);
      });

      testWidgets('ohne Lieder sagt der Editor, was klingelt; klemmt die Liste, geht Speichern trotzdem', (
        tester,
      ) async {
        tall(tester);
        final id = await wakeWith(tester);
        await showWake(tester);
        await tapOn(tester, find.text('06:30'));
        expect(find.text('Ohne eigene Lieder klingelt der Standardton.'), findsOneWidget);
        await tapOn(tester, find.byType(BackButton));
        waker
          ..tonesFail = true
          ..choices[id] = {'a'};
        await tapOn(tester, find.text('06:30'));
        expect(find.textContaining('Der Wecker klingelt trotzdem.'), findsOneWidget);
        await tapOn(tester, find.byTooltip('Eine Minute mehr'));
        await tapOn(tester, find.text('Speichern'));
        expect((await tester.runAsync(db.liveAlarms))!.single.escapeMin, 6);
        expect(waker.choices, {
          id: {'a'},
        });
      });

      for (final (scale, look) in [(1.0, Brightness.light), (2.0, Brightness.light), (2.0, Brightness.dark)]) {
        testWidgets('Liste, Editor und Auswahl bei ${(scale * 100).round()} %, ${look.name}, langer Name', (
          tester,
        ) async {
          await loadFonts();
          phone(tester);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final long = '2019-11-03_Aufnahme_' * 8;
          waker
            ..songs.addAll([...songs, (id: 'd', name: '$long.m4a', bytes: 900)])
            ..refuse = Heard.failed;
          final id = await wakeWith(tester);
          waker.choices[id] = {'d'};
          final tag = '${(scale * 100).round()}-${look.name}';
          final row = (await tester.runAsync(db.liveAlarms))!.single;
          Future<void> show(String name, Widget page, {String? to}) async {
            await tester.pumpWidget(const SizedBox());
            await tester.pumpWidget(
              RepaintBoundary(
                key: pictureFrame,
                child: app(page, look: look),
              ),
            );
            await settle(tester);
            if (to != null) {
              await tester.scrollUntilVisible(find.text(to), 200, scrollable: find.byType(Scrollable).first);
              await tester.pumpAndSettle();
            }
            if (name.startsWith('musik')) {
              await tester.scrollUntilVisible(find.bySemanticsLabel('Morgen anhören'), 200);
              await tester.ensureVisible(find.bySemanticsLabel('Morgen anhören'));
              await tester.pumpAndSettle();
              await tester.tap(find.bySemanticsLabel('Morgen anhören'));
              await settle(tester);
              expect(find.text('Lässt sich nicht abspielen.'), findsOneWidget);
              await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
              await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
              await expectLater(tester, meetsGuideline(textContrastGuideline));
            }
            expect(tester.takeException(), isNull);
            await takePicture(tester, '$name-$tag');
          }

          final semantics = tester.ensureSemantics();
          final shelf = ToneShelf(waker, db);
          await show('musik-verwalten', TonesScreen(shelf: shelf));
          await show('musik-waehlen', TonesScreen(shelf: shelf, chosen: ValueNotifier({'a', 'd'})));
          await show(
            'editor',
            AlarmEditorScreen(db: db, waker: waker, vision: vision, shelf: shelf, alarm: row, now: () => wednesday),
            to: 'Musik',
          );
          await show(
            'liste',
            WakeScreen(
              arm: () async => true,
              db: db,
              notifier: FakeNotifier(),
              waker: waker,
              vision: vision,
              now: () => wednesday,
            ),
            to: 'Musik: $long',
          );
          semantics.dispose();
        });
      }

      testWidgets('200 %: die Meldung mit zwei Weckern passt ganz hin', (tester) async {
        phone(tester);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        waker.songs.addAll(songs);
        waker.choices[await wakeWith(tester)] = {'a'};
        waker.choices[await wakeWith(tester, at: 7 * 60)] = {'a'};
        await showTones(tester);
        await tester.ensureVisible(find.byTooltip('Morgen entfernen'));
        await tester.pumpAndSettle();
        await tapOn(tester, find.byTooltip('Morgen entfernen'));
        final line = tester.renderObject<RenderParagraph>(find.textContaining('Entfernt. Deine Wecker'));
        expect(line.didExceedMaxLines, isFalse);
      });
    });

    group('Kanal', () {
      const wake = MethodChannel('schritt/wake');
      final calls = <MethodCall>[];
      Object? answer;

      setUp(() {
        calls.clear();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(wake, (call) async {
          calls.add(call);
          return answer;
        });
      });
      tearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(wake, null),
      );

      test('Liste, Auswahl, Entfernen und Zurückholen', () async {
        final row = {'id': 'a', 'name': 'Morgen.mp3', 'bytes': 4200000};
        answer = [row];
        expect(await PluginWaker().tones(), [songs.first]);
        answer = {
          'added': [row],
          'failed': [
            {'name': 'x', 'why': 'noSpace'},
          ],
        };
        final picked = await PluginWaker().addTones();
        answer = 2;
        expect(await PluginWaker().pickTones(), 2);
        expect(picked.added, [songs.first]);
        expect(picked.failed, [(name: 'x', why: ToneFault.noSpace)]);
        answer = null;
        await PluginWaker().removeTone('a');
        expect(await PluginWaker().restoreTone('a'), isFalse);
        expect(
          [for (final c in calls) (c.method, c.arguments)],
          [('tones', null), ('addTones', null), ('pickTones', null), ('removeTone', 'a'), ('restoreTone', 'a')],
        );
      });

      test('Vorhören und Lied je Wecker', () async {
        answer = {
          'w': ['a', 'b'],
          'v': ['standard'],
        };
        expect(await PluginWaker().toneChoices(), {
          'w': {'a', 'b'},
          'v': {standardTone},
        });
        answer = null;
        expect(await PluginWaker().toneChoices(), isEmpty);
        await PluginWaker().chooseTones('w', {'a', 'b'});
        await PluginWaker().chooseTones('w', {});
        await PluginWaker().dropChoice('w');
        await PluginWaker().restoreChoice('w');
        for (final heard in Heard.values) {
          answer = heard.name;
          expect(await PluginWaker().hearTone('a'), heard);
        }
        await PluginWaker().hushTone();
        expect(
          [for (final c in calls.skip(2)) '${c.method} ${c.arguments}'],
          [
            'chooseTones {alarmId: w, tones: [a, b]}',
            'chooseTones {alarmId: w, tones: []}',
            'dropChoice w',
            'restoreChoice w',
            for (final _ in Heard.values) 'hearTone a',
            'hushTone null',
          ],
        );
      });
    });
  });

  group('Gegenstand', () {
    // höher als ein Handy, sonst baut die Liste den Auslöser unter der Kamera gar nicht erst
    setUp(() {
      final view = TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
      view.physicalSize = const Size(1080, 4000);
      view.devicePixelRatio = 2.75;
    });
    tearDown(() => TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!.reset());

    // Vorschaubild schreiben ist echte Datei-Arbeit, so lange dreht der Ring im Platz
    Future<void> shoot(WidgetTester tester) async {
      await tester.tap(find.byType(Shutter));
      for (var i = 0; i < 50 && (i == 0 || find.byType(CircularProgressIndicator).evaluate().isNotEmpty); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await settle(tester);
    }

    // bis der Auslöser unten am Rand steht
    Future<void> toShutter(WidgetTester tester) async {
      await tester.scrollUntilVisible(find.byType(Shutter), 100, scrollable: find.byType(Scrollable).first);
      await Scrollable.ensureVisible(tester.element(find.byType(Shutter)), alignment: 1);
      await tester.pumpAndSettle();
    }

    testWidgets('das Kamerabild ist ganz zu sehen und so breit wie die Seite', (tester) async {
      phone(tester);
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      await toShutter(tester);
      final pic = tester.getRect(find.byKey(FakeLens.picture));
      expect(pic.width, 320);
      expect(pic.height, closeTo(320 * 4 / 3, 1));
      expect(pic.top, greaterThan(kToolbarHeight));
      expect(tester.getTopLeft(find.byType(Shutter)).dy - pic.bottom, 12);
    });

    testWidgets('quer passt das Kamerabild zwischen Titel und Speichern', (tester) async {
      phone(tester, const Size(780, 360));
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      await tester.scrollUntilVisible(find.byKey(FakeLens.picture), 100, scrollable: find.byType(Scrollable).first);
      expect(
        tester.getSize(find.byKey(FakeLens.picture)).height,
        lessThanOrEqualTo(tester.getSize(find.byType(ListView)).height),
      );
    });

    testWidgets('drei Fotos, Ausreißer, Jetzt testen, Speichern', (tester) async {
      vision.outliers = [1];
      vision.checks.add(const WakeCheck(pass: false, score: 0.4, dark: true));
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      expect(find.text('Testen geht ab 3 Fotos.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Kaffeemaschine');
      for (var i = 0; i < 3; i++) {
        await shoot(tester);
      }
      expect(find.text('Dieses Foto passt nicht zu den anderen.'), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('Foto 2')).value, 'passt nicht zu den anderen');
      expect(find.text('Ersetzen'), findsOneWidget);
      // bei genau 3 Fotos darf keins weg
      expect(find.text('Löschen'), findsNothing);

      await tester.scrollUntilVisible(find.text('Jetzt testen'), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Jetzt testen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Jetzt testen'));
      await settle(tester);
      expect(find.text('Zu dunkel. Taschenlampe an?'), findsOneWidget);
      vision.checks.add(const WakeCheck(pass: false, score: 0.4, dark: false));
      await tester.tap(find.text('Jetzt testen'));
      await settle(tester);
      expect(find.text('Passt nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.'), findsOneWidget);
      await tester.tap(find.text('Jetzt testen'));
      await settle(tester);
      expect(find.text('Passt.'), findsOneWidget);

      await tester.tap(find.text('Speichern'));
      await settle(tester);
      final (saved, refs) = (await tester.runAsync(db.liveTargets))!.single;
      expect(saved.name, 'Kaffeemaschine');
      expect(refs, hasLength(3));
      for (final r in refs) {
        expect(File('${dir.path}/${r.thumbPath}').existsSync(), isTrue);
      }
    });

    testWidgets('neu, beim Speichern auf ein Foto getippt: kein Blatt darüber, kein zweiter', (tester) async {
      await tester.pumpWidget(app(const Scaffold(body: Text('drunter'))));
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens),
            ),
          )
          .ignore();
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        await shoot(tester);
      }
      await tester.enterText(find.byType(TextField), 'Kanne');
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      final go = await holdDb(tester);
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      await tester.tap(find.byType(RefThumb).first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      go.complete();
      await settle(tester);
      expect(find.text(notSaved), findsNothing);
      expect(find.byType(TargetScreen), findsNothing);
      expect(find.text('drunter'), findsOneWidget);
      expect(await tester.runAsync(db.liveTargets), hasLength(1));
    });

    testWidgets('ein neues Foto richtet sich nach den alten, das ersetzte zählt dabei nicht', (tester) async {
      await target(tester);
      final saved = (await tester.runAsync(db.liveTargets))!.single;
      for (final (i, r) in saved.$2.indexed) {
        File('${dir.path}/${r.thumbPath}')
          ..createSync(recursive: true)
          ..writeAsBytesSync([i]);
      }
      vision.outliers = [0];
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, target: saved, lens: () => lens)));
      await settle(tester);
      await tester.ensureVisible(find.text('Ersetzen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ersetzen'));
      await settle(tester);
      await shoot(tester);
      expect(vision.likes.single, [1]);
    });

    testWidgets('ohne Speichern bleiben keine Vorschaubilder liegen', (tester) async {
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      await shoot(tester);
      expect(Directory('${dir.path}/wake/thumbs').listSync(), hasLength(1));

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(Directory('${dir.path}/wake/thumbs').listSync(), isEmpty);
    });

    testWidgets('Name fehlt: Hinweis statt Speichern', (tester) async {
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.text('Gib dem Gegenstand noch einen Namen.'), findsOneWidget);
    });

    testWidgets('Kamera ohne Erlaubnis: ruhiger Satz mit Weg in die Einstellungen', (tester) async {
      lens.allowed = false;
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, lens: () => lens)));
      await settle(tester);
      expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      expect(find.text('In Android öffnen'), findsOneWidget);
      expect(find.byType(Shutter), findsNothing);
    });

    testWidgets('Gegenstand in Benutzung: WakeRuleError als Text', (tester) async {
      await alarm(tester, await target(tester));
      final saved = (await tester.runAsync(db.liveTargets))!.single;
      await tester.pumpWidget(app(TargetScreen(db: db, vision: vision, waker: waker, target: saved, lens: () => lens)));
      await settle(tester);
      await tester.scrollUntilVisible(find.text('Gegenstand löschen'), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Gegenstand löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gegenstand löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Löschen'));
      await settle(tester);
      expect(find.text('Den nutzt noch dein Wecker um 06:30.'), findsOneWidget);
      expect(await tester.runAsync(db.liveTargets), hasLength(1));
      expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Gegenstand löschen')).onPressed, isNotNull);
    });

    testWidgets('Löschen erst nach Rückfrage', (tester) async {
      await target(tester);
      final saved = (await tester.runAsync(db.liveTargets))!.single;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => TargetScreen(db: db, vision: vision, waker: waker, target: saved, lens: () => lens),
                ),
              ),
              child: const Text('auf'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('auf'));
      await settle(tester);
      Future<void> ask() async {
        await tester.scrollUntilVisible(
          find.text('Gegenstand löschen'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Gegenstand löschen'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Gegenstand löschen'));
        await tester.pumpAndSettle();
        expect(find.text('Gegenstand löschen?'), findsOneWidget);
      }

      await ask();
      await tester.tap(find.text('Abbrechen'));
      await settle(tester);
      expect(await tester.runAsync(db.liveTargets), hasLength(1));

      await ask();
      await tester.tap(find.widgetWithText(TextButton, 'Löschen'));
      await settle(tester);
      expect(await tester.runAsync(db.liveTargets), isEmpty);
      expect(find.byType(TargetScreen), findsNothing);
    });

    Future<void> edit(WidgetTester tester) async {
      final thing = (await tester.runAsync(db.liveTargets))!.single;
      await tester.pumpWidget(app(const Scaffold(body: Text('drunter'))));
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => TargetScreen(db: db, vision: vision, waker: waker, target: thing, lens: () => lens),
            ),
          )
          .ignore();
      await settle(tester);
    }

    Future<void> delete(WidgetTester tester) async {
      await tester.tap(find.text('Gegenstand löschen'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Löschen').last);
      await settle(tester);
    }

    testWidgets('Speichern oder Löschen scheitert: Satz da, Eingabe da, der zweite Tipp klappt', (tester) async {
      await target(tester);
      await edit(tester);
      await tester.enterText(find.byType(TextField), 'Kanne');
      await tester.pump();
      await block(tester, 'INSERT', 'wake_targets');
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Kanne');
      await unblock(tester);
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(find.text('drunter'), findsOneWidget);
      expect(find.text(notSaved), findsNothing);
      expect((await tester.runAsync(db.liveTargets))!.single.$1.name, 'Kanne');

      await edit(tester);
      await block(tester, 'UPDATE', 'wake_targets');
      await delete(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.byType(TargetScreen), findsOneWidget);
      await unblock(tester);
      await delete(tester);
      expect(find.text('drunter'), findsOneWidget);
      expect(await tester.runAsync(db.liveTargets), isEmpty);
    });

    testWidgets('gespeichert, nur die Sperrfrist ist nicht lesbar: die Seite geht zu wie sonst', (tester) async {
      await target(tester);
      waker.lockedFails = true;
      await edit(tester);
      await tester.enterText(find.byType(TextField), 'Kanne');
      await tester.pump();
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsNothing);
      expect(find.text('drunter'), findsOneWidget);
      expect((await tester.runAsync(db.liveTargets))!.single.$1.name, 'Kanne');

      await edit(tester);
      await delete(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(notSaved), findsNothing);
      expect(find.text('drunter'), findsOneWidget);
      expect(await tester.runAsync(db.liveTargets), isEmpty);
    });

    testWidgets('Zurück mitten im Speichern: weder zu noch gefragt', (tester) async {
      final id = await target(tester);
      final thing = (await tester.runAsync(db.liveTargets))!.single;
      for (final name in ['Kaffeemaschine', 'Kanne']) {
        await tester.pumpWidget(app(const Scaffold(body: Text('drunter'))));
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push(
              MaterialPageRoute<void>(
                builder: (_) => TargetScreen(db: db, vision: vision, waker: waker, target: thing, lens: () => lens),
              ),
            )
            .ignore();
        await settle(tester);
        await tester.enterText(find.byType(TextField), name);
        await tester.pump();
        final go = await holdDb(tester);
        await tester.tap(find.text('Speichern'));
        await tester.pump();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Änderungen verwerfen?'), findsNothing);
        expect(find.byType(TargetScreen), findsOneWidget);
        go.complete();
        await settle(tester);
        expect(find.byType(TargetScreen), findsNothing);
        expect(find.text('drunter'), findsOneWidget);
        expect(
          (await tester.runAsync(db.liveTargets))!.single.$1,
          isA<WakeTarget>().having((t) => (t.id, t.name), 'Gegenstand', (id, name)),
        );
        await tester.pumpWidget(const SizedBox());
      }
    });

    group('Der Wecker geht vor', () {
      late List<FakeLens> lenses;
      late Completer<void> gate;
      var opened = 0;

      Future<void> life(WidgetTester tester, AppLifecycleState state) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/lifecycle',
          const StringCodec().encodeMessage('$state'),
          (_) {},
        );
        await settle(tester);
      }

      Future<void> open(
        WidgetTester tester, {
        bool slow = false,
        AppLifecycleState state = AppLifecycleState.resumed,
      }) async {
        lenses = [];
        gate = Completer();
        opened = 0;
        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        await life(tester, state);
        await tester.pumpWidget(
          app(
            TargetScreen(
              db: db,
              vision: vision,
              waker: waker,
              lens: () {
                lenses.add(
                  FakeLens()
                    ..gate = slow && lenses.isEmpty ? gate : null
                    ..onOpen = () => opened++,
                );
                return lenses.last;
              },
            ),
          ),
        );
        await settle(tester);
      }

      VoidCallback? shutter(WidgetTester tester) => tester.widget<Shutter>(find.byType(Shutter)).onPressed;

      testWidgets('nicht mehr vorne: Kamera gleich zu, danach wieder auf', (tester) async {
        await open(tester);
        await life(tester, AppLifecycleState.inactive);
        expect((opened, lenses.first.closed), (1, 1));
        await life(tester, AppLifecycleState.paused);
        expect(opened, 1);
        await life(tester, AppLifecycleState.resumed);
        expect(opened, 2);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('verborgen, während die Kamera startet: die nächste wartet, bis die alte zu ist', (tester) async {
        await open(tester, slow: true);
        await life(tester, AppLifecycleState.paused);
        await life(tester, AppLifecycleState.resumed);
        expect((opened, lenses.first.closed), (1, 1));
        expect(find.text('Kamera startet …'), findsOneWidget);
        expect(shutter(tester), isNull);

        gate.complete();
        await settle(tester);
        expect(opened, 2);
        expect(find.text('Kamera startet …'), findsNothing);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('verloren: ein Satz, „Noch mal versuchen“ holt sie zurück', (tester) async {
        await open(tester);
        lenses.last.lose();
        await settle(tester);
        expect(find.text('Die Kamera geht gerade nicht.'), findsOneWidget);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await tester.tap(find.text('Noch mal versuchen'));
        await settle(tester);
        expect(opened, 2);
        expect(find.text('Die Kamera geht gerade nicht.'), findsNothing);
        expect(shutter(tester), isNotNull);
      });

      final restart = find.widgetWithText(TextButton, 'Kamera\nneu starten');

      testWidgets('ist das Bild still schwarz geworden, holt „Kamera neu starten“ es zurück', (tester) async {
        await open(tester);
        lenses.last.blind = true;
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await tester.tap(restart);
        await settle(tester);
        expect((opened, lenses.length, lenses.first.closed), (2, 2, 1));
        await shoot(tester);
        expect(lenses.last.shots, 1);
      });

      testWidgets('hängt das Auslösen, geht der Neustart trotzdem und danach ein neues Foto', (tester) async {
        await open(tester);
        lenses.first.hold = Completer();
        await tester.tap(find.byType(Shutter));
        await tester.pump(const Duration(seconds: 10));
        expect(shutter(tester), isNull);
        await tester.tap(restart);
        await settle(tester);
        expect(find.textContaining('Das Foto hat nicht geklappt'), findsNothing);
        await shoot(tester);
        expect(lenses.last.shots, 1);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('„Kamera neu starten“ ist in den ersten 3 Sekunden des Öffnens gesperrt', (tester) async {
        VoidCallback? press() => tester.widget<TextButton>(restart).onPressed;
        await open(tester, slow: true);
        await tester.pump(const Duration(seconds: 2));
        expect(press(), isNull);
        await tester.pump(const Duration(seconds: 1));
        expect(press(), isNotNull);
        await tester.tap(restart);
        await settle(tester);
        expect((lenses.length, press()), (2, null));
        gate.complete();
        await settle(tester);
        expect(press(), isNotNull);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('klingelt es schon beim Aufbau der Seite, bleibt die Kamera zu', (tester) async {
        await open(tester, state: AppLifecycleState.inactive);
        expect(opened, 0);
        await life(tester, AppLifecycleState.resumed);
        expect(opened, 1);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('hängt die alte Kamera, geht sie nach 3 Sekunden auf und danach noch einmal', (tester) async {
        await open(tester, slow: true);
        await life(tester, AppLifecycleState.paused);
        await life(tester, AppLifecycleState.resumed);
        expect(opened, 1);
        await tester.pump(const Duration(seconds: 4));
        await settle(tester);
        expect(opened, 2);
        lenses.first.takes = lenses.last;
        gate.complete();
        await tester.pump(const Duration(seconds: 2));
        await settle(tester);
        expect(opened, 3);
        expect(lenses.last.blind, isFalse);
      });

      testWidgets('mit Licht getestet, dann zu: sie fragt nicht nach der Taschenlampe', (tester) async {
        await target(tester);
        final saved = (await tester.runAsync(db.liveTargets))!.single;
        await life(tester, AppLifecycleState.resumed);
        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        await tester.pumpWidget(
          app(TargetScreen(db: db, vision: vision, waker: waker, target: saved, lens: () => lens)),
        );
        await settle(tester);
        final checked = vision.pending = Completer();
        await tester.tap(find.text('Taschenlampe'));
        await tester.pump();
        await tester.ensureVisible(find.text('Jetzt testen'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Jetzt testen'));
        await tester.pump();
        await life(tester, AppLifecycleState.inactive);
        checked.complete(const WakeCheck(pass: false, score: 0.3, dark: true));
        await life(tester, AppLifecycleState.resumed);
        expect(find.text('Zu dunkel. Taschenlampe an?'), findsNothing);
        expect(find.text('Passt nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.'), findsOneWidget);
      });

      testWidgets('ohne Recht fragt sie beim Zurückkommen nicht noch einmal', (tester) async {
        await open(tester);
        waker.camera = false;
        await life(tester, AppLifecycleState.inactive);
        await life(tester, AppLifecycleState.resumed);
        expect(opened, 1);
        expect(find.textContaining('Kriegich darf die Kamera nicht nutzen.'), findsOneWidget);
      });
    });
  });

  group('ringMain', () {
    const wake = MethodChannel('schritt/wake');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final started = DateTime(2026, 12, 10, 6, 41).millisecondsSinceEpoch;
    final planned = DateTime(2026, 12, 10, 6, 30).millisecondsSinceEpoch;

    // Antworten von Kotlin; was fehlt, ist null
    Future<List<String>> start(WidgetTester tester, Map<String, Object? Function()> kotlin) async {
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(wake, (call) async {
          calls.add(call.method);
          return kotlin[call.method]?.call();
        })
        ..setMockMethodCallHandler(paths, (_) async => dir.path);
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(wake, null)
          ..setMockMethodCallHandler(paths, null);
      });
      await tester.runAsync(ringMain);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      return calls;
    }

    Map<String, Object?> ringing() => {
      'targetId': 'x',
      'atMs': planned,
      'startedAt': started,
      'escapeMin': 5,
      'escapeOpen': true,
      'emergencyLeft': 2,
    };

    Future<void> kotlin(WidgetTester tester, String event) => tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(wake.name, wake.codec.encodeMethodCall(MethodCall(event)), (_) {});

    testWidgets('der Gegenstand gehört zur ersten Weckzeit, nicht zum Start', (tester) async {
      Map<String, Object?> entry(String name, [int? until]) => {
        'id': 'x',
        'name': name,
        'threshold': 0.7,
        'refs': <String>[],
        'until': ?until,
      };
      await tester.runAsync(() async {
        await Directory('${dir.path}/wake').create();
        await File('${dir.path}/wake/targets.json').writeAsString(
          jsonEncode({
            'model': wakeModel(),
            'targets': [entry('neu'), entry('gesperrt', planned), entry('falsch', started)],
          }),
        );
      });
      await start(tester, {'ringing': ringing});
      expect(tester.widget<RingScreen>(find.byType(RingScreen)).target?.name, 'gesperrt');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('nach ended geht kein stop mehr hinaus', (tester) async {
      final calls = await start(tester, {'ringing': ringing, 'stop': () => true});
      await kotlin(tester, 'ended');
      expect(tester.widget<RingScreen>(find.byType(RingScreen)).ended.value, isTrue);
      await tester.tap(find.text('Geht heute nicht'));
      await tester.pumpAndSettle();
      expect(calls, isNot(contains('stop')));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('stop nennt den Termin, ohne ringing() fehlt er', (tester) async {
      final sent = <Object?>[];
      Future<void> escape(Object? Function() answer) async {
        await start(tester, {'ringing': answer});
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(wake, (call) async {
          sent.add(call.arguments);
          return true;
        });
        await tester.tap(find.text('Geht heute nicht'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }

      await escape(ringing);
      await escape(() => throw PlatformException(code: 'error'));
      expect(sent, [
        {'how': 'escape', 'atMs': planned},
        {'how': 'escape', 'atMs': null},
      ]);
    });

    testWidgets('ringing() wirft: ohne Foto, aber mit beiden Ausgängen', (tester) async {
      var open = false;
      final calls = await start(tester, {'ringing': () => throw PlatformException(code: 'error'), 'stop': () => open});
      expect(tester.takeException(), isNull);
      expect(find.text('Heute klappt das Foto nicht.'), findsOneWidget);
      // die Zahl kennt hier niemand, also steht keine da
      expect(find.text('Notabschaltung halten'), findsWidgets);
      await tester.tap(find.text('Geht heute nicht'));
      await tester.pumpAndSettle();
      expect(calls.last, 'stop');
      // Kotlin lehnt noch ab, der Knopf bleibt für später
      expect(find.text('Heute klappt das Foto nicht.'), findsOneWidget);
      open = true;
      await tester.tap(find.text('Geht heute nicht'));
      await tester.pumpAndSettle();
      expect(find.text('Ist okay. Ruh dich aus.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Klingel-Bildschirm', () {
    testWidgets('Notausgang erst nach escapeOpen', (tester) async {
      final escape = ValueNotifier(false);
      final stops = await showRing(tester, escape: escape);
      expect(find.text('06:30'), findsOneWidget);
      expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
      expect(find.text('Geht heute nicht'), findsNothing);

      final said = <String>[];
      tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (
        msg,
      ) async {
        said.add('${(msg! as Map)['data']}');
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
          SystemChannels.accessibility,
          null,
        ),
      );
      escape.value = true;
      await tester.pumpAndSettle();
      expect(said.join(), contains('„Geht heute nicht“ ist jetzt da.'));
      // die kostenlose Pille steht ganz unten, unter der Notabschaltung
      expect(
        tester.getRect(find.text('Geht heute nicht')).top,
        greaterThan(tester.getRect(find.text('Notabschaltung halten · noch 2').first).bottom),
      );
      await tester.tap(find.text('Geht heute nicht'));
      await tester.pumpAndSettle();
      expect(stops, ['escape']);
      expect(find.text('Ist okay. Ruh dich aus.'), findsOneWidget);
    });

    testWidgets('meldet ringing() den Notausgang schon offen, steht er gleich da', (tester) async {
      await showRing(tester, escape: ValueNotifier(true));
      expect(find.text('Geht heute nicht'), findsOneWidget);
    });

    testWidgets('dunkler Fehlversuch hebt die Taschenlampe hervor, nach dem dritten der Hinweis', (tester) async {
      vision.checks.addAll(const [
        WakeCheck(pass: false, score: 0.3, dark: true),
        WakeCheck(pass: false, score: 0.3, dark: false),
        WakeCheck(pass: false, score: 0.3, dark: false),
      ]);
      final stops = await showRing(tester);
      final ink = Palette.dark.ink;
      Color? torch() => tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Taschenlampe'))
          .style!
          .backgroundColor!
          .resolve({});
      expect(torch(), isNot(ink));

      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      expect(find.text('Passt noch nicht. Taschenlampe an?'), findsOneWidget);
      expect(torch(), ink);
      await tester.tap(find.text('Taschenlampe'));
      await tester.pumpAndSettle();
      expect(lens.torchOn, isTrue);
      expect(find.byIcon(Icons.flashlight_on_rounded), findsOneWidget);

      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      expect(find.text('Passt noch nicht.'), findsOneWidget);
      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      expect(find.text('Passt noch nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.'), findsOneWidget);
      expect(stops, isEmpty);
    });

    testWidgets('passendes Foto stoppt mit photo', (tester) async {
      final stops = await showRing(tester);
      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      expect(stops, ['photo']);
      expect(find.text('Passt. Schönen Tag.'), findsOneWidget);
      expect(find.byType(Shutter), findsNothing);
    });

    testWidgets('ohne passenden Gegenstand nur Satz mit Uhrzeit und Notausgang', (tester) async {
      final escape = ValueNotifier(false);
      await showRing(tester, noTarget: true, escape: escape);
      expect(find.text('Heute klappt das Foto nicht. Um 06:35 kannst du aufhören.'), findsOneWidget);
      expect(find.byType(Shutter), findsNothing);
      expect(find.text('Kamera startet …'), findsNothing);

      escape.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Heute klappt das Foto nicht.'), findsOneWidget);
      expect(find.text('Geht heute nicht'), findsOneWidget);
    });

    testWidgets('Kamera kaputt: Satz mit Uhrzeit, kein Auslöser', (tester) async {
      lens.broken = true;
      await showRing(tester);
      expect(find.text('Die Kamera geht gerade nicht. Um 06:35 kannst du aufhören.'), findsOneWidget);
      expect(find.byType(Shutter), findsNothing);
    });

    testWidgets('Fehler beim Prüfen zählen nicht als Fehlversuch', (tester) async {
      lens.jammed = true;
      final stops = await showRing(tester);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
      }
      expect(find.text('Das Foto hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);

      lens.jammed = false;
      vision.checks.add(const WakeCheck(pass: false, score: 0.3, dark: false));
      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      // erst jetzt der erste echte Fehlversuch, nicht schon der vierte
      expect(find.text('Passt noch nicht.'), findsOneWidget);
      expect(stops, isEmpty);
    });

    group('Kamera weg', () {
      const sorry = 'Das Foto hat nicht geklappt. Versuch es noch mal.';
      var opened = 0;
      setUp(() {
        opened = 0;
        lens.onOpen = () => opened++;
      });

      VoidCallback? shutter(WidgetTester tester) => tester.widget<Shutter>(find.byType(Shutter)).onPressed;

      final again = find.widgetWithText(OutlinedButton, 'Noch mal versuchen');
      final restart = find.widgetWithText(TextButton, 'Kamera\nneu starten');

      testWidgets('scheitert das Auslösen, geht sie neu auf, je Foto einmal', (tester) async {
        lens.jammed = true;
        final stops = await showRing(tester);
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.byType(Shutter));
          await tester.pumpAndSettle();
          expect((opened, lens.closed), (i + 2, i + 1));
          expect(find.text(sorry), findsOneWidget);
        }
        await tester.pump(const Duration(minutes: 1));
        expect(opened, 3);

        lens.jammed = false;
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      testWidgets('streikt nur das Modell, bleibt sie offen', (tester) async {
        vision.pending = Completer();
        await showRing(tester);
        await tester.tap(find.byType(Shutter));
        await tester.pump();
        vision.pending!.completeError(StateError('Modell'));
        await tester.pumpAndSettle();
        expect(find.text(sorry), findsOneWidget);
        expect((opened, lens.closed), (1, 0));
      });

      testWidgets('verloren ohne Auslösen: sie kommt von selbst wieder, aber nicht endlos', (tester) async {
        final stops = await showRing(tester);
        for (var i = 0; i < 4; i++) {
          expect(shutter(tester), isNotNull);
          lens.lose();
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpAndSettle();
        }
        await tester.pump(const Duration(minutes: 1));
        expect(opened, 4);
        // kein schwarzes Bild mit „Zeit für dein Foto.“
        expect(find.byType(Shutter), findsNothing);
        expect(find.text('Die Kamera geht gerade nicht. Um 06:35 kannst du aufhören.'), findsOneWidget);

        await tester.tap(again);
        await tester.pumpAndSettle();
        expect(opened, 5);
        // von hier an gelten wieder drei eigene Versuche
        lens.lose();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(opened, 6);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      testWidgets('gleich nach dem Verlust klappt ein Foto auch ohne Vorschau', (tester) async {
        final stops = await showRing(tester);
        lens.lose();
        await tester.pump();
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
        await tester.pump(const Duration(seconds: 5));
        expect(opened, 1);
      });

      testWidgets('ist das Bild still schwarz geworden, holt „Kamera neu starten“ es zurück', (tester) async {
        final stops = await showRing(tester);
        lens.blind = true;
        await tester.pump(const Duration(seconds: 10));
        expect(opened, 1);
        await tester.tap(restart);
        await tester.pumpAndSettle();
        expect((opened, lens.blind), (2, false));
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      testWidgets('„Kamera neu starten“ ist in den ersten 3 Sekunden des Öffnens gesperrt', (tester) async {
        final gate = Completer<void>();
        final lenses = <FakeLens>[];
        VoidCallback? press() => tester.widget<TextButton>(restart).onPressed;
        await showRing(
          tester,
          make: () {
            lenses.add(
              FakeLens()
                ..gate = gate
                ..onOpen = () => opened++,
            );
            return lenses.last;
          },
        );
        for (var i = 1; i < 3; i++) {
          await tester.pump(const Duration(seconds: 2));
          expect(press(), isNull);
          await tester.pump(const Duration(seconds: 1));
          expect(press(), isNotNull);
          await tester.tap(restart);
          await tester.pumpAndSettle();
          expect(lenses, hasLength(i + 1));
        }
        gate.complete();
        await tester.pumpAndSettle();
        expect(press(), isNotNull);
        expect(shutter(tester), isNotNull);
      });

      testWidgets('hängt das Auslösen, geht der Neustart trotzdem und danach ein neues Foto', (tester) async {
        final lenses = <FakeLens>[];
        final stops = await showRing(
          tester,
          make: () {
            lenses.add(FakeLens()..hold = lenses.isEmpty ? Completer() : null);
            return lenses.last;
          },
        );
        await tester.tap(find.byType(Shutter));
        await tester.pump(const Duration(seconds: 10));
        expect(find.text('Moment …'), findsOneWidget);
        expect(shutter(tester), isNull);
        await tester.tap(restart);
        await tester.pumpAndSettle();
        expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      testWidgets('ohne Recht oder mit kaputter Kamera steht gleich „Noch mal versuchen“ da', (tester) async {
        for (final broken in [false, true]) {
          opened = 0;
          lens
            ..allowed = broken
            ..broken = broken;
          await showRing(tester);
          expect(again, findsOneWidget);
          lens
            ..allowed = true
            ..broken = false;
          await tester.tap(again);
          await tester.pumpAndSettle();
          expect(opened, 2);
          expect(again, findsNothing);
          expect(shutter(tester), isNotNull);
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('die Knöpfe lassen dem Bild seinen Platz, auch bei 200 %', (tester) async {
        phone(tester);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final scale in [1.0, 2.0]) {
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          lens.broken = false;
          await showRing(tester, escape: ValueNotifier(true));
          final screen = tester.getRect(find.byType(RingScreen));
          final knob = tester.getRect(find.byType(Shutter));
          final button = tester.getRect(restart);
          expect(button.top, greaterThanOrEqualTo(knob.top), reason: '$scale');
          expect(button.bottom, lessThanOrEqualTo(knob.bottom), reason: '$scale');
          expect(button.left - knob.right, greaterThanOrEqualTo(12), reason: '$scale');
          expect(button.right, lessThanOrEqualTo(screen.right - 20), reason: '$scale');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));

          lens
            ..broken = true
            ..lose();
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$scale');
          expect(again.hitTestable(), findsOneWidget, reason: '$scale');
          expect(tester.getRect(find.text('Geht heute nicht')).bottom, lessThan(screen.bottom), reason: '$scale');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('geht sie mitten im Foto nur zu, ist nichts schiefgegangen', (tester) async {
        final hold = Completer<void>();
        final lenses = <FakeLens>[];
        await showRing(
          tester,
          make: () {
            lenses.add(
              FakeLens()
                ..hold = lenses.isEmpty ? hold : null
                ..onOpen = () => opened++,
            );
            return lenses.last;
          },
        );
        await tester.tap(find.byType(Shutter));
        await tester.pump();
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        hold.completeError(StateError('Kamera zu'));
        await tester.pumpAndSettle();
        expect(find.text(sorry), findsNothing);
        expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
        expect(opened, 2);
      });

      testWidgets('mit Licht aufgenommen, dann zu: der Satz fragt nicht nach der Taschenlampe', (tester) async {
        final checked = vision.pending = Completer();
        await showRing(tester);
        await tester.tap(find.text('Taschenlampe'));
        await tester.pump();
        await tester.tap(find.byType(Shutter));
        await tester.pump();
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        checked.complete(const WakeCheck(pass: false, score: 0.3, dark: true));
        await tester.pumpAndSettle();
        expect(find.text('Passt noch nicht.'), findsOneWidget);
      });

      testWidgets('nach dem Limit nimmt die alte der neuen das Bild: sie geht noch einmal auf', (tester) async {
        final lenses = <FakeLens>[];
        await showRing(
          tester,
          make: () {
            lenses.add(
              FakeLens()
                ..gate = lenses.isEmpty ? Completer() : null
                ..onOpen = () => opened++,
            );
            return lenses.last;
          },
        );
        for (final state in const [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(opened, 2);
        final second = lenses.first.takes = lenses[1];
        lenses.first.gate!.complete();
        await tester.pump();
        expect(second.blind, isTrue);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(opened, 3);
        expect(lenses.last.blind, isFalse);
        await tester.pump(const Duration(minutes: 1));
        expect(opened, 3);
      });

      testWidgets('ein laufendes Foto bricht das Neuöffnen nicht ab, es wartet', (tester) async {
        final checked = vision.pending = Completer();
        await showRing(tester);
        lens.lose();
        await tester.pump();
        await tester.tap(find.byType(Shutter));
        await tester.pump(const Duration(seconds: 5));
        expect((opened, lens.closed), (1, 0));
        checked.complete(const WakeCheck(pass: false, score: 0.3, dark: false));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect((opened, lens.closed), (2, 1));
      });

      testWidgets('ein Fehler beim Öffnen: dreimal von selbst, „Geht heute nicht“ bleibt', (tester) async {
        lens.broken = true;
        final stops = await showRing(tester, escape: ValueNotifier(true));
        await tester.pump(const Duration(seconds: 1));
        lens.broken = false;
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(shutter(tester), isNotNull);

        lens
          ..broken = true
          ..lose();
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pumpAndSettle();
        expect(opened, 4);
        expect(find.text('Die Kamera geht gerade nicht.'), findsOneWidget);
        await tester.tap(find.text('Geht heute nicht'));
        await tester.pumpAndSettle();
        expect(stops, ['escape']);
      });

      testWidgets('ohne Recht versucht er es nicht von selbst, das zeigte nur wieder die Frage', (tester) async {
        lens.allowed = false;
        await showRing(tester);
        await tester.pump(const Duration(seconds: 10));
        expect(opened, 1);
      });

      testWidgets('ist das Klingeln vorbei, geht keine mehr auf', (tester) async {
        final ended = ValueNotifier(false);
        await showRing(tester, ended: ended);
        lens.lose();
        await tester.pump();
        ended.value = true;
        await tester.pump(const Duration(seconds: 10));
        expect(opened, 1);
      });

      testWidgets('Ein/Aus-Taste beim Start: die nächste wartet, höchstens 3 Sekunden', (tester) async {
        for (final stuck in [false, true]) {
          opened = 0;
          final gate = lens.gate = Completer();
          await showRing(tester);
          for (final state in const [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
          }
          lens.gate = null;
          await tester.pump(const Duration(seconds: 1));
          expect(opened, 1);
          stuck ? await tester.pump(const Duration(seconds: 3)) : gate.complete();
          await tester.pumpAndSettle();
          expect(opened, 2);
          expect(shutter(tester), isNotNull);
          if (stuck) {
            gate.complete();
            await tester.pump(const Duration(seconds: 2));
            await tester.pumpAndSettle();
            expect(opened, 3);
          }
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('Notabschaltung geht, während sie neu aufgeht', (tester) async {
        final stops = await showRing(tester);
        lens.jammed = true;
        lens.gate = Completer();
        await tester.tap(find.byType(Shutter));
        await tester.pump(const Duration(milliseconds: 300));
        final hold = await tester.startGesture(tester.getCenter(find.text('Notabschaltung halten · noch 2').first));
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 300));
        await hold.up();
        expect(stops, ['emergency']);
        lens.gate!.complete();
        await tester.pumpAndSettle();
        expect(find.text('Der Wecker ist aus.'), findsOneWidget);
      });
    });

    testWidgets('Ein/Aus-Taste: Kamera zu, Taschenlampe aus, danach wieder bereit', (tester) async {
      await showRing(tester);
      await tester.tap(find.text('Taschenlampe'));
      await tester.pumpAndSettle();
      expect(lens.torchOn, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      expect(lens.closed, 1);

      // verborgen zeichnet Flutter nicht, geprüft wird nach dem Zurückkommen
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.flashlight_on_outlined), findsOneWidget);
      expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNotNull);
    });

    testWidgets('vorbei ohne Foto: Kamera sofort zu, und keine geht mehr auf', (tester) async {
      var opened = 0;
      lens.onOpen = () => opened++;
      final ended = ValueNotifier(false);
      await showRing(tester, ended: ended);
      ended.value = true;
      // ohne ein weiteres Bild, der Scanner oder der nächste Wecker will sie gleich
      expect(lens.closed, 1);
      await tester.pumpAndSettle();
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(opened, 1);
    });

    testWidgets('vorbei durch das eigene Foto: der Schlusssatz bleibt stehen', (tester) async {
      final ended = ValueNotifier(false);
      vision.checks.add(const WakeCheck(pass: true, score: 0.9, dark: false));
      await showRing(tester, ended: ended, answer: (_) => ended.value = true);
      await tester.tap(find.byType(Shutter));
      await tester.pumpAndSettle();
      expect(find.text('Passt. Schönen Tag.'), findsOneWidget);
      expect(lens.closed, 1);
    });

    testWidgets('Notabschaltung löst erst nach 3 s Halten aus, Loslassen setzt zurück', (tester) async {
      final stops = await showRing(tester);
      final pill = tester.getCenter(find.text('Notabschaltung halten · noch 2').first);

      // nur angetippt: oben steht, was zu tun ist, und verschwindet wieder
      await tester.tapAt(pill);
      await tester.pumpAndSettle();
      expect(find.text('3 Sekunden halten.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('3 Sekunden halten.'), findsNothing);

      var hold = await tester.startGesture(pill);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2900));
      expect(stops, isEmpty);
      await hold.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // wieder von vorn: auch jetzt reichen 2,9 s nicht
      hold = await tester.startGesture(pill);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2900));
      expect(stops, isEmpty);
      await tester.pump(const Duration(milliseconds: 150));
      expect(stops, ['emergency']);
      await hold.up();
      await tester.pumpAndSettle();
      expect(find.text('Der Wecker ist aus.'), findsOneWidget);
    });

    Future<void> hold(WidgetTester tester) async {
      final pill = await tester.startGesture(tester.getCenter(find.textContaining('Notabschaltung halten').first));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3100));
      await pill.up();
      await tester.pumpAndSettle();
    }

    testWidgets('abgelehnte Notabschaltung: Satz, keine Pille, Kamera wieder an', (tester) async {
      final stops = await showRing(tester, answer: (_) => false);
      await hold(tester);
      expect(stops, ['emergency']);
      expect(find.text('Keine Notabschaltung mehr übrig.'), findsOneWidget);
      expect(find.textContaining('Notabschaltung halten'), findsNothing);
      expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNotNull);
      expect(lens.closed, 1);
    });

    testWidgets('Kanalfehler bei stop zählt wie abgelehnt', (tester) async {
      final escape = ValueNotifier(true);
      final stops = await showRing(
        tester,
        escape: escape,
        answer: (_) => throw PlatformException(code: 'weg'),
      );
      await tester.tap(find.text('Geht heute nicht'));
      await tester.pumpAndSettle();
      expect(stops, ['escape']);
      // einfach zurück, ohne eigenen Satz
      expect(find.text('Ist okay. Ruh dich aus.'), findsNothing);
      expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
      expect(find.text('Geht heute nicht'), findsOneWidget);
    });

    testWidgets('das Kontingent aus Kotlin steht am Knopf', (tester) async {
      await showRing(tester, left: 1);
      expect(find.text('Notabschaltung halten · noch 1'), findsWidgets);
    });

    testWidgets('Uhr springt zur vollen Minute um', (tester) async {
      var now = DateTime(2026, 12, 10, 6, 30, 50);
      await showRing(tester, now: () => now);
      expect(find.text('06:30'), findsOneWidget);
      now = DateTime(2026, 12, 10, 6, 31);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('06:31'), findsOneWidget);
    });

    testWidgets('beim Satzwechsel sagt TalkBack nur den neuen Satz', (tester) async {
      vision.checks.add(const WakeCheck(pass: false, score: 0.3, dark: false));
      await showRing(tester);
      await tester.tap(find.byType(Shutter));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // der alte Satz gleitet noch hinaus
      expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
      expect(tester.getSemantics(find.text('Passt noch nicht.')).label, isNot(contains('Guten Morgen')));
      await tester.pumpAndSettle();
    });

    testWidgets('quer: Kamera und Pillen höchstens 600 breit', (tester) async {
      tester.view.physicalSize = const Size(2340, 1080);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await showRing(tester, escape: ValueNotifier(true));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.widgetWithText(OutlinedButton, 'Geht heute nicht')).width, lessThanOrEqualTo(600));
    });

    testWidgets('das Kamerabild steht ganz zwischen Satz und Auslöser, ohne Scrollen', (tester) async {
      phone(tester);
      // Statusleiste und drei Tasten wie am Handy
      tester.view.padding = const FakeViewPadding(top: 90, bottom: 144);
      vision.checks.addAll([for (var i = 0; i < 3; i++) const WakeCheck(pass: false, score: 0.3, dark: false)]);
      await showRing(tester, escape: ValueNotifier(true));
      for (var i = 0; i < 3; i++) {
        final pic = tester.getRect(find.byKey(FakeLens.picture));
        expect(pic.width / pic.height, closeTo(3 / 4, 0.01));
        expect(pic.bottom, lessThanOrEqualTo(tester.getTopLeft(find.byType(Shutter)).dy));
        expect(pic.height, greaterThan(300));
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('bei 200 % bleibt das Kamerabild mindestens 280 hoch', (tester) async {
      phone(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await showRing(tester, escape: ValueNotifier(true));
      final pic = tester.getSize(find.byKey(FakeLens.picture));
      expect(pic.height, greaterThanOrEqualTo(280));
      expect(pic.height, lessThan(300));
    });

    group('Taschenlampe mit Wort', () {
      setUpAll(() => loadFonts(always: true));

      for (final (size, scale) in [
        (const Size(412, 892), 1.0),
        (const Size(320, 568), 1.0),
        (const Size(320, 568), 2.0),
      ]) {
        testWidgets('Auslöser mittig, einmal vorgelesen: ${size.width.round()} dp, Schrift $scale', (tester) async {
          phone(tester, size);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final semantics = tester.ensureSemantics();
          await showRing(tester, escape: ValueNotifier(true));
          expect(tester.takeException(), isNull);
          final torch = tester.getRect(find.widgetWithText(TextButton, 'Taschenlampe'));
          final shutter = tester.getRect(find.byType(Shutter));
          expect(shutter.center.dx, size.width / 2);
          expect(torch.right, lessThan(shutter.left));
          expect(torch.height, lessThanOrEqualTo(shutter.height));
          await takePicture(tester, 'klingeln_lampe_${size.width.round()}_$scale');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));

          SemanticsData heard() => tester.semantics
              .simulatedAccessibilityTraversal()
              .map((n) => n.getSemanticsData())
              .singleWhere((d) => '${d.label}${d.tooltip}'.contains('Taschenlampe'));
          expect((heard().label, heard().tooltip), ('Taschenlampe', ''));
          expect(heard().flagsCollection.isToggled, Tristate.isFalse);
          await tester.tap(find.text('Taschenlampe'));
          await tester.pumpAndSettle();
          expect(heard().flagsCollection.isToggled, Tristate.isTrue);
          await takePicture(tester, 'klingeln_lampe_an_${size.width.round()}_$scale');
          semantics.dispose();
        });
      }
    });

    testWidgets('mit Taschenlampe an fragt der Satz nicht mehr nach ihr', (tester) async {
      vision.checks.addAll([for (var i = 0; i < 3; i++) const WakeCheck(pass: false, score: 0.3, dark: true)]);
      await showRing(tester);
      await tester.tap(find.text('Taschenlampe'));
      await tester.pumpAndSettle();
      for (final line in [
        'Passt noch nicht.',
        'Passt noch nicht.',
        'Passt noch nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.',
      ]) {
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(find.text(line), findsOneWidget);
      }
    });

    group('der Gegenstand steht immer genau einmal da', () {
      final until = DateTime(2026, 12, 10, 6, 35).millisecondsSinceEpoch;
      const name = 'Gesucht: Kaffeemaschine';

      void there(String line) {
        expect(find.text(line), findsOneWidget);
        expect(find.text(name), findsOneWidget);
        expect(find.textContaining('Kaffeemaschine'), findsOneWidget);
      }

      testWidgets('Klingeln, drei Fehlversuche, Pause, kurz vor dem Notausgang', (tester) async {
        vision.checks.addAll([for (var i = 0; i < 3; i++) WakeCheck(pass: false, score: 0.3, dark: i == 0)]);
        final quiet = ValueNotifier<int?>(null);
        final escape = ValueNotifier(false);
        await showRing(tester, quiet: quiet, escape: escape);
        there('Guten Morgen. Zeit für dein Foto.');
        expect(tester.getSemantics(find.text(name)), isSemantics(isLiveRegion: true, label: name));
        for (final line in [
          'Passt noch nicht. Taschenlampe an?',
          'Passt noch nicht.',
          'Passt noch nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.',
        ]) {
          await tester.tap(find.byType(Shutter));
          await tester.pumpAndSettle();
          there(line);
        }
        quiet.value = until;
        await tester.pumpAndSettle();
        there('Ruhe bis 06:35. Ein Foto beendet die Reihe.');
        escape.value = true;
        await tester.pumpAndSettle();
        there('Ruhe bis 06:35. Ein Foto beendet die Reihe.');
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(find.text('Passt. Schönen Tag.'), findsOneWidget);
        expect(find.text(name), findsNothing);
      });

      testWidgets('langer Name bei 200 % Schrift: ganz da, Auslöser und Pillen sichtbar', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final long = (
          name: 'Kaffeevollautomat auf der Arbeitsplatte',
          refs: coffee.refs,
          threshold: coffee.threshold,
          photos: const <File>[],
        );
        await showRing(tester, target: long, escape: ValueNotifier(true));
        expect(tester.takeException(), isNull);
        final screen = tester.getRect(find.byType(RingScreen));
        expect(find.text('Gesucht: Kaffeevollautomat auf der Arbeitsplatte'), findsOneWidget);
        expect(screen.contains(tester.getRect(find.byType(Shutter)).bottomCenter), isTrue);
        expect(tester.getRect(find.text('Geht heute nicht')).bottom, lessThan(screen.bottom));
      });

      testWidgets('Foto klemmt, Kamera kaputt', (tester) async {
        lens.jammed = true;
        await showRing(tester);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        there('Das Foto hat nicht geklappt. Versuch es noch mal.');
        await tester.pumpWidget(const SizedBox());
        lens.broken = true;
        await showRing(tester);
        there('Die Kamera geht gerade nicht. Um 06:35 kannst du aufhören.');
      });
    });

    group('eigenes Foto', () {
      Finder label() => find.bySemanticsLabel('Dein Foto: Kaffeemaschine');
      final until = DateTime(2026, 12, 10, 6, 35).millisecondsSinceEpoch;

      File put(String name, List<int> bytes) => File('${dir.path}/$name.jpg')..writeAsBytesSync(bytes);
      File machine(String name) => put(name, File('../crates/vision/tests/img/maschine_1.jpg').readAsBytesSync());
      RingTarget sought(List<File> photos, {String name = 'Kaffeemaschine'}) =>
          (name: name, refs: coffee.refs, threshold: coffee.threshold, photos: photos);

      // so viele sind wirklich gezeichnet
      int painted(WidgetTester tester) => tester
          .widgetList<RawImage>(find.descendant(of: find.byType(RingScreen), matching: find.byType(RawImage)))
          .where((i) => i.image != null)
          .length;

      Future<void> loaded(WidgetTester tester) async {
        for (var i = 0; i < 50 && painted(tester) == 0; i++) {
          await settle(tester);
        }
        expect(painted(tester), 1);
      }

      testWidgets('steht neben der Uhr, bleibt beim Fehlversuch und in der Pause, geht mit dem Gegenstand', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        vision.checks.add(const WakeCheck(pass: false, score: 0.3, dark: false));
        final quiet = ValueNotifier<int?>(null);
        await showRing(tester, target: sought([machine('a')]), quiet: quiet);
        await loaded(tester);
        expect(tester.getSemantics(label()), isSemantics(isImage: true, label: 'Dein Foto: Kaffeemaschine'));
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(painted(tester), 1);
        quiet.value = until;
        await tester.pumpAndSettle();
        expect(painted(tester), 1);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(find.text('Passt. Schönen Tag.'), findsOneWidget);
        expect(painted(tester), 0);
        semantics.dispose();
      });

      testWidgets('das erste Bild wartet nicht auf das Foto', (tester) async {
        await showRing(tester, target: sought([machine('a')]));
        expect(painted(tester), 0);
        expect(find.text('Gesucht: Kaffeemaschine'), findsOneWidget);
        expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNotNull);
      });

      testWidgets('fehlt oder bricht eins, kommt das nächste, geht keins, ist es wie ohne', (tester) async {
        final gone = File('${dir.path}/weg.jpg');
        final broken = put('kaputt', [1, 2, 3]);
        final empty = put('leer', const []);
        await showRing(tester, target: sought([gone, broken, machine('a')]));
        await loaded(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        final stops = await showRing(tester, target: sought([gone, broken, empty]));
        for (var i = 0; i < 50 && find.byType(RawImage).evaluate().isNotEmpty; i++) {
          await settle(tester);
        }
        expect(find.byType(RawImage), findsNothing);
        expect(tester.takeException(), isNull);
        expect(painted(tester), 0);
        expect(label(), findsNothing);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      for (final (size, scale) in [
        (const Size(360, 780), 1.0),
        (const Size(360, 780), 2.0),
        (const Size(320, 568), 1.0),
        (const Size(320, 568), 2.0),
      ]) {
        testWidgets('Kamera und Knöpfe stehen genau wie ohne Foto: ${size.width.round()} dp, Schrift $scale', (
          tester,
        ) async {
          phone(tester, size);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final files = [machine('a')];
          for (final pause in [null, until]) {
            final seen = <List<Rect>>[];
            for (final photos in [const <File>[], files]) {
              await tester.pumpWidget(const SizedBox());
              await showRing(
                tester,
                target: sought(photos, name: 'Kaffeevollautomat auf der Arbeitsplatte'),
                quiet: ValueNotifier(pause),
                escape: ValueNotifier(true),
              );
              if (photos.isNotEmpty) await loaded(tester);
              expect(tester.takeException(), isNull);
              expect(painted(tester), photos.length);
              seen.add([
                tester.getRect(find.byKey(FakeLens.picture)),
                tester.getRect(find.byType(Shutter)),
                tester.getRect(find.textContaining('Gesucht')),
              ]);
            }
            expect(seen.last, seen.first);
            final photo = tester.getRect(find.byType(RawImage));
            expect(photo.size, const Size.square(64));
            expect(photo.right, size.width - 20);
            expect(photo.overlaps(tester.getRect(find.text('06:30'))), isFalse);
            expect(photo.overlaps(seen.last[2]), isFalse);
          }
        });
      }

      for (final (kind, size, scale, pause) in [
        ('normal', const Size(360, 780), 1.0, null),
        ('200', const Size(360, 780), 2.0, null),
        ('klein_pause', const Size(320, 568), 1.0, until),
      ]) {
        testWidgets('Kontrast und Tippflächen: $kind', (tester) async {
          final semantics = tester.ensureSemantics();
          await loadFonts();
          phone(tester, size);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await showRing(tester, target: sought([machine('a')]), quiet: ValueNotifier(pause));
          await loaded(tester);
          await takePicture(tester, 'klingeln_foto_$kind');
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          semantics.dispose();
        });
      }
    });

    testWidgets('„Guten Morgen“ nur von 04:00 bis 10:59', (tester) async {
      for (final (hour, minute, morning) in [(3, 59, false), (4, 0, true), (10, 59, true), (16, 52, false)]) {
        await tester.pumpWidget(const SizedBox());
        await showRing(tester, now: () => DateTime(2026, 12, 10, hour, minute));
        expect(
          find.text(morning ? 'Guten Morgen. Zeit für dein Foto.' : 'Zeit für dein Foto.'),
          findsOneWidget,
          reason: '$hour:$minute',
        );
      }
    });

    group('Pause der Reihe', () {
      final until = DateTime(2026, 12, 10, 6, 35).millisecondsSinceEpoch;
      const quietLine = 'Ruhe bis 06:35. Ein Foto beendet die Reihe.';
      final leise = find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == 'Gerade leise');

      testWidgets('Ton, Pause, wieder Ton, dann beendet das Foto die Reihe', (tester) async {
        final quiet = ValueNotifier<int?>(null);
        final stops = await showRing(tester, quiet: quiet);
        expect(leise, findsNothing);
        quiet.value = until;
        await tester.pumpAndSettle();
        expect(find.text(quietLine), findsOneWidget);
        expect(leise, findsOneWidget);
        expect(find.textContaining('Notabschaltung'), findsWidgets);
        quiet.value = null;
        await tester.pumpAndSettle();
        expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);
        expect(leise, findsNothing);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
        expect(lens.closed, 1);
      });

      testWidgets('ein Foto in der Pause beendet die Reihe', (tester) async {
        final stops = await showRing(tester, quiet: ValueNotifier(until));
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
        expect(find.text('Passt. Schönen Tag.'), findsOneWidget);
        expect(leise, findsNothing);
      });

      testWidgets('„Geht heute nicht“ geht auch in der Pause', (tester) async {
        final escape = ValueNotifier(false);
        final stops = await showRing(tester, quiet: ValueNotifier(until), escape: escape);
        escape.value = true;
        await tester.pumpAndSettle();
        await tester.tap(find.text('Geht heute nicht'));
        await tester.pumpAndSettle();
        expect(stops, ['escape']);
      });

      testWidgets('Wechsel während eines Fotos: es läuft weiter, die Kamera bleibt offen', (tester) async {
        final checked = Completer<WakeCheck>();
        vision.pending = checked;
        var opened = 0;
        lens.onOpen = () => opened++;
        final quiet = ValueNotifier<int?>(null);
        final stops = await showRing(tester, quiet: quiet);
        await tester.tap(find.byType(Shutter));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Moment …'), findsOneWidget);
        for (final phase in [until, null, until]) {
          quiet.value = phase;
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('Moment …'), findsOneWidget);
        }
        expect((opened, lens.closed, lens.shots), (1, 0, 1));
        checked.complete(const WakeCheck(pass: true, score: 0.9, dark: false));
        await tester.pumpAndSettle();
        expect(stops, ['photo']);
      });

      testWidgets('nach einem Fehlversuch sagt der Wechsel wieder, was gerade ist', (tester) async {
        vision.checks.addAll(const [
          WakeCheck(pass: false, score: 0.3, dark: false),
          WakeCheck(pass: false, score: 0.3, dark: false),
          WakeCheck(pass: false, score: 0.3, dark: false),
        ]);
        final quiet = ValueNotifier<int?>(null);
        await showRing(tester, quiet: quiet);
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.byType(Shutter));
          await tester.pumpAndSettle();
        }
        expect(find.text('Passt noch nicht.'), findsOneWidget);
        quiet.value = until;
        await tester.pumpAndSettle();
        expect(find.text(quietLine), findsOneWidget);
        // der dritte in Folge bleibt der dritte, das Symbol sagt weiter, dass Ruhe ist
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(find.text('Passt noch nicht. Halte es in die Mitte, so nah wie auf deinen Fotos.'), findsOneWidget);
        expect(leise, findsOneWidget);
      });

      testWidgets('der Wechsel löscht auch „Das Foto hat nicht geklappt“ und die abgelehnte Notabschaltung', (
        tester,
      ) async {
        lens.jammed = true;
        final quiet = ValueNotifier<int?>(until);
        await showRing(tester, quiet: quiet, answer: (_) => false);
        await tester.tap(find.byType(Shutter));
        await tester.pumpAndSettle();
        expect(find.text('Das Foto hat nicht geklappt. Versuch es noch mal.'), findsOneWidget);
        quiet.value = null;
        await tester.pumpAndSettle();
        expect(find.text('Guten Morgen. Zeit für dein Foto.'), findsOneWidget);

        final hold = await tester.startGesture(tester.getCenter(find.text('Notabschaltung halten · noch 2').first));
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await hold.up();
        expect(find.text('Keine Notabschaltung mehr übrig.'), findsOneWidget);
        quiet.value = until;
        await tester.pumpAndSettle();
        expect(find.text(quietLine), findsOneWidget);
      });

      testWidgets('kaputte Kamera wird beim Wechsel neu versucht, eine laufende nicht', (tester) async {
        var opened = 0;
        lens
          ..broken = true
          ..onOpen = () => opened++;
        final quiet = ValueNotifier<int?>(null);
        await showRing(tester, quiet: quiet);
        expect(find.text('Die Kamera geht gerade nicht. Um 06:35 kannst du aufhören.'), findsOneWidget);
        lens.broken = false;
        quiet.value = until;
        await tester.pumpAndSettle();
        expect(find.text(quietLine), findsOneWidget);
        expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNotNull);
        expect((opened, lens.closed), (2, 1));
        quiet.value = null;
        await tester.pumpAndSettle();
        expect((opened, lens.closed), (2, 1));
      });

      testWidgets('ohne Foto-Weg verspricht die Pause keins', (tester) async {
        await showRing(tester, noTarget: true, quiet: ValueNotifier(until));
        expect(find.text('Ruhe bis 06:35. Heute klappt das Foto nicht. Um 06:35 kannst du aufhören.'), findsOneWidget);
        lens.broken = true;
        await tester.pumpWidget(const SizedBox());
        await showRing(tester, quiet: ValueNotifier(until), escape: ValueNotifier(true));
        expect(find.text('Ruhe bis 06:35. Die Kamera geht gerade nicht.'), findsOneWidget);
      });

      testWidgets('200 % Schrift ohne Überlauf, Auslöser und Pillen sichtbar', (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await showRing(tester, quiet: ValueNotifier(until), escape: ValueNotifier(true));
        expect(tester.takeException(), isNull);
        final screen = tester.getRect(find.byType(RingScreen));
        expect(screen.contains(tester.getRect(find.byType(Shutter)).bottomCenter), isTrue);
        expect(tester.getRect(find.text('Geht heute nicht')).bottom, lessThan(screen.bottom));
      });
    });

    testWidgets('ohne Kontingent keine Halte-Pille', (tester) async {
      await showRing(tester, left: 0);
      expect(find.textContaining('Notabschaltung'), findsNothing);
    });

    testWidgets('200 % Schrift: Uhrzeit bleibt, Auslöser und Pillen sichtbar', (tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.77;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await showRing(
        tester,
        target: (
          name: 'Kaffeemaschine in der Küche hinten links',
          refs: coffee.refs,
          threshold: 0.7,
          photos: const <File>[],
        ),
        escape: ValueNotifier(true),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text('06:30')).height, 64);
      final screen = tester.getRect(find.byType(RingScreen));

      expect(screen.contains(tester.getRect(find.byType(Shutter)).bottomCenter), isTrue);
      expect(tester.getRect(find.text('Geht heute nicht')).bottom, lessThan(screen.bottom));
      // zweizeilig ohne hängenden Punkt
      expect(find.text('Notabschaltung halten\nnoch 2'), findsWidgets);
    });
  });
}
