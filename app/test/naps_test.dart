import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/naps.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/sleep_plan.dart';
import 'package:schritt/features/history/history.dart';
import 'package:schritt/features/history/labels.dart' show pdfSleepHeading, sleepWeekText;
import 'package:schritt/features/history/pdf_parts.dart';
import 'package:schritt/features/signs/signs.dart';
import 'package:schritt/features/sleep/labels.dart';
import 'package:schritt/features/sleep/nights_part.dart';
import 'package:schritt/features/sleep/older_nights_screen.dart';
import 'package:schritt/features/sleep/sleep_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/signs.dart' show SignKind;
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/samsung.dart';
import 'package:schritt/watch/watch.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

// ein Dienstag
const day = '2026-12-08';

String back(int n) => daysBefore(day, n);

int ms(DateTime at) => at.millisecondsSinceEpoch;

WatchNight night(String d, {DateTime? from, DateTime? to, int minutes = 420}) => WatchNight(
  day: d,
  bedAtMs: ms(from ?? berlin(daysBefore(d, 1), 23)),
  upAtMs: ms(to ?? berlin(d, 6, 30)),
  minutes: minutes,
  awakeMin: 30,
);

WatchNap nap(String d, {DateTime? from, int minutes = 40, bool inPause = false}) {
  final start = from ?? berlin(d, 13);
  return WatchNap(day: d, startMs: ms(start), endMs: ms(start) + minutes * 60000, minutes: minutes, inPause: inPause);
}

class OneFile implements SamsungSource {
  OneFile(this.file);

  final SamsungFile file;

  @override
  Future<SamsungFile?> pick(SamsungFrom from) async => file;

  @override
  Future<void> stop() async {}
}

SamsungFile spans(List<(DateTime, DateTime)> slept) {
  const sleep = 'com.samsung.health.sleep';
  String utc(DateTime at) => '${at.toUtc().toIso8601String().substring(0, 19).replaceFirst('T', ' ')}.000';
  return (
    sleep: utf8.encode(
      [
        'com.samsung.shealth.sleep,1,14',
        '$sleep.start_time,$sleep.end_time,$sleep.datauuid',
        for (final (i, (from, to)) in slept.indexed) '${utc(from)},${utc(to)},s$i,',
      ].join('\n'),
    ),
    stages: null,
  );
}

