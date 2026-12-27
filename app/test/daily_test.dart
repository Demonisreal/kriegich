import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/climb.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart' show dropReadTimes;
import 'package:schritt/data/pulse.dart';
import 'package:schritt/data/pulse_tables.dart' show WorkoutKind;
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/pulse.dart';
import 'package:schritt/src/rust/api/walks.dart' show NewWalk;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fake_daily.dart';
import 'fakes.dart';

// ein Dienstag
const day = '2026-12-08';

void main() {
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late DatedDb db;
  late DateTime now;
  late FakeHealth health;
  late Watch watch;
  late FakeDaily source;
  late Daily daily;
  late Map<String, String> kept;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true), watchOn: Value(true), pulseOn: Value(true)));
    now = berlin(day, 14, 20);
    health = FakeHealth()..sleeps = [watchNight(day)];
    watch = Watch(db, health, now: () => now);
    source = FakeDaily();
    daily = Daily(db, source, watch, now: () => now);
    kept = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(storage, (call) async {
      final entry = call.arguments as Map;
      if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
      return call.method == 'read' ? kept[entry['key']] : null;
    });
  });
  tearDown(() => db.close());

  Future<Map<int, int>> hours() async => {for (final h in await db.select(db.pulseHours).get()) h.hour: h.bpm};
  Future<List<WorkoutRow>> moves() => db.workoutsSince('2026-01-01');
  int hourOf(String day, int h) => ms(berlin(day, h)) ~/ 3600000;
  List<PulseSpan> spans(DailyKind kind) => [
    for (final (k, span) in source.read)
      if (k == kind) span,
  ];

  group('Puls', () {
    test('das erste Lesen am Tag holt 30 Tage in fünf Stücken, danach reicht eins', () async {
      source.quarters = wornDays(day, 29);
      await daily.refresh();
      expect(spans(DailyKind.pulse), hasLength(5));
      expect((await hours()).length, 29 * 21);
      source.read.clear();
      now = now.add(const Duration(hours: 1));
      await daily.refresh();
      expect(spans(DailyKind.pulse), hasLength(1));
      // ab gestern früh
      expect(spans(DailyKind.pulse).single.fromMs, ms(berlin(daysBefore(day, 1), 4)));
    });

    test('höchstens einmal in der Stunde, auf Tipp sofort', () async {
      source
        ..quarters = wornDay(day, until: 13)
        ..readings = [OxygenReading(atMs: ms(berlin(day, 2)), percent: 95)]
        ..sessions = [move(day, 10, 0, 35)];
      await daily.refresh();
      now = now.add(const Duration(minutes: 40));
      source.read.clear();
      await daily.refresh();
      expect(source.read, isEmpty);
      await daily.refresh(soon: true);
      expect(source.read, isNotEmpty);
    });

    test('solange von einer Art nie etwas kam, alle 10 Minuten und beim Öffnen der Seite sofort', () async {
      Future<Set<DailyKind>> read(int minutes, {bool opened = false}) async {
        now = now.add(Duration(minutes: minutes));
        source.read.clear();
        await daily.refresh(opened: opened);
        return {for (final (kind, _) in source.read) kind};
      }

      await daily.refresh();
      expect(await read(9), isEmpty);
      expect(await read(0, opened: true), bodyKinds);
      expect(await read(9), isEmpty);
      source
        ..quarters = wornDay(day, until: 13)
        ..sessions = [move(day, 10, 0, 35)];
      expect(await read(1), bodyKinds);
      // Puls und Training sind da, ab jetzt gilt für sie die Stunde
      await db.countWorkout((await moves()).single.id, false);
      expect(await read(10), {DailyKind.oxygen});
      expect(await read(1, opened: true), {DailyKind.oxygen});
      expect(await read(49), bodyKinds);
    });

    test('Verspätetes ändert die Stunde, die laufende fehlt, Gleiches wird nicht noch mal geschrieben', () async {
      source.quarters = [
        ...hour(day, 7, [70, 74]),
        ...hour(day, 14, [99]),
      ];
      await daily.refresh();
      expect(await hours(), {hourOf(day, 7): 72});
      var written = 0;
      final sub = db.pulseChanges.listen((_) => written++);
      await daily.refresh(soon: true);
      await pumpEventQueue();
      expect(written, 0);
      source.quarters = hour(day, 7, [70, 74, 80, 84]);
      await daily.refresh(soon: true);
      await pumpEventQueue();
      expect(await hours(), {hourOf(day, 7): 77});
      expect(written, 1);
      // Samsung Health nennt sie nicht mehr
      source.quarters = [];
      await daily.refresh(soon: true);
      expect(await hours(), {hourOf(day, 7): 77});
      await sub.cancel();
    });

    test('kommt die Sperre zwischen zwei Stücken, gilt der Tag als noch nicht gelesen', () async {
      source
        ..quarters = wornDays(day, 29)
        ..afterPiece = () => daily.held = true;
      await daily.refresh();
      expect(spans(DailyKind.pulse), hasLength(1));
      expect(await hours(), isEmpty);
      expect((daily.reading, daily.failed(bodyKinds)), (false, false));
      source
        ..afterPiece = null
        ..read.clear();
      daily.held = false;
      await daily.refresh();
      expect(spans(DailyKind.pulse), hasLength(5));
    });

    test('unter der Sperre und mit Bereich aus wird nicht einmal gefragt, was erlaubt ist', () async {
      daily.held = true;
      await daily.refresh(soon: true);
      expect(daily.phone, isNull);
      expect(source.read, isEmpty);
      daily.held = false;
      await db.savePrefs(const SettingsCompanion(pulseOn: Value(false), climbOn: Value(false)));
      await daily.refresh(soon: true);
      expect(daily.phone, isNull);
      expect(source.read, isEmpty);
    });

    test('geht der Bereich beim Lesen aus, kommt nichts mehr dazu', () async {
      source
        ..quarters = wornDays(day, 5)
        ..hold = Completer();
      final reading = daily.refresh();
      while (source.read.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await db.savePrefs(const SettingsCompanion(pulseOn: Value(false)));
      source.hold!.complete();
      await reading;
      expect(await hours(), isEmpty);
      expect(source.read, hasLength(1));
    });
  });

  group('Sauerstoff', () {
    test('eine Zahl je Nacht, die Mitte', () async {
      source.readings = [
        for (final (i, p) in const [94.0, 96.0, 95.0, 82.0, 95.0].indexed)
          OxygenReading(atMs: ms(berlin(day, 1 + i)), percent: p),
        OxygenReading(atMs: ms(berlin(day, 12)), percent: 88),
      ];
      await daily.refresh();
      final [night] = await db.select(db.oxygenNights).get();
      expect((night.day, night.percent), (day, 95));
    });
  });

  group('Training', () {
    test('dasselbe später länger bleibt eine Zeile, „Zählt nicht“ übersteht jedes Lesen', () async {
      source.sessions = [move(day, 10, 0, 20)];
      source.beats[ms(berlin(day, 10))] = 104;
      await daily.refresh();
      final [short] = await moves();
      expect((short.kind.name, short.day, short.bpm, short.deletedAt), ('walk', day, 104, null));
      source.sessions = [move(day, 10, 0, 35)];
      await daily.refresh(soon: true);
      final [long] = await moves();
      expect((long.id, long.endAt.difference(long.startAt).inMinutes), (short.id, 35));
      await db.countWorkout(long.id, false);
      await daily.refresh(soon: true);
      expect((await moves()).single.deletedAt, isNotNull);
      await db.countWorkout(long.id, true);
      expect((await moves()).single.deletedAt, isNull);
    });

    test('eine Art aus einer neueren Fassung gilt als andere und behält ihren Namen', () async {
      source.sessions = [move(day, 10, 0, 35, kind: 0)];
      await daily.refresh();
      await db.customStatement("UPDATE workouts SET kind = 'padel'");
      expect((await moves()).single.kind, WorkoutKind.other);
      expect((await db.lastWorkout())?.kind, WorkoutKind.other);
      expect(await db.anyWorkout(), isTrue);
      await daily.refresh(soon: true);
      final [kept] = await db.customSelect('SELECT kind FROM workouts').get();
      expect(kept.read<String>('kind'), 'padel');
    });

    for (final (column, junk) in [
      ('day', 'gestern'),
      ('day', '2026-13-01'),
      ('start_at', 'neulich'),
      ('end_at', 'neulich'),
    ]) {
      test('ein Training mit „$junk“ in $column hält die anderen nicht auf', () async {
        source.sessions = [move(daysBefore(day, 1), 10, 0, 35)];
        await daily.refresh();
        await db.customStatement(
          "INSERT INTO workouts (id, day, start_at, end_at, kind) "
          "VALUES ('kaputt', '$day', '${day}T09:00:00.000Z', '${day}T09:30:00.000Z', 'walk')",
        );
        await db.customStatement('UPDATE workouts SET $column = ? WHERE id = ?', [junk, 'kaputt']);
        final [good] = await moves();
        expect((await db.lastWorkout())?.id, good.id);
        source.sessions = [move(daysBefore(day, 1), 10, 0, 35), move(day, 11, 0, 30)];
        await daily.refresh(soon: true);
        expect(daily.failed({DailyKind.workouts}), isFalse);
        expect(await moves(), hasLength(2));
        await db.customStatement("DELETE FROM workouts WHERE id <> 'kaputt'");
        expect(await db.anyWorkout(), isFalse);
      });
    }

    test('der Puls dazu kommt Stunden später, Unsinn und Leeres ändern nichts', () async {
      source.sessions = [move(day, 10, 0, 35)];
      final start = ms(berlin(day, 10));
      Future<int?> beat(int? bpm) async {
        bpm == null ? source.beats.remove(start) : source.beats[start] = bpm;
        await daily.refresh(soon: true);
        return (await moves()).single.bpm;
      }

      expect([await beat(null), await beat(104), await beat(null), await beat(300)], [null, 104, 104, 104]);
    });

    test('ältere leere holen ihren Puls nur beim ersten Lesen am Tag', () async {
      final old = daysBefore(day, 9);
      source.sessions = [move(old, 10, 0, 35), move(daysBefore(day, 1), 10, 0, 35)];
      await daily.refresh();
      expect(source.means, hasLength(2));
      source.means.clear();
      await daily.refresh(soon: true);
      expect(source.means, [ms(berlin(daysBefore(day, 1), 10))]);
      source.means.clear();
      now = now.add(const Duration(days: 1));
      await daily.refresh();
      expect(source.means, hasLength(2));
    });

    test('die Schnitte kommen in einem Rutsch, auch das Gelesene vor einem Abbruch', () async {
      source.sessions = [for (var i = 0; i < 20; i++) move(daysBefore(day, i), 10, 0, 35)];
      for (final s in source.sessions) {
        source.beats[s.startMs] = 104;
      }
      // die Nacht meldet entries sonst mit
      await watch.refresh();
      var told = 0;
      final sub = db.entries.listen((_) => told++);
      await daily.refresh();
      await pumpEventQueue();
      // einmal die Trainings, einmal alle Schnitte
      expect(told, 2);
      expect([for (final w in await moves()) w.bpm], everyElement(104));
      await daily.refresh(soon: true);
      await pumpEventQueue();
      expect(told, 2);
      await sub.cancel();

      // am selben Tag kommen nur die von heute und gestern noch mal, beim zweiten kommt die Sperre
      await db.delete(db.workouts).go();
      source
        ..means.clear()
        ..afterMean = () => daily.held = source.means.length == 2;
      await daily.refresh(soon: true);
      expect([for (final w in await moves()) w.bpm], [104, null]);
    });

    test('ohne Recht auf den Puls stehen die Trainings trotzdem da', () async {
      source
        ..rights = {DailyKind.workouts}
        ..sessions = [move(day, 10, 0, 35)];
      await daily.refresh();
      expect((await moves()).single.bpm, isNull);
      expect(source.means, isEmpty);
    });
  });

  group('Rechte', () {
    test('gefragt wird nur nach dem, was fehlt und noch keine zwei Nein hat', () async {
      source
        ..rights = {}
        ..grants = {DailyKind.workouts};
      await daily.refresh();
      expect(daily.unasked(bodyKinds), isTrue);
      await daily.ask(bodyKinds);
      source.grants = {};
      await daily.ask(bodyKinds);
      expect((daily.blocked(DailyKind.pulse), daily.blocked(DailyKind.oxygen)), (true, true));
      expect(daily.unasked(bodyKinds), isFalse);
      await daily.ask(bodyKinds);
      expect(source.asked, [
        bodyKinds,
        {DailyKind.pulse, DailyKind.oxygen},
      ]);
      // nach den Schritten ist noch nie gefragt worden
      expect(daily.unasked({DailyKind.steps}), isTrue);
      await daily.ask({DailyKind.steps});
      expect(source.asked.last, {DailyKind.steps});
    });

    test('Sauerstoff zweimal abgelehnt, der Puls lässt sich trotzdem noch erlauben', () async {
      kept['daily'] = jsonEncode({
        'oxygen': {'denials': 2},
        'pulse': {'denials': 1},
      });
      source
        ..rights = {}
        ..grants = {DailyKind.pulse};
      await daily.refresh();
      await daily.ask(bodyKinds);
      expect(source.asked.single, {DailyKind.pulse, DailyKind.workouts});
      expect((daily.allows(DailyKind.pulse), daily.blocked(DailyKind.oxygen)), (true, true));
    });

    test('in Android erlaubt: die Ablehnungen sind vergessen, auch nach einem Neustart', () async {
      kept['daily'] = jsonEncode({
        'pulse': {'denials': 2},
      });
      await daily.refresh();
      source.rights = {};
      final fresh = Daily(db, source, watch, now: () => now);
      await fresh.refresh(soon: true);
      expect(fresh.blocked(DailyKind.pulse), isFalse);
    });

    test('ein Doppeltipp ist eine Frage, eine abgelöste zählt nicht als Nein', () async {
      source
        ..rights = {}
        ..holdAsk = Completer();
      await daily.refresh();
      final (one, two) = (daily.ask(bodyKinds), daily.ask(bodyKinds));
      source.holdAsk!.complete();
      await (one, two).wait;
      expect(source.asked, hasLength(1));
      source.grants = null;
      await daily.ask(bodyKinds);
      expect(daily.blocked(DailyKind.pulse), isFalse);
    });
  });

  group('Fehler', () {
    test('scheitert eine Art, kommen die anderen trotzdem an', () async {
      source
        ..broken.add(DailyKind.pulse)
        ..sessions = [move(day, 10, 0, 35)];
      await daily.refresh();
      expect(await moves(), hasLength(1));
      expect((daily.failed({DailyKind.pulse}), daily.failed({DailyKind.workouts})), (true, false));
      source
        ..broken.clear()
        ..quarters = wornDay(day, until: 13);
      // ohne Tipp, der Puls gilt noch als ungelesen
      await daily.refresh();
      expect(await hours(), isNotEmpty);
      expect(daily.failed(bodyKinds), isFalse);
    });

    test('antwortet Health Connect einmal nicht, ist es beim nächsten Lesen vergessen', () async {
      await daily.refresh();
      source
        ..deaf = true
        ..read.clear();
      now = now.add(const Duration(minutes: 5));
      await daily.refresh();
      expect((daily.failed(bodyKinds), daily.failed({DailyKind.steps})), (true, true));
      source.deaf = false;
      await daily.refresh();
      expect((daily.failed(bodyKinds), daily.failed({DailyKind.steps})), (false, false));
      expect(source.read, isNotEmpty);
    });

    test('ein kaputter Eintrag im Speicher zählt wie noch nie gelesen', () async {
      kept['daily'] = '{';
      source.quarters = wornDay(day, until: 13);
      await daily.refresh();
      expect(await hours(), isNotEmpty);
    });
  });

  group('nach dem Einspielen', () {
    Future<List<Object?>> all() async => [
      await hours(),
      for (final n in await db.select(db.oxygenNights).get()) (n.day, n.percent),
      for (final w in await moves()) (w.id, w.day, w.startAt, w.endAt, w.kind, w.bpm, w.deletedAt),
    ];

    setUp(() async {
      final old = daysBefore(day, 12);
      source
        ..quarters = wornDays(day, 29)
        ..readings = [OxygenReading(atMs: ms(berlin(day, 2)), percent: 95)]
        ..sessions = [move(old, 10, 0, 35), move(day, 10, 0, 20)]
        ..beats[ms(berlin(day, 10))] = 104;
      await daily.refresh();
      await db.countWorkout((await moves()).last.id, false);
      source.read.clear();
    });

    test('liest es wieder 30 Tage, nichts steht doppelt, „Zählt nicht“ bleibt', () async {
      final before = await all();
      await dropReadTimes();
      await Daily(db, source, watch, now: () => now).refresh();
      expect(spans(DailyKind.pulse), hasLength(5));
      expect(spans(DailyKind.oxygen), hasLength(1));
      expect(spans(DailyKind.workouts), hasLength(1));
      expect(await all(), before);
      expect([for (final w in await moves()) w.deletedAt == null], [true, false]);
    });

    test('kommt zurück, was der älteren Sicherung fehlt', () async {
      final [_, night, ...] = await all();
      final beats = await hours();
      await db.delete(db.pulseHours).go();
      await db.delete(db.oxygenNights).go();
      await dropReadTimes();
      await Daily(db, source, watch, now: () => now).refresh();
      expect(await hours(), beats);
      expect((await all())[1], night);
    });

    test('bleiben Ablehnungen und der Stand der Schritte, die lesen trotzdem 30 Tage', () async {
      await daily.takeSteps(firstPick: '2026-01-01', save: (_) async {});
      source
        ..rights = {DailyKind.pulse, DailyKind.steps}
        ..grants = {};
      await daily.refresh(soon: true);
      await daily.ask(bodyKinds);
      await daily.ask(bodyKinds);
      await dropReadTimes();
      final stand = jsonDecode(kept['daily']!) as Map<String, Object?>;
      expect(stand['oxygen'], {'denials': 2});
      expect(stand['pulse'], isEmpty);
      expect(stand['stepsDay'], day);
      source.stepSpans.clear();
      final fresh = Daily(db, source, watch, now: () => now);
      await fresh.takeSteps(firstPick: '2026-01-01', save: (_) async {});
      expect(source.stepSpans.single.from, daysBefore(day, 29));
      expect((fresh.blocked(DailyKind.oxygen), fresh.blocked(DailyKind.workouts)), (true, true));
    });

    test('ohne Eintrag und mit einem kaputten passiert nichts', () async {
      kept.remove('daily');
      expect(await dropReadTimes(), isTrue);
      expect(kept, isNot(contains('daily')));
      kept['daily'] = '{"readAt"';
      expect(await dropReadTimes(), isTrue);
      expect(kept['daily'], '{"readAt"');
    });
  });

  group('der Schlaf bleibt, wie er war', () {
    Future<void> asBefore() async {
      final night = (await db.dayLog(day)).$2!;
      expect(
        (night.minutes, night.source, watch.state, watch.failed),
        (433, SleepSource.watch, HealthState.ready, false),
      );
    }

    test('bei jeder Kombination aus Ja und Nein, auch nach zwei Ablehnungen', () async {
      for (var mask = 0; mask < 16; mask++) {
        for (final denials in const [0, 2]) {
          await db.delete(db.sleep).go();
          kept
            ..clear()
            ..['daily'] = jsonEncode({
              for (final k in DailyKind.values) k.name: {'denials': denials},
            });
          source = FakeDaily()
            ..rights = {
              for (final k in DailyKind.values)
                if (mask & 1 << k.index != 0) k,
            };
          final sleep = Watch(db, health, now: () => now);
          watch = sleep;
          final beside = Daily(db, source, sleep, now: () => now);
          await beside.refresh();
          await beside.ask(DailyKind.values.toSet());
          await asBefore();
          expect(sleep.blocked, isFalse, reason: '$mask, $denials');
          expect(health.calls, isEmpty, reason: '$mask, $denials');
          expect(jsonDecode(kept['watch']!), containsPair('denials', 0));
        }
      }
    });

    test('wenn Health Connect hier nur wirft', () async {
      source.deaf = true;
      await daily.refresh();
      expect(daily.failed(bodyKinds), isTrue);
      await asBefore();
    });

    test('wenn der Puls nie antwortet, liest er trotzdem weiter', () async {
      source.hold = Completer();
      final reading = daily.refresh();
      while (source.read.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await asBefore();
      health.asked.clear();
      await watch.refresh(soon: true);
      expect(health.asked, hasLength(1));
      source.hold!.complete();
      await reading;
    });

    test('ein Nein zum Schlaf hält den Puls nicht auf', () async {
      health.now = HealthState.denied;
      source.quarters = wornDay(day, until: 13);
      await daily.refresh();
      expect(await hours(), isNotEmpty);
    });
  });

  group('Schritte', () {
    late List<TallyDay> saved;
    Future<bool> take({String firstPick = day}) =>
        daily.takeSteps(firstPick: firstPick, save: (days) async => saved = days);
    Map<String, int> tally() => {for (final d in saved) d.day: d.count};

    setUp(() => saved = []);

    test('je Tag der größere Wert, nie addiert; Tage ohne Wert fehlen', () async {
      final (monday, sunday) = (daysBefore(day, 1), daysBefore(day, 2));
      source
        ..watchSteps = [TallyDay(day: day, count: 5200), TallyDay(day: sunday, count: 900)]
        ..allSteps = [TallyDay(day: day, count: 4100), TallyDay(day: sunday, count: 2500)];
      expect(await take(firstPick: sunday), isTrue);
      expect(tally(), {day: 5200, sunday: 2500});
      expect(tally().containsKey(monday), isFalse);
    });

    test('gelesen ist erst, was gespeichert ist; ein Fehler schreibt nichts', () async {
      source.watchSteps = [const TallyDay(day: day, count: 5200)];
      await expectLater(daily.takeSteps(firstPick: day, save: (_) async => throw StateError('voll')), throwsStateError);
      expect(kept['daily'] ?? '', isNot(contains('stepsDay')));
      expect(await take(), isTrue);
      expect(kept['daily'], contains('"stepsDay":"$day"'));
      source.broken.add(DailyKind.steps);
      saved = [];
      expect(await take(), isFalse);
      expect(saved, isEmpty);
      expect(daily.failed({DailyKind.steps}), isTrue);
      expect(daily.failed(bodyKinds), isFalse);
    });

    test('ohne Recht zählen nur gemerkte Wege, und der Stand rückt nicht vor', () async {
      source.rights = {};
      expect(await take(), isTrue);
      expect(source.stepSpans, isEmpty);
      expect(kept['daily'] ?? '', isNot(contains('stepsDay')));
    });

    test('stepsFound: null vor dem Lesen und ohne Recht, sonst was Health Connect hatte', () async {
      expect(daily.stepsFound, isNull);
      source.rights = {};
      await take();
      expect(daily.stepsFound, isNull);
      source.rights = {DailyKind.steps};
      // ein gemerkter Weg zählt hier nicht
      await db.addWalk('w', NewWalk(startedMs: ms(berlin(day, 11)), line: '[[[51.0,9.5],[51.01259,9.5]]]'));
      await take();
      expect(tally()[day], greaterThan(0));
      expect(daily.stepsFound, isFalse);
      source.allSteps = [const TallyDay(day: day, count: 4100)];
      await take();
      expect(daily.stepsFound, isTrue);
      // die letzte Antwort gilt weiter, wenn danach keine mehr kommt
      source.broken.add(DailyKind.steps);
      await take();
      expect(daily.stepsFound, isTrue);
      source.rights = {};
      await take();
      expect(daily.stepsFound, isNull);
    });

    test('um 01:10 gilt der neue Kalendertag, nicht der App-Tag', () async {
      now = berlin('2026-12-09', 1, 10);
      await take();
      expect(source.stepSpans.single.to, '2026-12-09');
    });

    group('nach einem Zonenwechsel', () {
      // jeden zweiten Abend 5000 Schritte, in Bangkok liegen sie einen Tag später
      final evenings = [for (var back = 19; back > 0; back -= 2) daysBefore(day, back)];
      List<TallyDay> steps(Iterable<String> days, [int n = 5000]) => [for (final d in days) TallyDay(day: d, count: n)];
      Future<bool> climb([Daily? reader]) =>
          (reader ?? daily).takeSteps(firstPick: daysBefore(day, 40), save: db.saveClimbDays);
      Future<List<String>> days() async => [for (final d in (await db.climbBook()).days) d.day];
      Future<void> zone(String to) => db.savePrefs(SettingsCompanion(timeZone: Value(to)));

      setUp(() async {
        source.watchSteps = steps(evenings);
        await climb();
        await zone('Asia/Bangkok');
        source.watchSteps = steps([for (final d in evenings) daysBefore(d, -1)]);
      });

      test(
        'zählt kein fertig gelesener Tag noch einmal, auch nicht beim zweiten Mal und nach einem Neustart',
        () async {
          await climb();
          await climb();
          await climb(Daily(db, source, watch, now: () => now));
          // der letzte Tag war erst halb gelesen und bleibt offen
          expect(await days(), [...evenings, day]);
        },
      );

      test('zählen neue Tage weiter, und zurück in Berlin liegt die Grenze neu', () async {
        await climb();
        now = berlin(daysBefore(day, -3), 14);
        source.watchSteps = steps([daysBefore(day, -1), daysBefore(day, -3)], 3000);
        await climb();
        expect((await days()).skip(evenings.length), [day, daysBefore(day, -1), daysBefore(day, -3)]);
        await zone('Europe/Berlin');
        source.watchSteps = steps([daysBefore(day, -2), daysBefore(day, -3)], 3500);
        await climb();
        expect((await db.climbBook()).days.skip(evenings.length + 1), [
          TallyDay(day: daysBefore(day, -1), count: 3000),
          TallyDay(day: daysBefore(day, -3), count: 3500),
        ]);
      });

      test('gemerkte Wege zählen weiter, und dropReadTimes lässt die Grenze stehen', () async {
        await daily.refresh();
        await dropReadTimes();
        final yesterday = daysBefore(day, 2);
        await db.addWalk('w', NewWalk(startedMs: ms(berlin(yesterday, 11)), line: '[[[51.0,9.5],[51.01259,9.5]]]'));
        await climb(Daily(db, source, watch, now: () => now));
        expect((await db.climbBook()).days.where((d) => d.day == yesterday), [TallyDay(day: yesterday, count: 2000)]);
        expect(await days(), hasLength(evenings.length + 2));
      });
    });

    test('Uhr zurückgestellt: liegt die erste Wahl in der Zukunft, zählt es ab heute', () async {
      source.watchSteps = [const TallyDay(day: day, count: 5200)];
      expect(await take(firstPick: daysBefore(day, -100)), isTrue);
      expect(tally(), {day: 5200});
    });
  });
}
