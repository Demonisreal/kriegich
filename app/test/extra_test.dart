import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/data/zone.dart';
import 'package:schritt/features/trips/trips_screen.dart';
import 'package:schritt/features/wake/alarm_editor_screen.dart';
import 'package:schritt/features/wake/extra.dart';
import 'package:schritt/features/wake/labels.dart' show OwnRing, behindLine, clashLines, ownRing;
import 'package:schritt/features/wake/target_screen.dart';
import 'package:schritt/features/wake/tones_screen.dart';
import 'package:schritt/features/wake/wake_screen.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/wake/wake.dart';

import 'fakes.dart';
import 'pictures.dart';

// zwischen Nachsehen und Löschen ändert Mika den Wecker
class _SlowWaker extends FakeWaker {
  _SlowWaker(this.meanwhile);

  final Future<Object?> Function() meanwhile;

  @override
  Future<List<Locked>> locked() async {
    if (armed.isNotEmpty) await meanwhile();
    return super.locked();
  }
}

void main() {
  late AppDb db;
  late FakeWaker waker;
  late FakeVision vision;
  late Directory dir;
  late Replanner replanner;
  late DateTime now;

  // Mittwoch; mit 25 min Weg, 45 min Fertigmachen, 20 min Frühstück und 10 min Puffer heißt das 08:20 aufstehen
  final ten = DateTime(2026, 12, 23, 10);
  final up = DateTime(2026, 12, 23, 8, 20);

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    now = DateTime(2026, 12, 22, 20);
    dir = await Directory.systemTemp.createTemp('schritt_extra');
    db = await bareDb(dir: dir);
    final zone = ten.timeZoneOffset == Duration.zero ? 'UTC' : 'Europe/Berlin';
    await db.savePrefs(SettingsCompanion(tripsOn: const Value(true), wakeOn: const Value(true), timeZone: Value(zone)));
    waker = FakeWaker();
    vision = FakeVision();
    replanner = Replanner(db, FakeNotifier(), FakeCalendars(), waker: waker, vision: vision, dir: dir, now: () => now);
  });
  tearDown(() async {
    wakeFailed.value = false;
    replanner.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<T> run<T>(WidgetTester tester, Future<T> Function() change) async => (await tester.runAsync(change)) as T;

  Future<String> target([String name = 'Kaffeemaschine']) => db.saveTarget(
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
  );

  Future<String> alarm(
    String targetId,
    int at, {
    int days = 127,
    int count = 1,
    bool on = true,
    bool shuffle = false,
  }) => db.saveAlarm(
    AlarmsCompanion(
      timeMin: Value(at),
      weekdays: Value(days),
      targetId: Value(targetId),
      count: Value(count),
      escapeMin: const Value(9),
      on: Value(on),
      shuffle: Value(shuffle),
    ),
  );

  Future<Trip> dentist({DateTime? at, String title = 'Zahnarztpraxis'}) async {
    await db.saveTrip(
      TripsCompanion(
        title: Value(title),
        at: Value(at ?? ten),
        appointmentId: const Value(null),
        wayMin: const Value(25),
        readyMin: const Value(45),
        breakfastMin: const Value(20),
        bufferMin: const Value(10),
        items: Value(packJson(const [])),
      ),
    );
    return (await db.lastTrips()).first;
  }

  Future<void> move(Trip trip, DateTime at) =>
      (db.update(db.trips)..where((t) => t.id.equals(trip.id))).write(TripsCompanion(at: Value(at)));

  // so, wie der Knopf ihn anlegt
  Future<String> extra(String targetId, Trip trip, {String day = '2026-12-23', int at = 8 * 60 + 20, int days = 4}) =>
      db.saveAlarm(
        AlarmsCompanion(
          timeMin: Value(at),
          weekdays: Value(days),
          targetId: Value(targetId),
          onlyDay: Value(day),
          tripId: Value(trip.id),
          tripStart: Value(up),
        ),
      );

  // DB, Rust und Dateien laufen echt asynchron, dazwischen muss der Test Frames zeichnen
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    Brightness look = Brightness.light,
    double scale = 1,
    double height = 2400,
  }) async {
    tester.view
      ..physicalSize = Size(360, height)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scale == 1 ? null : AndroidScaler(scale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await settle(tester);
  }

  Widget tripsPage() => TripsScreen(
    db: db,
    calendars: FakeCalendars(),
    notifier: FakeNotifier(),
    waker: waker,
    vision: vision,
    arm: replanner.arm,
    lens: FakeLens.new,
    onWake: () {},
    now: () => now,
  );

  Widget wakePage() => WakeScreen(
    db: db,
    notifier: FakeNotifier(),
    waker: waker,
    vision: vision,
    arm: replanner.arm,
    lens: FakeLens.new,
    now: () => now,
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> undo(WidgetTester tester) => tap(tester, find.text('Rückgängig'));
  Future<List<AlarmRow>> extras(WidgetTester tester) => run(tester, () async {
    return [
      for (final a in await db.liveAlarms())
        if (a.onlyDay != null) a,
    ];
  });
  List<(String, int)> armedAt() => [for (final s in waker.armed.last) (s.alarmId, s.atMs)];
  Locked lock(String id, DateTime at) => (
    alarmId: id,
    targetId: 't',
    atMs: at.millisecondsSinceEpoch,
    lastMs: at.millisecondsSinceEpoch,
    nextMs: at.millisecondsSinceEpoch,
  );

  final button = find.text('Wecker für 08:20 stellen');
  const tight = 'Dafür ist es zu knapp.';

  group('Karte', () {
    testWidgets('ein Tipp stellt ihn für genau diesen Tag, der übliche bleibt', (tester) async {
      final (things, usual) = await run(tester, () async {
        final (coffee, brush) = (await target(), await target('Zahnbürste'));
        final usual = await alarm(coffee, 9 * 60 + 30, count: 4);
        await alarm(brush, 5 * 60, days: 8);
        await dentist();
        return ((coffee, brush), usual);
      });
      final before = await run(tester, () => (db.select(db.alarms)..where((a) => a.id.equals(usual))).getSingle());
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Klingelt morgen um 08:20, in 12 Stunden 20 Minuten.'), findsOneWidget);
      final own = (await extras(tester)).single;
      expect(
        (
          own.timeMin,
          own.weekdays,
          own.onlyDay,
          own.count,
          own.gapMin,
          own.on,
          own.escapeMin,
          own.targetId,
          own.shuffle,
        ),
        (500, 4, '2026-12-23', 1, 5, true, 9, things.$1, false),
      );
      expect(own.tripStart!.isAtSameMomentAs(up), isTrue);
      expect(armedAt().where((s) => s.$1 == own.id), [(own.id, up.millisecondsSinceEpoch)]);
      expect(await run(tester, () => (db.select(db.alarms)..where((a) => a.id.equals(usual))).getSingle()), before);
      expect(button, findsNothing);
      expect(find.text('Dein Wecker klingelt um 08:20. Passt.'), findsOneWidget);

      await undo(tester);
      expect(await extras(tester), isEmpty);
      expect(armedAt().map((s) => s.$1), isNot(contains(own.id)));
      expect(button, findsOneWidget);
    });

    testWidgets('kein Knopf, wenn der übliche früh genug klingelt', (tester) async {
      await run(tester, () async {
        await alarm(await target(), 8 * 60);
        await dentist();
      });
      await show(tester, tripsPage());
      expect(button, findsNothing);
      expect(find.text('Dein Wecker klingelt um 08:00. Passt.'), findsOneWidget);
    });

    testWidgets('mit Überschneidung steht vorher da, was gilt, und Abbrechen speichert nichts', (tester) async {
      await run(tester, () async {
        await alarm(await target(), 8 * 60 + 45);
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(
        find.text('Klingelt es dann noch, übernimmt der Wecker um 08:45. Dann zählt nur sein Gegenstand.'),
        findsOneWidget,
      );
      await tap(tester, find.text('Abbrechen'));
      expect(await extras(tester), isEmpty);
      await tap(tester, button);
      await tap(tester, find.text('Stellen'));
      expect(await extras(tester), hasLength(1));
      expect(
        waker.armed.last.where((s) => s.atMs == DateTime(2026, 12, 23, 8, 45).millisecondsSinceEpoch),
        hasLength(1),
      );
      expect(waker.extras, {(await extras(tester)).single.id});
    });

    testWidgets('eine übliche Reihe übernimmt auch, und ihr Editor sagt es andersherum', (tester) async {
      final usual = await run(tester, () async {
        final coffee = await target();
        final usual = await alarm(coffee, 8 * 60 + 45, count: 4);
        await extra(coffee, await dentist());
        return (await db.liveAlarms()).firstWhere((a) => a.id == usual);
      });
      final all = await run(tester, db.liveAlarms);
      final own = all.firstWhere((a) => a.onlyDay != null);
      expect(clashLines(wakeAlarm(own), all), [
        'Klingelt es dann noch, übernimmt die Reihe um 08:45. Dann zählt nur ihr Gegenstand.',
      ]);
      expect(clashLines(wakeAlarm(usual), all), [
        'Klingelt der Extra-Wecker um 08:20 dann noch, übernimmt diese Reihe. Dann zählt nur ihr Gegenstand.',
      ]);
      expect(clashLines(wakeAlarm(own.copyWith(timeMin: 8 * 60 + 45, count: 5)), all), [
        'Um 08:45 gibt es schon einen Wecker. Dann zählt nur sein Gegenstand.',
      ]);
      List<AlarmRow> beside(int timeMin) => [own.copyWith(timeMin: timeMin), usual];
      expect(clashLines(wakeAlarm(usual), beside(8 * 60 + 45)), [
        'Um 08:45 gibt es schon einen Extra-Wecker. Dann zählt nur der Gegenstand dieser Reihe.',
      ]);
      expect(clashLines(wakeAlarm(usual), beside(9 * 60)), [
        'Der Extra-Wecker um 09:00 wartet, solange diese Reihe noch klingelt. Ein Foto beendet dann beide.',
      ]);
      expect(clashLines(wakeAlarm(own.copyWith(timeMin: 9 * 60)), all), [
        'Dieser Wecker wartet, solange der Wecker um 08:45 noch klingelt. Ein Foto beendet dann beide.',
      ]);
    });

    testWidgets('ein gesperrter Extra-Wecker hält den üblichen auch in der Anzeige nicht auf', (tester) async {
      now = up.subtract(const Duration(minutes: 5));
      final (own, usual) = await run(tester, () async {
        final coffee = await target();
        final own = await extra(coffee, await dentist());
        final usual = await alarm(coffee, 8 * 60 + 45);
        return (own, (await db.liveAlarms()).firstWhere((a) => a.id == usual));
      });
      waker.frozen.add(lock(own, up));
      final zone = (await run(tester, db.prefs)).timeZone;
      Future<OwnRing?> ring(Set<String> extras) =>
          run(tester, () => ownRing(waker, wakeAlarm(usual), zone, now, extras: extras));
      expect((await ring({own}))!.behind, isEmpty);
      expect((await ring(const {}))!.behind, hasLength(1));
      await show(tester, wakePage());
      await tap(tester, find.byType(Switch).at(1));
      await tap(tester, find.byType(Switch).at(1));
      expect(find.textContaining('klingelt nur, wenn'), findsNothing);
    });

    testWidgets('klingelt der übliche schon, wartet der Extra-Wecker auf dessen Pausen', (tester) async {
      now = up.subtract(const Duration(minutes: 5));
      final own = await run(tester, () async {
        final id = await extra(await target(), await dentist());
        return (await db.liveAlarms()).firstWhere((a) => a.id == id);
      });
      waker.frozen.add(lock('reihe', up.subtract(const Duration(minutes: 10))));
      final zone = (await run(tester, db.prefs)).timeZone;
      final ring = (await run(tester, () => ownRing(waker, wakeAlarm(own), zone, now)))!;
      const waits = 'Dieser Wecker wartet, solange der Wecker um 08:10 noch klingelt. Ein Foto beendet dann beide.';
      expect(behindLine(ring, own), waits);
      expect(
        behindLine(ring, own, extras: {'reihe'}),
        'Dieser Wecker klingelt nur, wenn der Wecker um 08:10 dann schon vorbei ist.',
      );
    });

    testWidgets('in derselben Minute gehen beide an Kotlin, auch wenn ein üblicher ausgemacht ist', (tester) async {
      now = up.subtract(const Duration(hours: 2));
      final (own, usual, second) = await run(tester, () async {
        final coffee = await target();
        final own = await extra(coffee, await dentist());
        final usual = await alarm(coffee, 8 * 60 + 20, count: 4);
        final second = await alarm(coffee, 8 * 60 + 20, count: 2);
        await replanner.arm();
        return (own, usual, second);
      });
      List<String> atUp() => [
        for (final (id, ms) in armedAt())
          if (ms == up.millisecondsSinceEpoch) id,
      ];
      expect(atUp(), [usual, own]);
      waker.gone.add((alarmId: usual, atMs: up.millisecondsSinceEpoch));
      await run(tester, replanner.arm);
      expect(atUp(), containsAll([own, second]));
    });

    testWidgets('jeder Knopf nennt beim Vorlesen seinen Weg', (tester) async {
      await run(tester, () async {
        await target();
        await dentist();
        await dentist(title: 'Amt');
      });
      final semantics = tester.ensureSemantics();
      await show(tester, tripsPage());
      for (final title in ['Zahnarztpraxis', 'Amt']) {
        expect(find.bySemanticsLabel('Wecker für 08:20 stellen: $title'), findsOneWidget);
      }
      semantics.dispose();
    });

    for (final lead in [59, 60, 65, 66]) {
      testWidgets('$lead Minuten vorher geht es noch', (tester) async {
        final usual = await run(tester, () async {
          final usual = await alarm(await target(), 8 * 60 + 45);
          await dentist();
          return usual;
        });
        now = up.subtract(Duration(minutes: lead));
        if (lead <= 35) waker.frozen.add(lock(usual, DateTime(2026, 12, 23, 8, 45)));
        await show(tester, tripsPage());
        await tap(tester, button);
        await tap(tester, find.text('Stellen'));
        final own = (await extras(tester)).single;
        expect(armedAt().take(2), [
          (own.id, up.millisecondsSinceEpoch),
          (usual, DateTime(2026, 12, 23, 8, 45).millisecondsSinceEpoch),
        ]);
        expect(find.textContaining('Klingelt heute um 08:20, in '), findsOneWidget);
      });
    }

    testWidgets('knapp gestellt sagt sie, dass der gesperrte übliche übernimmt', (tester) async {
      now = up.subtract(const Duration(minutes: 20));
      await run(tester, () async {
        waker.frozen.add(lock(await alarm(await target(), 8 * 60 + 45), DateTime(2026, 12, 23, 8, 45)));
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.textContaining('Diesmal übernimmt der Wecker um 08:45, sobald er dran ist.'), findsOneWidget);
      expect(find.textContaining('klingelt nur, wenn dieser'), findsNothing);
      await tap(tester, find.text('Stellen'));
      final own = (await extras(tester)).single;
      expect(armedAt().first, (own.id, up.millisecondsSinceEpoch));
    });

    testWidgets('eine Minute vorher steht nur der Satz da', (tester) async {
      now = up.subtract(const Duration(minutes: 1));
      await run(tester, () async {
        await target();
        await dentist();
      });
      await show(tester, tripsPage());
      expect(button, findsNothing);
      expect(find.text(tight), findsOneWidget);
    });

    testWidgets('während der Frage zu knapp geworden: nichts gespeichert, klar gesagt', (tester) async {
      now = up.subtract(const Duration(minutes: 3));
      await run(tester, () async {
        await alarm(await target(), 8 * 60 + 45);
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      now = up.subtract(const Duration(minutes: 1));
      await tap(tester, find.text('Stellen'));
      expect(find.text(tight), findsWidgets);
      expect(await extras(tester), isEmpty);
    });

    testWidgets('lässt er sich nicht stellen, sagt sie es und verspricht nichts', (tester) async {
      waker.armFails = true;
      await run(tester, () async {
        await target();
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.textContaining('Der Wecker ließ sich nicht stellen.'), findsOneWidget);
      expect(find.textContaining('Klingelt '), findsNothing);
      expect(find.textContaining('Passt.'), findsNothing);
      expect(find.textContaining('ist gerade unklar'), findsOneWidget);
    });

    testWidgets('lässt sich nicht nachsehen, kommt keine Bestätigung', (tester) async {
      await run(tester, () async {
        await target();
        await dentist();
      });
      await show(tester, tripsPage());
      waker.lockedFails = true;
      await tap(tester, button);
      expect(find.textContaining('Der Wecker ließ sich nicht stellen.'), findsOneWidget);
      expect(find.textContaining('Klingelt '), findsNothing);
    });

    testWidgets('kein Termin nach dem Stellen: wieder weg und zu knapp', (tester) async {
      await run(tester, () async {
        await target();
        await dentist();
      });
      await show(
        tester,
        TripsScreen(
          db: db,
          calendars: FakeCalendars(),
          notifier: FakeNotifier(),
          waker: waker,
          vision: vision,
          arm: () async {
            now = up;
            return replanner.arm();
          },
          onWake: () {},
          now: () => now,
        ),
      );
      await tap(tester, button);
      expect(find.text(tight), findsWidgets);
      expect(await extras(tester), isEmpty);
    });

    testWidgets('Speichern scheitert: nichts gestellt', (tester) async {
      await run(tester, () async {
        await target();
        await dentist();
        await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON alarms BEGIN SELECT RAISE(ABORT, 'voll'); END");
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.text(notSaved), findsOneWidget);
      expect(waker.armed, isEmpty);
    });

    testWidgets('Hauptschalter aus: ohne Zustimmung bleibt alles, mit Zustimmung klingeln auch die anderen', (
      tester,
    ) async {
      await run(tester, () async {
        final coffee = await target();
        await alarm(coffee, 8 * 60 + 45);
        await alarm(coffee, 6 * 60 + 30, days: 64);
        await alarm(coffee, 7 * 60, on: false);
        await db.setWakeOn(false);
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      const line = 'Deine Wecker sind aus. Schaltest du sie ein, klingeln auch: 06:30, 08:45.';
      expect(find.text(line), findsOneWidget);
      await tap(tester, find.text('Abbrechen'));
      expect(await extras(tester), isEmpty);
      expect((await run(tester, db.prefs)).wakeOn, isFalse);
      await tap(tester, button);
      await tap(tester, find.text('Einschalten'));
      expect((await run(tester, db.prefs)).wakeOn, isTrue);
      expect(armedAt().map((s) => s.$1), contains((await extras(tester)).single.id));
      await undo(tester);
      expect((await run(tester, db.prefs)).wakeOn, isFalse);
      expect(waker.armed.last, isEmpty);
    });

    testWidgets('Hauptschalter aus: ein anderer Extra-Wecker steht mit seinem Tag da, ein vergangener gar nicht', (
      tester,
    ) async {
      await run(tester, () async {
        final coffee = await target();
        await alarm(coffee, 6 * 60 + 30);
        await extra(
          coffee,
          await dentist(title: 'Amt'),
          day: '2026-12-24',
          at: 7 * 60,
          days: 8,
        );
        await extra(
          coffee,
          await dentist(title: 'Bank'),
          day: '2026-12-22',
          at: 9 * 60,
          days: 2,
        );
        await db.customStatement("UPDATE trips SET deleted_at = '2026-12-22T08:00:00.000Z'");
        await db.setWakeOn(false);
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      const line = 'Deine Wecker sind aus. Schaltest du sie ein, klingeln auch: 06:30, 07:00 am 24. Dezember.';
      expect(find.text(line), findsOneWidget);
    });

    testWidgets('Hauptschalter aus und kein anderer Wecker: nur der erste Satz', (tester) async {
      await run(tester, () async {
        await target();
        await db.setWakeOn(false);
        await dentist();
      });
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.text('Deine Wecker sind aus.'), findsOneWidget);
      await tap(tester, find.text('Einschalten'));
      expect(await extras(tester), hasLength(1));
    });

    testWidgets('ohne Gegenstand geht zuerst dessen Einrichtung auf', (tester) async {
      await run(tester, dentist);
      await show(tester, tripsPage());
      await tap(tester, button);
      expect(find.byType(TargetScreen), findsOneWidget);
      expect(await extras(tester), isEmpty);
    });
  });

  group('Weg geändert', () {
    Future<(Trip, String)> planned(WidgetTester tester) => run(tester, () async {
      final trip = await dentist();
      return (trip, await extra(await target(), trip));
    });

    testWidgets('verschoben: Anpassen zieht ihn nach, Rückgängig holt ihn zurück', (tester) async {
      final (trip, id) = await planned(tester);
      await run(tester, () => move(trip, ten.add(const Duration(hours: 1))));
      for (final page in [tripsPage(), wakePage()]) {
        await show(tester, page);
        expect(find.text('Dein Extra-Wecker steht noch auf 08:20.'), findsOneWidget);
        await tap(tester, find.text('Anpassen'));
        expect(find.textContaining('Klingelt morgen um 09:20'), findsWidgets);
        final own = (await extras(tester)).single;
        expect((own.id, own.timeMin), (id, 9 * 60 + 20));
        expect(armedAt().first, (id, DateTime(2026, 12, 23, 9, 20).millisecondsSinceEpoch));
        expect(find.textContaining('steht noch auf'), findsNothing);
        await undo(tester);
        expect((await extras(tester)).single.timeMin, 8 * 60 + 20);
        expect(find.textContaining('steht noch auf'), findsOneWidget);
      }
    });

    testWidgets('Rückgängig auf eine vergangene Zeit: zu knapp gesagt, der angepasste bleibt', (tester) async {
      final (trip, id) = await planned(tester);
      now = up.subtract(const Duration(minutes: 5));
      await run(tester, () => move(trip, ten.add(const Duration(hours: 1))));
      await show(tester, tripsPage());
      await tap(tester, find.text('Anpassen'));
      now = up.add(const Duration(seconds: 1));
      await undo(tester);
      expect(find.text(tight), findsOneWidget);
      expect((await extras(tester)).single.timeMin, 9 * 60 + 20);
      expect(armedAt().first, (id, DateTime(2026, 12, 23, 9, 20).millisecondsSinceEpoch));
    });

    testWidgets('gelöscht und zu spät zurückgenommen: zu knapp gesagt, er bleibt weg', (tester) async {
      final (trip, _) = await planned(tester);
      now = up.subtract(const Duration(minutes: 5));
      await run(tester, () => db.dropTrip(trip.id));
      await show(tester, tripsPage());
      await tap(tester, find.text('Löschen'));
      now = up;
      await undo(tester);
      expect(find.text(tight), findsOneWidget);
      expect(await extras(tester), isEmpty);
    });

    group('Zeitzone', () {
      const channel = MethodChannel('flutter_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      tearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Future<void> travel(WidgetTester tester, String zone) => run(tester, () async {
        messenger.setMockMethodCallHandler(channel, (_) async => zone);
        await refreshZone(db);
      });

      // 08:20 zu Hause ist dort 07:20, der Wecker folgt aber der Ortszeit
      testWidgets('eine Stunde weiter westlich klingelte er zu spät, der Hinweis kommt und geht zu Hause wieder', (
        tester,
      ) async {
        final (trip, id) = await planned(tester);
        final home = (await run(tester, db.prefs)).timeZone;
        final west = home == 'UTC' ? 'Atlantic/Azores' : 'Europe/London';
        List<MovedExtra> moved(List<AlarmRow> rows, String zone) =>
            movedExtras(rows, [trip], zone, now).values.toList();
        expect(moved(await extras(tester), home), isEmpty);
        await travel(tester, west);
        final late = moved(await extras(tester), west).single;
        expect((late.alarm.id, late.next?.timeMin, late.next?.day), (id, 7 * 60 + 20, '2026-12-23'));
        await travel(tester, home);
        expect(moved(await extras(tester), home), isEmpty);
      });

      testWidgets('selbst gespeicherte Zeit: zu Hause kein Hinweis, nach dem Wechsel schon', (tester) async {
        final (trip, id) = await planned(tester);
        await run(tester, () => db.saveAlarm(AlarmsCompanion(id: Value(id), timeMin: const Value(8 * 60))));
        final home = (await run(tester, db.prefs)).timeZone;
        expect(movedExtras(await extras(tester), [trip], home, now), isEmpty);
        await travel(tester, home);
        expect(movedExtras(await extras(tester), [trip], home, now), isEmpty);
        await travel(tester, 'Europe/London');
        expect(movedExtras(await extras(tester), [trip], 'Europe/London', now), hasLength(1));
      });
    });

    testWidgets('tippt Mika nichts an, klingelt er trotzdem zu seiner Zeit', (tester) async {
      final (trip, id) = await planned(tester);
      await run(tester, () => db.dropTrip(trip.id));
      await show(tester, tripsPage());
      expect(find.text('Dein Extra-Wecker steht noch auf 08:20 am 23. Dezember.'), findsOneWidget);
      expect(find.text('Den Weg dazu gibt es nicht mehr.'), findsOneWidget);
      expect(find.text('Anpassen'), findsNothing);
      await run(tester, replanner.arm);
      expect(armedAt(), [(id, up.millisecondsSinceEpoch)]);
      await show(tester, wakePage());
      expect(find.textContaining('Dein Extra-Wecker steht noch'), findsOneWidget);
      await tap(tester, find.text('Löschen'));
      expect(await extras(tester), isEmpty);
      expect(waker.armed.last, isEmpty);
      await undo(tester);
      expect(armedAt(), [(id, up.millisecondsSinceEpoch)]);
    });

    testWidgets('„Fällt aus“ und Rückgängig lassen den Wecker in Ruhe', (tester) async {
      final (_, id) = await planned(tester);
      await show(tester, tripsPage());
      await tap(tester, find.text('Fällt aus'));
      expect((await extras(tester)).single.id, id);
      await undo(tester);
      expect((await extras(tester)).single.id, id);
      expect(find.textContaining('steht noch auf'), findsNothing);
    });

    testWidgets('mehr als 7 Tage hin: ein Satz statt eines Knopfs', (tester) async {
      final (trip, _) = await planned(tester);
      await run(tester, () => move(trip, ten.add(const Duration(days: 9))));
      await show(tester, tripsPage());
      expect(find.text('Anpassen geht noch nicht, der Weg ist mehr als 7 Tage hin.'), findsOneWidget);
      expect(find.text('Anpassen'), findsNothing);
      expect(find.text('Löschen'), findsOneWidget);
    });

    testWidgets('auf der fälligen Karte steht der Grund in playerSoft, unter „Wecker“ in inkSoft', (tester) async {
      final (trip, _) = await planned(tester);
      now = up.subtract(const Duration(minutes: 80));
      await run(tester, () => move(trip, DateTime(2026, 12, 23, 8, 30)));
      Color? why() => tester.widget<Text>(find.text(tight)).style!.color;
      await show(tester, tripsPage());
      expect(why(), Palette.light.playerSoft);
      await show(tester, wakePage());
      expect(why(), Palette.light.inkSoft);
    });

    testWidgets('beginnt er nicht mehr am Morgen, steht das da', (tester) async {
      final (trip, _) = await planned(tester);
      await run(tester, () => move(trip, DateTime(2026, 12, 23, 17)));
      await show(tester, tripsPage());
      expect(find.text('Anpassen geht nicht, der Weg beginnt nicht mehr am Morgen.'), findsOneWidget);
    });

    testWidgets('ausgemacht: die Karte sagt es, und niemand fragt mehr nach', (tester) async {
      final (trip, id) = await planned(tester);
      waker.gone.add((alarmId: id, atMs: up.millisecondsSinceEpoch));
      await show(tester, tripsPage());
      expect(find.text('Dein Extra-Wecker um 08:20 ist aus.'), findsOneWidget);
      await run(tester, () => move(trip, ten.add(const Duration(hours: 1))));
      for (final page in [tripsPage(), wakePage()]) {
        await show(tester, page);
        expect(find.textContaining('steht noch auf'), findsNothing);
      }
      await show(tester, tripsPage());
      expect(find.textContaining('Passt.'), findsNothing);
      expect(button, findsNothing);
    });
  });

  group('Unter Wecker', () {
    testWidgets('steht sein Tag, Aus nennt keine nächsten Tage', (tester) async {
      now = DateTime(2026, 12, 23, 6);
      final id = await run(tester, () async => extra(await target(), await dentist()));
      waker.ahead.add((alarmId: id, atMs: up.millisecondsSinceEpoch, lastMs: up.millisecondsSinceEpoch));
      await show(tester, wakePage());
      expect(find.text('nur am 23. Dezember'), findsOneWidget);
      await tap(tester, find.byType(Switch).first);
      expect(find.textContaining('nächsten Tagen'), findsNothing);
      expect((await extras(tester)).single.on, isFalse);
      await undo(tester);
      expect((await extras(tester)).single.on, isTrue);
    });

    testWidgets('ausgemacht bleibt „Doch klingeln“', (tester) async {
      now = DateTime(2026, 12, 23, 6);
      final id = await run(tester, () async => extra(await target(), await dentist()));
      waker.gone.add((alarmId: id, atMs: up.millisecondsSinceEpoch));
      await show(tester, wakePage());
      expect(find.text('Heute aus'), findsOneWidget);
      await tap(tester, find.text('Doch klingeln'));
      expect(waker.gone, isEmpty);
    });

    testWidgets('zu knapp lässt er sich nicht mehr einschalten', (tester) async {
      final id = await run(tester, () async => extra(await target(), await dentist()));
      await run(tester, () => db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false))));
      now = up;
      await show(tester, wakePage());
      await tap(tester, find.byType(Switch).first);
      expect(find.text(tight), findsOneWidget);
      expect((await extras(tester)).single.on, isFalse);
    });

    testWidgets('mit unlesbarem Datum klingelt er am Wochentag, ist zu sehen und zu löschen', (tester) async {
      final id = await run(tester, () async => extra(await target(), await dentist(), day: '23.12.2026'));
      await run(tester, replanner.arm);
      expect(armedAt().first, (id, up.millisecondsSinceEpoch));
      await show(tester, wakePage());
      expect(find.text('08:20'), findsOneWidget);
      expect(find.text('Mi'), findsOneWidget);
      await tap(tester, find.text('08:20'));
      await tap(tester, find.text('Wecker löschen'));
      expect(await extras(tester), isEmpty);
      expect(waker.armed.last, isEmpty);
    });
  });

  group('Editor', () {
    Future<AlarmRow> open(WidgetTester tester) async {
      final own = (await extras(tester)).single;
      await show(
        tester,
        AlarmEditorScreen(
          shelf: ToneShelf(waker, db),
          db: db,
          vision: vision,
          waker: waker,
          alarm: own,
          lens: FakeLens.new,
          now: () => now,
        ),
      );
      return own;
    }

    testWidgets('zeigt den Tag statt der Wochentage und lässt ihn stehen', (tester) async {
      final trip = await run(tester, () async {
        final trip = await dentist();
        await extra(await target(), trip);
        await move(trip, ten.add(const Duration(hours: 1)));
        return trip;
      });
      await open(tester);
      expect(find.text('Nur am 23. Dezember'), findsOneWidget);
      expect(find.bySemanticsLabel('Montag'), findsNothing);
      await tap(tester, find.text('Speichern'));
      final own = (await extras(tester)).single;
      expect((own.onlyDay, own.tripId, own.weekdays, own.timeMin), ('2026-12-23', trip.id, 4, 8 * 60 + 20));
      // selbst gespeichert ist entschieden, der Hinweis kommt nicht wieder
      await show(tester, wakePage());
      expect(find.textContaining('steht noch auf'), findsNothing);
    });

    testWidgets('zu knapp: bleibt offen und speichert nichts', (tester) async {
      await run(tester, () async => extra(await target(), await dentist()));
      final before = await open(tester);
      now = up.subtract(const Duration(minutes: 1));
      await tap(tester, find.text('Speichern'));
      expect(find.byType(AlarmEditorScreen), findsOneWidget);
      expect(find.text(tight), findsOneWidget);
      expect((await extras(tester)).single, before);
    });
  });

  group('danach', () {
    Future<String> rung() async => extra(await target(), await dentist());

    test('einen Tag nach dem Klingeln ist er weg und der Gegenstand löschbar', () async {
      final id = await rung();
      final thing = (await db.liveAlarms()).single.targetId;
      now = up.add(const Duration(days: 1, minutes: 30));
      await replanner.arm();
      expect((await db.liveAlarms()).single.id, id);
      now = up.add(const Duration(days: 1, minutes: 31));
      await replanner.arm();
      expect(await db.liveAlarms(), isEmpty);
      await db.deleteTarget(thing, model: vision.model);
      expect(await db.liveTargets(), isEmpty);
      now = up.add(const Duration(days: 6));
      await replanner.arm();
      expect(waker.armed.last, isEmpty);
    });

    test('geht die Uhr kurz einen Tag vor, klingelt er danach trotzdem', () async {
      final id = await rung();
      final real = up.subtract(const Duration(hours: 1));
      now = real.add(const Duration(days: 1));
      await replanner.arm();
      now = real;
      await replanner.arm();
      expect(armedAt().first, (id, up.millisecondsSinceEpoch));
    });

    test('beim Aufräumen gerade auf einen neuen Weg angepasst: er bleibt', () async {
      final id = await rung();
      now = up.add(const Duration(days: 2));
      final slow = _SlowWaker(
        () => db.saveAlarm(AlarmsCompanion(id: Value(id), onlyDay: const Value('2026-12-30'), on: const Value(true))),
      );
      final own = Replanner(db, FakeNotifier(), FakeCalendars(), waker: slow, vision: vision, dir: dir, now: () => now);
      addTearDown(own.dispose);
      await own.arm();
      expect((await db.liveAlarms()).single.onlyDay, '2026-12-30');
    });

    test('solange er noch klingelt oder das Protokoll klemmt, bleibt er', () async {
      final id = await rung();
      now = up.add(const Duration(days: 1, minutes: 40));
      waker.frozen.add(lock(id, up));
      await replanner.arm();
      expect(await db.liveAlarms(), hasLength(1));
      waker.frozen.clear();
      waker.logFails = true;
      await replanner.arm();
      expect(await db.liveAlarms(), hasLength(1));
      waker.logFails = false;
      await replanner.arm();
      expect(await db.liveAlarms(), isEmpty);
    });
  });

  final states = <String, Future<Widget> Function(WidgetTester tester)>{
    'karte': (tester) async {
      await run(tester, dentist);
      return tripsPage();
    },
    'frage': (tester) async {
      await run(tester, () async {
        final coffee = await target();
        await alarm(coffee, 8 * 60 + 45);
        await alarm(coffee, 6 * 60 + 30, days: 64);
        await db.setWakeOn(false);
        await dentist();
      });
      return tripsPage();
    },
    'weg': (tester) async {
      await run(tester, () async {
        final coffee = await target();
        final (moved, far, gone) = (await dentist(), await dentist(title: 'Amt'), await dentist(title: 'Bank'));
        for (final trip in [moved, far, gone]) {
          await extra(coffee, trip);
        }
        await move(moved, ten.add(const Duration(hours: 1)));
        await move(far, ten.add(const Duration(days: 9)));
        await db.dropTrip(gone.id);
      });
      return tripsPage();
    },
    'wecker': (tester) async {
      await run(tester, () async {
        final coffee = await target();
        await alarm(coffee, 6 * 60 + 30, days: 31, count: 4);
        final trip = await dentist();
        await extra(coffee, trip);
        await move(trip, ten.add(const Duration(hours: 1)));
      });
      return wakePage();
    },
    'editor': (tester) async {
      final own = await run(tester, () async {
        final coffee = await target();
        final usual = await alarm(coffee, 8 * 60 + 45);
        waker.frozen.add(lock(usual, DateTime(2026, 12, 23, 8, 45)));
        await extra(coffee, await dentist());
        return (await db.liveAlarms()).firstWhere((a) => a.onlyDay != null);
      });
      now = up.subtract(const Duration(minutes: 20));
      return AlarmEditorScreen(
        db: db,
        waker: waker,
        vision: vision,
        shelf: ToneShelf(waker, db),
        alarm: own,
        lens: FakeLens.new,
        now: () => now,
      );
    },
  };

  for (final MapEntry(key: name, value: page) in states.entries) {
    for (final (kind, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('Bild $name, $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        await show(tester, await page(tester), look: look, scale: scale, height: scale == 2 ? 3000 : 1500);
        if (name == 'frage') await tap(tester, button);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await takePicture(tester, '${name}_$kind');
        semantics.dispose();
      });
    }
  }
}