void main() {
  late DatedDb db;
  tzdata.initializeTimeZones();
  final now = berlin(day, 9);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(day);
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<void> watched({List<WatchNight> nights = const [], List<WatchNap> naps = const []}) =>
      db.saveWatchSleep(WatchSleep(nights: nights, naps: naps));
  Future<List<NapRow>> rows() => db.select(db.naps).get();
  Future<List<(String, int)>> shown() async => [for (final n in await db.napsBetween('', '9999')) (n.day, n.minutes)];

  group('Uhr', () {
    test('dasselbe noch mal schreibt nichts, länger gemeldet ändert die Zeile', () async {
      await watched(nights: [night(day)], naps: [nap(day)]);
      final first = (await rows()).single;
      await watched(nights: [night(day)], naps: [nap(day)]);
      expect(await rows(), [first]);
      await watched(naps: [nap(day, minutes: 65)]);
      final longer = (await rows()).single;
      expect((longer.id, longer.minutes, longer.endAt), (first.id, 65, berlin(day, 14, 5)));
    });

    test('was in einer Nacht liegt, verschwindet, und kommt wieder, wenn Mika seine Zeiten zurücknimmt', () async {
      await watched(
        nights: [night(day)],
        naps: [nap(day, from: berlin(day, 9))],
      );
      final before = (await db.dayLog(day)).$2;
      await db.saveSleepDiary(
        day,
        SleepTimes(bedAtMs: ms(berlin(back(1), 23)), upAtMs: ms(berlin(day, 10)), minutes: 600),
      );
      expect((await db.sleptBetween(day, day)).single.minutes, 600);
      await db.undoSleep(day, before);
      expect((await db.sleptBetween(day, day)).single.minutes, 460);
      await watched(nights: [night(day, to: berlin(day, 10), minutes: 610)]);
      expect(await shown(), isEmpty);
    });

    test('eine gelöschte Nacht kommt nicht als Nickerchen zurück', () async {
      final early = night(day, to: berlin(day, 2), minutes: 170);
      await watched(nights: [early]);
      await db.restoreSleep(day, null);
      await watched(
        nights: [night(day, from: berlin(day, 5), to: berlin(day, 9), minutes: 230)],
        naps: [nap(day, from: berlin(back(1), 23), minutes: 170)],
      );
      // der zweite Teil war noch nie da, ihn hat Mika nicht gelöscht
      final slept = (await db.sleptBetween(day, day)).single;
      expect((slept.night!.minutes, slept.napped), (230, 0));
    });

    // liest, was bis now geschlafen ist, wie die App beim Öffnen
    Future<void> openedAt(DateTime at, List<(DateTime, DateTime)> slept) => db.saveWatchSleep(
      watchSleep(
        sessions: [
          for (final (from, to) in slept)
            WatchSession(startMs: ms(from), endMs: ms(to), staged: false, awake: const []),
        ],
        timeZone: 'Europe/Berlin',
        dayStartMin: 240,
        firstDay: back(20),
        nowMs: ms(at),
      ),
    );
    final sofa = (berlin(back(1), 19), berlin(back(1), 20));
    final real = (berlin(day, 1), berlin(day, 7));

    test('der Abendschlaf ist die Nacht, bis die echte kommt, dann ein Nickerchen', () async {
      await openedAt(berlin(day, 4, 30), [sofa]);
      final evening = (await db.sleptBetween('', '9999')).single;
      expect((evening.day, evening.night!.minutes, evening.napped), (day, 60, 0));
      for (var i = 0; i < 2; i++) {
        await openedAt(now, [sofa, real]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.day, slept.night!.minutes, slept.napped), (day, 360, 60));
        expect((slept.night!.id, slept.night!.bedAt), (evening.night!.id, real.$1));
        expect((slept.naps.single.startAt, slept.naps.single.endAt), sofa);
      }
      expect(await db.select(db.sleep).get(), hasLength(1));
      expect(await rows(), hasLength(1));
    });

    test('hat Mika den Abendschlaf gelöscht, kommt die echte Nacht trotzdem, er selbst nicht', () async {
      await openedAt(berlin(day, 4, 30), [sofa]);
      await db.restoreSleep(day, null);
      await openedAt(now, [sofa, real]);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.minutes, slept.napped), (360, 0));
      await db.restoreSleep(day, null);
      await openedAt(now, [sofa, real]);
      expect(await db.sleptBetween('', '9999'), isEmpty);
    });

    test('hat Mika ihn geändert, bleibt seine Nacht, und die der Uhr zählt daneben', () async {
      await openedAt(berlin(day, 4, 30), [sofa]);
      final before = (await db.dayLog(day)).$2;
      await db.saveSleepDiary(day, SleepTimes(bedAtMs: ms(sofa.$1), upAtMs: ms(berlin(back(1), 20, 30)), minutes: 90));
      for (var i = 0; i < 2; i++) {
        await openedAt(now, [sofa, real]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.night!.minutes, slept.napped), (90, 360));
      }
      // nimmt er es zurück, tauschen die beiden die Plätze
      await db.undoSleep(day, before);
      await openedAt(now, [sofa, real]);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.minutes, slept.napped), (360, 60));
    });

    test('Mikas Schätzung bleibt neben dem Abendschlaf stehen, erst die echte Nacht ersetzt sie', () async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      for (var i = 0; i < 2; i++) {
        await openedAt(berlin(day, 4, 30), [sofa]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.night!.source, slept.night!.minutes, slept.napped), (SleepSource.manual, 420, 60));
      }
      await openedAt(now, [sofa, real]);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.source, slept.night!.minutes, slept.napped), (SleepSource.watch, 360, 60));
    });

    test('schätzt Mika erst nach dem Abendschlaf, gilt seine Zahl', () async {
      await openedAt(berlin(day, 4, 30), [sofa]);
      Future<(SleepSource, int, int)> shown() async {
        final slept = (await db.sleptBetween('', '9999')).single;
        return (slept.night!.source, slept.night!.minutes, slept.napped);
      }

      final open = (await db.dayLogBefore(day)).draft;
      expect((open.sleepTimed, open.sleepMin), (false, null));
      await db.saveDayLog(day, const DayLogDraft(mood: 3));
      expect(await shown(), (SleepSource.watch, 60, 0));
      final before = await db.saveDayLog(day, const DayLogDraft(mood: 3, sleepMin: 420));
      expect(await shown(), (SleepSource.manual, 420, 60));
      await openedAt(berlin(day, 5, 30), [sofa]);
      expect(await shown(), (SleepSource.manual, 420, 60));
      await db.restoreDayLog(day, before);
      for (var i = 0; i < 2; i++) {
        expect(await shown(), (SleepSource.watch, 60, 0));
        await openedAt(berlin(day, 5, 30), [sofa]);
      }
      await openedAt(now, [sofa, real]);
      expect(await shown(), (SleepSource.watch, 360, 60));
    });

    test('meldet die Uhr später nur einen kürzeren Schlaf daneben, bleibt die Nacht', () async {
      Future<(int, int)> after(WatchNight reported) async {
        await watched(nights: [reported]);
        final slept = (await db.sleptBetween(day, day)).single;
        return (slept.night!.minutes, slept.napped);
      }

      await db.saveOldSleep((nights: [night(day)], naps: []));
      final morning = night(day, from: berlin(day, 8), to: berlin(day, 9), minutes: 50);
      expect(await after(morning), (420, 50));
      expect(await after(morning), (420, 50));
      // dieselbe Nacht darf kürzer werden
      expect(await after(night(day, to: berlin(day, 5), minutes: 330)), (330, 50));
      expect(await after(night(day, from: berlin(day, 9, 30), to: berlin(day, 16), minutes: 360)), (360, 380));
    });

    test('verdrängt die Uhr eine Nacht aus der Datei mit einer längeren, wird die alte ein Nickerchen', () async {
      final early = (berlin(back(1), 23), berlin(day, 3));
      final late = (berlin(day, 6), berlin(day, 11));
      final file = OneFile(spans([early]));
      Future<OldSleep> missing() async =>
          (await readOldNights(db, file, SamsungFrom.folder, now: berlin(day, 12)))!.missing;
      await db.saveOldSleep(await missing());
      for (var i = 0; i < 2; i++) {
        await openedAt(berlin(day, 12), [late]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.night!.minutes, slept.napped), (300, 240));
      }
      final again = await missing();
      expect([...again.nights, ...again.naps], isEmpty);
      // meldet die Uhr beide, bleibt es dabei
      await openedAt(berlin(day, 12), [early, late]);
      expect((await rows()).single.minutes, 240);
    });

    test('auch ein früher Abend aus mehreren Teilen lässt Mikas Schätzung stehen', () async {
      final parts = [
        (berlin(back(1), 18, 10), berlin(back(1), 18, 50)),
        (berlin(back(1), 19, 50), berlin(back(1), 21, 30)),
      ];
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await openedAt(berlin(day, 4, 30), parts);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.source, slept.night!.minutes, slept.napped), (SleepSource.manual, 420, 140));
      // und andersherum
      await db.delete(db.sleep).go();
      await db.delete(db.naps).go();
      await openedAt(berlin(day, 4, 30), parts);
      expect((await db.dayLogBefore(day)).draft.sleepTimed, isFalse);
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await openedAt(berlin(day, 4, 30), parts);
      final guessed = (await db.sleptBetween('', '9999')).single;
      expect((guessed.night!.minutes, guessed.napped), (420, 140));
    });

    test('ein weggenommener Abendschlaf kommt nicht als Nacht zurück, wenn Mika seine Schätzung löscht', () async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await openedAt(berlin(day, 4, 30), [sofa]);
      await db.dropNap((await rows()).single);
      await db.saveDayLog(day, const DayLogDraft());
      for (var i = 0; i < 2; i++) {
        await openedAt(berlin(day, 5), [sofa]);
        expect(await db.sleptBetween('', '9999'), isEmpty);
      }
      await openedAt(now, [sofa, real]);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.minutes, slept.napped), (360, 0));
    });

    test('eine kurze echte Nacht geht dem längeren Abendschlaf vor', () async {
      final long = (berlin(back(1), 19), berlin(back(1), 21, 30));
      await openedAt(berlin(day, 4, 30), [long]);
      await openedAt(now, [long, (berlin(day, 5), berlin(day, 6))]);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.minutes, slept.napped), (60, 150));
    });

    group('nur das Weggenommene fehlt', () {
      Future<void> dropped(DateTime at, List<(DateTime, DateTime)> slept) async {
        await openedAt(at, slept);
        await db.dropNap((await db.napsBetween(day, day)).single);
      }

      test('mittags', () async {
        final first = (berlin(day, 13), berlin(day, 13, 30));
        await dropped(berlin(day, 14), [first]);
        for (var i = 0; i < 2; i++) {
          await openedAt(berlin(day, 17), [first, (berlin(day, 15), berlin(day, 16, 30))]);
          expect(await shown(), [(day, 90)]);
        }
      });

      test('morgens nach der Nacht', () async {
        final whole = (berlin(back(1), 20), berlin(day, 4));
        final first = (berlin(day, 6, 30), berlin(day, 7));
        await dropped(berlin(day, 7, 30), [whole, first]);
        await openedAt(berlin(day, 12), [whole, first, (berlin(day, 8, 30), berlin(day, 10))]);
        expect(await shown(), [(day, 90)]);
      });

      test('abends neben der Schätzung', () async {
        await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
        final first = (berlin(back(1), 18), berlin(back(1), 18, 30));
        await dropped(berlin(day, 4, 30), [first]);
        await openedAt(berlin(day, 5), [first, (berlin(back(1), 19), berlin(back(1), 19, 50))]);
        expect(await shown(), [(day, 50)]);
      });
    });

    group('in der Pause', () {
      final early = (berlin(day, 1), berlin(day, 9, 30));
      final between = (berlin(day, 10, 15), berlin(day, 10, 45));
      final late = (berlin(day, 11, 15), berlin(day, 15));
      final noon = berlin(day, 16);

      test('zählt es dazu, die Pause steht in der Nacht als wach', () async {
        await openedAt(noon, [early, between, late]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.night!.minutes, slept.night!.awakeMin, slept.napped), (735, 105, 30));
        final row = (await rows()).single;
        await openedAt(noon, [early, between, late]);
        expect((await rows()).single, row);
      });

      test('meldet die Uhr die Pause später als Schlaf, zählt es nicht mehr', () async {
        await openedAt(noon, [early, between, late]);
        await openedAt(noon, [(early.$1, late.$2)]);
        final slept = (await db.sleptBetween('', '9999')).single;
        expect((slept.night!.minutes, slept.napped), (840, 0));
      });

      test('trägt Mika weniger wach ein, steckt es schon in seiner Nacht', () async {
        await openedAt(noon, [early, between, late]);
        for (final (awake, napped) in [(105, 30), (10, 0)]) {
          await db.saveSleepDiary(
            day,
            SleepTimes(bedAtMs: ms(early.$1), upAtMs: ms(late.$2), minutes: 840 - awake),
            awakeMin: awake,
          );
          expect((await db.sleptBetween('', '9999')).single.napped, napped, reason: '$awake');
        }
      });

      test('von zweien in der Pause zählt die Summe gegen Mikas wache Zeit', () async {
        final two = [
          for (final m in [0, 45]) (berlin(day, 10, m), berlin(day, 10, m + 20)),
        ];
        await openedAt(noon, [early, ...two, late]);
        for (final (awake, napped) in [(40, 40), (30, 0)]) {
          await db.saveSleepDiary(
            day,
            SleepTimes(bedAtMs: ms(early.$1), upAtMs: ms(late.$2), minutes: 840 - awake),
            awakeMin: awake,
          );
          expect((await db.sleptBetween('', '9999')).single.napped, napped, reason: '$awake');
        }
      });

      test('auch aus der Datei, wenn die Nacht schon dasteht', () async {
        await openedAt(noon, [early, between, late]);
        await db.delete(db.naps).go();
        final file = OneFile(spans([early, between, late]));
        final found = (await readOldNights(db, file, SamsungFrom.folder, now: noon))!.missing;
        expect((found.nights.length, found.naps.single.minutes), (0, 30));
        await db.saveOldSleep(found);
        expect((await db.sleptBetween('', '9999')).single.napped, 30);
      });
    });

    test('„Zählt nicht“ bleibt, auch wenn es länger wird; Rückgängig holt es zurück', () async {
      await watched(naps: [nap(day)]);
      final ids = await db.dropNap((await rows()).single);
      await watched(naps: [nap(day, minutes: 90)]);
      expect((await rows()).single.minutes, 40);
      expect(await shown(), isEmpty);
      await db.restoreNaps(ids);
      expect(await shown(), [(day, 40)]);
    });

    test('zwei wachsen zusammen: eins steht da, und weggenommen kommt das andere nicht hervor', () async {
      final two = [nap(day), nap(day, from: berlin(day, 16, 30), minutes: 30)];
      await watched(naps: two);
      expect(await shown(), [(day, 40), (day, 30)]);
      await watched(naps: [nap(day, minutes: 240)]);
      await watched(naps: [nap(day, minutes: 240)]);
      expect(await shown(), [(day, 240)]);
      final ids = await db.dropNap((await db.napsBetween(day, day)).single);
      expect(await shown(), isEmpty);
      expect(ids, hasLength(2));
    });

    test('nach einer Reise steht dasselbe Nickerchen nicht an zwei Tagen', () async {
      await watched(naps: [nap(back(1))]);
      await watched(naps: [nap(day, from: berlin(back(1), 13))]);
      expect(await shown(), [(back(1), 40)]);
    });

    test('die App holt beides aus Health Connect', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (_) async => null,
      );
      await db.savePrefs(const SettingsCompanion(watchOn: Value(true)));
      WatchSession slept(DateTime from, DateTime to) =>
          WatchSession(startMs: ms(from), endMs: ms(to), staged: false, awake: const []);
      final health = FakeHealth()
        ..sleeps = [slept(berlin(back(1), 23), berlin(day, 6)), slept(berlin(back(1), 14), berlin(back(1), 14, 45))];
      await Watch(db, health, now: () => now).refresh();
      expect(
        [for (final s in await db.sleptBetween('', '9999')) (s.day, s.night?.minutes, s.napped)],
        [(back(1), null, 45), (day, 420, 0)],
      );
    });
  });

  group('Datei', () {
    final source = OneFile(
      spans([
        for (final n in [1, 2, 3]) (berlin(back(n + 1), 23), berlin(back(n), 6)),
        for (final n in [1, 2, 3]) (berlin(back(n), 13), berlin(back(n), 13, 40)),
      ]),
    );
    Future<OldNights> read() async => (await readOldNights(db, source, SamsungFrom.folder, now: now))!;

    test('auch an Tagen mit Nacht, aber nichts doppelt und nichts Weggenommenes', () async {
      await watched(
        nights: [night(back(1))],
        naps: [nap(back(2), from: berlin(back(2), 13, 20))],
      );
      await db.dropNap((await rows()).single);
      final found = await read();
      expect(found.all, 6);
      expect([for (final n in found.missing.nights) n.day], [back(3), back(2)]);
      expect([for (final n in found.missing.naps) n.day], [back(3), back(1)]);
      final added = await db.saveOldSleep(found.missing);
      expect((added.nights.length, added.naps.length), (2, 2));
      final again = (await read()).missing;
      expect([...again.nights, ...again.naps], isEmpty);
      expect(await shown(), [(back(3), 40), (back(1), 40)]);
    });

    test('neben Mikas eigener Nacht zählt die aus der Datei als Nickerchen, neben einer gelöschten nicht', () async {
      SleepTimes evening(int n) =>
          SleepTimes(bedAtMs: ms(berlin(back(n + 1), 19)), upAtMs: ms(berlin(back(n + 1), 21)), minutes: 120);
      await db.saveSleepDiary(back(1), evening(1));
      await db.saveSleepDiary(back(2), evening(2));
      await db.restoreSleep(back(2), null);
      // überschneidet sich, ist also dieselbe
      await db.saveSleepDiary(
        back(3),
        SleepTimes(bedAtMs: ms(berlin(back(3), 1)), upAtMs: ms(berlin(back(3), 5)), minutes: 240),
      );
      final found = (await read()).missing;
      expect(found.nights, isEmpty);
      expect(
        [for (final n in found.naps) (n.day, n.minutes)],
        [(back(3), 40), (back(2), 40), (back(1), 420), (back(1), 40)],
      );
      await db.saveOldSleep(found);
      final slept = (await db.sleptBetween(back(1), back(1))).single;
      expect((slept.night!.minutes, slept.napped), (120, 460));
      expect((await read()).missing.naps, isEmpty);
    });

    test('steht nur der Abendschlaf der Uhr da, wird die Nacht aus der Datei die Nacht', () async {
      await watched(
        nights: [night(day, from: berlin(back(1), 19), to: berlin(back(1), 20), minutes: 60)],
      );
      final file = OneFile(spans([(berlin(back(1), 23), berlin(day, 6))]));
      Future<OldSleep> missing() async => (await readOldNights(db, file, SamsungFrom.folder, now: now))!.missing;
      final found = await missing();
      expect((found.nights.single.day, found.naps.length), (day, 0));
      await db.saveOldSleep(found);
      final slept = (await db.sleptBetween('', '9999')).single;
      expect((slept.night!.minutes, slept.napped), (420, 60));
      expect((await db.dayLogBefore(day)).draft.sleepTimed, isTrue);
      final again = await missing();
      expect([...again.nights, ...again.naps], isEmpty);
    });

    test('der Abendschlaf aus der Datei kommt neben Mikas Schätzung als Nickerchen dazu', () async {
      await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
      await db.saveDayLog(back(1), const DayLogDraft(sleepMin: 420));
      final evening = OneFile(
        spans([(berlin(back(2), 23), berlin(back(1), 6)), (berlin(back(1), 19), berlin(back(1), 20))]),
      );
      final found = (await readOldNights(db, evening, SamsungFrom.folder, now: now))!.missing;
      expect(found.nights, isEmpty);
      expect([for (final n in found.naps) (n.day, n.minutes)], [(day, 60)]);
    });

    test('scheitert ein Nickerchen, steht auch keine Nacht da', () async {
      final found = await read();
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON naps BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(db.saveOldSleep(found.missing), throwsA(anything));
      expect(await db.select(db.sleep).get(), isEmpty);
    });

    test('die Sätze dazu', () {
      final n = night('2019-06-04'), p = nap('2019-05-30');
      expect(
        oldFound((nights: List.filled(400, n), naps: List.filled(80, nap('2019-07-01')))),
        '400 Nächte und 80 Nickerchen seit Juni 2019 gefunden, die noch fehlen.',
      );
      expect(
        oldFound((nights: [n], naps: [p])),
        'Eine Nacht und ein Nickerchen seit Mai 2019 gefunden, die noch fehlen.',
      );
      expect(oldFound((nights: [], naps: [p])), 'Ein Nickerchen vom 30.\u00a0Mai 2019 fehlt noch.');
      expect(oldFound((nights: [], naps: [p, p])), '2 Nickerchen seit Mai 2019 gefunden, die noch fehlen.');
      expect(oldSaved((nights: [n, n], naps: [p])), '2 Nächte und ein Nickerchen eingetragen.');
      expect(oldSaved((nights: [], naps: [p])), 'Ein Nickerchen eingetragen.');
    });
  });

  group('Wo es zählt', () {
    // zwanzig Nächte zu 7 Stunden, jeden Tag eine Stunde Mittagsschlaf, dazu ein Tag nur mit Nickerchen
    Future<void> weeks() async {
      await db.setGoal(1, back(25));
      await watched(
        nights: [for (var n = 1; n <= 20; n++) night(back(n))],
        naps: [for (var n = 1; n <= 21; n++) nap(back(n), minutes: 60)],
      );
    }

    test('Verlauf, Wochen und PDF rechnen mit der Summe, der Tag ohne Nacht fehlt', () async {
      await weeks();
      final input = (await statsInput(db, day, back(25)))!;
      expect(input.sleep, hasLength(20));
      expect({for (final s in input.sleep) s.minutes}, {480});
      final h = (await loadHistory(db, day, HistoryRange.month))!;
      expect({for (final w in h.stats.sleepWeeks) ?w.minutes}, {480});
      expect((h.sleep.length, h.napped.length), (20, 20));
      final shown = await loadPdfData(db, PdfTemplate.psychiatry, back(25), back(1), today: day, diagnoses: false);
      expect((shown.watched, shown.napped), (true, true));
      expect({for (final row in psychSleepRows(shown)) row[1]}, {'8\u00a0h'});
      expect(pdfSleepHeading(6, watched: true, napped: true), 'Schlaf, letzte 6 Wochen, teils Uhr, mit Nickerchen');
      expect(sleepWeekText(480, thisWeek: true, napped: true), 'Im Schnitt diese Woche: 8\u00a0h mit Nickerchen.');
    });

    test('ohne Nickerchen steht nirgends „mit Nickerchen“', () async {
      await db.setGoal(1, back(25));
      await watched(nights: [night(back(1)), night(back(2))], naps: [nap(back(5))]);
      final h = (await loadHistory(db, day, HistoryRange.month))!;
      expect(h.napped, isEmpty);
      final shown = await loadPdfData(db, PdfTemplate.psychiatry, back(25), back(1), today: day, diagnoses: false);
      expect(shown.napped, isFalse);
    });

    test('Warnzeichen: mit Mittagsschlaf reicht es, und weggenommen meldet es sich', () async {
      await db.savePrefs(const SettingsCompanion(signsOn: Value(true)));
      await weeks();
      await db.saveSign(kind: SignKind.sleepShort, bound: 450, days: 3, today: back(20));
      final hints = SignsHints(db);
      expect(await hints.load(day, comeback: false), isNull);
      for (final n in await db.napsBetween('', '9999')) {
        await db.dropNap(n);
      }
      expect((await hints.load(day, comeback: false))!.ids, hasLength(1));
    });

    test('Abend-Check, Kachel und Schlafprogramm sehen nur die Nacht', () async {
      await watched(
        nights: [night(day)],
        naps: [nap(day, from: berlin(day, 8), minutes: 60)],
      );
      final slept = (await db.dayLog(day)).$2!;
      expect(slept.minutes, 420);
      expect(planNight(slept).slept, 420);
      expect((await sleepStatus(db, now: now)).text, '$lastNightHeading 7\u00a0h');
      expect(await db.traces(''), isEmpty);
    });
  });

  group('Seite', () {
    Future<T> run<T>(WidgetTester tester, Future<T> Function() ask) async => (await tester.runAsync(ask)) as T;

    Future<void> calm(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> tap(WidgetTester tester, Finder there) async {
      await tester.ensureVisible(there);
      await tester.pumpAndSettle();
      await tester.tap(there);
      await calm(tester);
    }

    Future<void> open(
      WidgetTester tester, {
      Brightness look = Brightness.light,
      double scale = 1,
      Size size = const Size(412, 2300),
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('de')],
          builder: (context, page) => RepaintBoundary(
            key: pictureFrame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: AndroidScaler(scale)),
              child: page!,
            ),
          ),
          home: SleepScreen(db: db, onWake: () {}, now: () => now),
        ),
      );
      await settled(tester, db);
      await settled(tester, db);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }

    // heute und gestern mit Nickerchen, vorgestern nur eins, davor eine Nacht ohne
    Future<void> few() => watched(
      nights: [night(day), night(back(1)), night(back(3))],
      naps: [
        nap(day, from: berlin(back(1), 19)),
        nap(back(1)),
        nap(back(2), minutes: 80),
      ],
    );

    testWidgets('oben die Nacht, darunter die Summe, in der Liste „davon“, der Schnitt sagt es einmal', (tester) async {
      await run(tester, few);
      await open(tester);
      expect(find.text('Dazu 40\u00a0min Nickerchen, zusammen 7\u00a0h\u00a040'), findsOneWidget);
      expect(find.textContaining('davon 40\u00a0min Nickerchen'), findsNWidgets(2));
      expect(find.text('Nur Nickerchen'), findsOneWidget);
      expect(find.text('1\u00a0h\u00a020'), findsOneWidget);
      // (460 + 460 + 420) / 3
      expect(find.text('Im Schnitt 7\u00a0h\u00a027 mit Nickerchen'), findsOneWidget);
      expect(find.textContaining('Aus 3 Nächten.'), findsOneWidget);
      await close(tester);
    });

    testWidgets('antippen, „Zählt nicht“, Rückgängig; ohne Nickerchen geht gleich die Nacht auf', (tester) async {
      await run(tester, few);
      await open(tester);
      await tap(tester, find.text(seeNaps));
      expect(find.widgetWithText(BottomSheet, nightTo(day, day)), findsOneWidget);
      expect(find.textContaining('am Abend davor'), findsOneWidget);
      await tap(tester, find.text(notCounted));
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text(napDropped), findsOneWidget);
      expect(find.text(seeNaps), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text(seeNaps), findsOneWidget);

      await tap(tester, find.byKey(ValueKey(back(2))));
      expect(find.text(noNightThere), findsOneWidget);
      await tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.text(addNight)));
      expect(find.text('Speichern'), findsOneWidget);
      await tester.tapAt(const Offset(200, 20));
      await calm(tester);
      await tap(tester, find.byKey(ValueKey(back(3))));
      expect(find.text(napsHeading), findsNothing);
      expect(find.text('Eintrag löschen'), findsOneWidget);
      await close(tester);
    });

    testWidgets('scheitert „Zählt nicht“, bleibt das Blatt mit einem Satz stehen', (tester) async {
      await run(tester, few);
      await open(tester);
      await run(
        tester,
        () => db.customStatement("CREATE TRIGGER zu BEFORE UPDATE ON naps BEGIN SELECT RAISE(ABORT, 'zu'); END"),
      );
      await tap(tester, find.text(seeNaps));
      await tap(tester, find.text(notCounted));
      expect(find.text(notSaved), findsOneWidget);
      await run(tester, () => db.customStatement('DROP TRIGGER zu'));
      await tap(tester, find.text(notCounted));
      expect(find.byType(BottomSheet), findsNothing);
      await close(tester);
    });

    testWidgets('ältere Nächte: ein Monat nur mit Nickerchen, einer mit beidem', (tester) async {
      await run(
        tester,
        () => watched(nights: [night('2026-10-05'), night('2026-10-06')], naps: [nap('2026-10-05'), nap('2026-09-01')]),
      );
      await open(tester);
      await tap(tester, find.text(seeOlder));
      expect(find.byType(OlderNightsScreen), findsOneWidget);
      expect(find.text('Im Schnitt 7\u00a0h\u00a020 mit Nickerchen, 2 Nächte'), findsOneWidget);
      // im Kopf und in der Zeile
      expect(find.text('Nur Nickerchen'), findsNWidgets(2));
      expect(find.byType(NightRow), findsNWidgets(3));
      await close(tester);
    });

    for (final (kind, look, scale, width) in [
      ('hell', Brightness.light, 1.0, 412.0),
      ('dunkel', Brightness.dark, 1.0, 360.0),
      ('200', Brightness.light, 2.0, 360.0),
    ]) {
      testWidgets('Tippflächen, Kontrast, Namen für TalkBack: $kind', (tester) async {
        final semantics = tester.ensureSemantics();
        Future<void> check(String name) async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          await takePicture(tester, 'nap_${name}_$kind');
        }

        await run(tester, few);
        await open(tester, look: look, scale: scale, size: Size(width, scale > 1 ? 3400 : 1900));
        await check('seite');
        expect(find.bySemanticsLabel(RegExp('Nur Nickerchen, 1\u00a0h\u00a020, ansehen\$')), findsOneWidget);
        tester.view.physicalSize = Size(width, 892);
        await tester.pumpAndSettle();
        await tap(tester, find.text(seeNaps));
        await check('blatt');
        await tester.tapAt(const Offset(200, 20));
        await calm(tester);
        await run(tester, () => db.restoreSleep(day, null));
        await settled(tester, db);
        await settled(tester, db);
        // sonst liegen die Chips halb unter der Leiste
        tester.view.physicalSize = Size(width, scale > 1 ? 3400 : 1900);
        await tester.pumpAndSettle();
        expect(find.text('Nur Nickerchen, 40\u00a0min'), findsWidgets);
        await check('ohne_nacht');
        semantics.dispose();
        await close(tester);
      });
    }
  });
}
