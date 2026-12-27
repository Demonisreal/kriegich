import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/sleep_plan.dart';
import 'package:schritt/features/sleep/sleep_screen.dart' show sleepStatus;
import 'package:schritt/features/sleep/week_part.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/features/wake/labels.dart' show silentSlots;
import 'package:schritt/src/rust/api/sleep_plan.dart';
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/api/watch.dart' show WatchNight;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'drift/app/generated/schema.dart';
import 'fakes.dart';

const day = '2026-12-08';

SleepTimes times(String day, {int up = 8, int hours = 9}) {
  final upAt = berlin(day, up);
  return SleepTimes(
    bedAtMs: upAt.subtract(Duration(hours: hours)).millisecondsSinceEpoch,
    upAtMs: upAt.millisecondsSinceEpoch,
    minutes: hours * 60,
  );
}

void main() {
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() => db = AppDb(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<String> start({String from = day, String until = '2027-01-18', int up = 1200, int floor = 540}) =>
      db.startProgram(day: from, until: until, up: up, floor: floor, rules: ['Tagsüber bewegen']);

  test('von Fassung 10: Tagebuch ohne Uhr zählt als eigene Zeit, mit Uhr nicht', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final before = await verifier.schemaAt(10);
    before.rawDatabase.execute('INSERT INTO settings DEFAULT VALUES');
    for (final (i, (id, source, watch)) in [
      ('eigen', 'diary', null),
      ('bestätigt', 'diary', 430),
      ('uhr', 'watch', 430),
      ('check', 'manual', null),
    ].indexed) {
      before.rawDatabase.execute(
        'INSERT INTO sleep (id, day, minutes, source, watch_min, updated_at) VALUES (?, ?, 430, ?, ?, ?)',
        [id, '2026-12-0${i + 1}', source, watch, '2026-12-08T07:00:00.000Z'],
      );
    }
    final old = AppDb(before.newConnection());
    addTearDown(old.close);
    final nights = await old.select(old.sleep).get();
    expect(
      {for (final n in nights) n.id: n.timesOwn},
      {'eigen': true, 'bestätigt': false, 'uhr': false, 'check': false},
    );
    expect((await old.prefs()).sleepPlanOn, isTrue);
    expect(await old.runningProgram(), isNull);
    await old.validateDatabaseSchema();
  });

  test('von jeder Fassung davor kommt dasselbe Schema heraus', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    for (var from = 1; from <= 10; from++) {
      final before = await verifier.schemaAt(from);
      before.rawDatabase.execute('INSERT INTO settings DEFAULT VALUES');
      final old = AppDb(before.newConnection());
      expect((await old.prefs()).sleepPlanOn, isTrue, reason: 'Fassung $from');
      await old.validateDatabaseSchema();
      await old.close();
    }
  });

  test('eigene Zeiten bleiben eigen, Rückgängig nimmt sie mit zurück', () async {
    await db.saveSleepDiary(day, times(day));
    Future<bool> own() async => (await db.dayLog(day)).$2!.timesOwn;
    expect(await own(), isFalse);
    final (_, before) = await db.dayLog(day);
    await db.saveSleepDiary(day, times(day), own: true);
    expect(await own(), isTrue);
    await db.saveSleepDiary(day, times(day), rested: 4);
    expect(await own(), isTrue);
    await db.undoSleep(day, before);
    expect(await own(), isFalse);
  });

  test('die Uhr trägt nie eigene Zeiten ein', () async {
    final SleepTimes(:bedAtMs, :upAtMs) = times(day);
    await db.saveWatchNights([WatchNight(day: day, bedAtMs: bedAtMs, upAtMs: upAtMs, minutes: 500, awakeMin: 10)]);
    expect((await db.dayLog(day)).$2!.timesOwn, isFalse);
    expect(planNight((await db.dayLog(day)).$2!).watch, isTrue);
  });

  test('eigene Zeiten ohne Einschlafdauer: es zählt, was die Uhr gemessen hat', () async {
    Future<List<PraxisReason>> reasons({int? latency}) async {
      for (var back = 0; back < 3; back++) {
        final d = daysBefore(day, back);
        final up = berlin(d, 7, 30).millisecondsSinceEpoch;
        final bed = up - 510 * 60000;
        await db.saveWatchNights([WatchNight(day: d, bedAtMs: bed + 3600000, upAtMs: up, minutes: 270, awakeMin: 40)]);
        await db.saveSleepDiary(
          d,
          SleepTimes(bedAtMs: bed, upAtMs: up, minutes: 510 - (latency ?? 0)),
          latencyMin: latency,
          own: true,
        );
      }
      final nights = await db.sleepBetween(daysBefore(day, 7), day);
      return sleepPraxis(nights: [for (final n in nights) planNight(n)], today: day);
    }

    expect(await reasons(), [PraxisReason.shortNights]);
    // sagt Mika selbst, wie lange er wach lag, gilt seine Rechnung
    expect(await reasons(latency: 20), isEmpty);
  });

  test('die Nacht vor dem Start zählt nicht zur ersten Woche', () async {
    for (var back = 0; back <= 7; back++) {
      await db.saveSleepDiary(daysBefore(day, back), times(daysBefore(day, back)), own: true);
    }
    await start(from: daysBefore(day, 7));
    final weeks = pastWeeks(
      (await db.runningProgram())!,
      await db.sleepBetween(daysBefore(day, 30), day),
      day,
      'Europe/Berlin',
    );
    expect(weeks.single.week.nights, 6);
  });

  test('es läuft höchstens eines, die Untergrenzen bleiben auch gelöscht bekannt', () async {
    final first = await start(floor: 600);
    await expectLater(start(), throwsA(isA<SqliteException>()));
    await db.dropProgram(first);
    expect(await db.runningProgram(), isNull);
    final second = await start();
    expect((await db.runningProgram())!.id, second);
    expect(await db.sleepFloors(), unorderedEquals([600, 540]));

    await db.endProgram(second, day);
    expect(await db.runningProgram(), isNull);
    await db.endProgram(second, null);
    expect((await db.runningProgram())!.ruleList, ['Tagsüber bewegen']);
    await db.setQuiet(second, {'unrested': day});
    expect((await db.runningProgram())!.quietDays, {'unrested': day});
  });

  test('Stand der Kachel, auch in der Nacht auf die Sommerzeit', () async {
    Future<String> stand(DateTime now) async {
      final (:text, :due) = await sleepStatus(db, now: now);
      expect(due, isFalse);
      return text;
    }

    expect(await stand(berlin(day, 9)), 'Nicht angefangen');
    await start(up: 1230);
    expect(await stand(berlin(day, 9)), 'Aufstehen 08:30');
    expect(await stand(berlin('2027-03-27', 23)), 'Aufstehen 09:30');
    await db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(false)));
    expect(await stand(berlin(day, 9)), 'Wann und wie lange');

    final up = berlin(day, 7).millisecondsSinceEpoch;
    await db.saveSleepDiary(day, SleepTimes(bedAtMs: up - 480 * 60000, upAtMs: up, minutes: 432));
    for (final plan in [true, false]) {
      await db.savePrefs(SettingsCompanion(sleepPlanOn: Value(plan)));
      expect(await stand(berlin(day, 9)), 'Letzte Nacht 7\u00a0h\u00a012');
    }
    // ab 04:00 ist es die Nacht davor
    expect(await stand(berlin(daysBefore(day, -1), 3, 59)), 'Letzte Nacht 7\u00a0h\u00a012');
    expect(await stand(berlin(daysBefore(day, -1), 4)), 'Wann und wie lange');
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(false)));
    expect(await stand(berlin(day, 9)), 'Aus');
  });

  test('der Wecker zählt nur, solange die Wecker an sind', () async {
    await start();
    final target = await db
        .into(db.wakeTargets)
        .insertReturning(
          WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: DateTime(2026)),
        );
    await db.saveAlarm(
      AlarmsCompanion(timeMin: const Value(450), weekdays: const Value(127), targetId: Value(target.id)),
    );
    final p = (await db.runningProgram())!;
    Future<int?> alarm() async => (await db.nextMorning(p, await db.prefs(), berlin(day, 20))).alarm;
    expect(await alarm(), 450);
    await db.savePrefs(const SettingsCompanion(wakeOn: Value(false)));
    expect(await alarm(), isNull);
  });

  test('Wecker, die Kotlin auslässt, zählen nicht', () async {
    await start();
    await db
        .into(db.wakeTargets)
        .insert(WakeTargetsCompanion.insert(id: 't', name: 'Zahnbürste', threshold: 0.5, updatedAt: DateTime(2026)));
    for (final min in [450, 470]) {
      await db.saveAlarm(AlarmsCompanion(timeMin: Value(min), weekdays: const Value(127), targetId: const Value('t')));
    }
    final alarms = await db.liveAlarms();
    final evening = berlin(day, 20);
    final waker = FakeWaker()
      ..gone.add((
        alarmId: alarms.firstWhere((a) => a.timeMin == 450).id,
        atMs: berlin(daysBefore(day, -1), 7, 30).millisecondsSinceEpoch,
      ));
    final silent = await silentSlots(waker, alarms, 'Europe/Berlin', evening);
    expect(silent, hasLength(1));
    final p = (await db.runningProgram())!;
    expect((await db.nextMorning(p, await db.prefs(), evening, silent: silent)).alarm, 470);
  });

  group('Wochenrückblick', () {
    const monday = '2026-12-07';

    Future<void> nights(int from, int to, {int up = 8, int hours = 9}) async {
      for (var i = from; i <= to; i++) {
        final d = daysBefore(monday, -i);
        await db.saveSleepDiary(d, times(d, up: up, hours: hours), own: true);
      }
    }

    test('zählt nur die Tage mit Programm', () async {
      await nights(0, 6);
      expect(await reviewSleep(db, monday), isNull);
      final id = await start(from: daysBefore(monday, -2));
      expect(await reviewSleep(db, monday), 'Schlaf: 4 Nächte, an 4 Tagen wie geplant aufgestanden.');
      await db.endProgram(id, daysBefore(monday, -3));
      expect(await reviewSleep(db, monday), 'Schlaf: eine Nacht, an einem Tag wie geplant aufgestanden.');
      expect(await reviewSleep(db, daysBefore(monday, -7)), isNull);
    });

    test('ohne geplantes Aufstehen fehlt der zweite Teil, ausgeschaltet fehlt der Satz', () async {
      await start(from: monday);
      expect(await reviewSleep(db, monday), isNull);
      await nights(0, 1, up: 6, hours: 7);
      expect(await reviewSleep(db, monday), 'Schlaf: eine Nacht.');
      await db.savePrefs(const SettingsCompanion(sleepPlanOn: Value(false)));
      expect(await reviewSleep(db, monday), isNull);
    });
  });
}
