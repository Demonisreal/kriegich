import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/naps.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/watch/samsung.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';

typedef Span = (DateTime, DateTime);

const day = '2026-12-08';
const runs = 500;

bool overlap(Span a, Span b) => a.$1.isBefore(b.$2) && b.$1.isBefore(a.$2);

int length(Span s) => s.$2.difference(s.$1).inMinutes;

class OneFile implements SamsungSource {
  OneFile(this.slept);

  final List<Span> slept;

  @override
  Future<SamsungFile?> pick(SamsungFrom from) async {
    const sleep = 'com.samsung.health.sleep';
    String utc(DateTime at) => '${at.toUtc().toIso8601String().substring(0, 19).replaceFirst('T', ' ')}.000';
    final lines = [
      'com.samsung.shealth.sleep,1,14',
      '$sleep.start_time,$sleep.end_time,$sleep.datauuid',
      for (final (i, (from, to)) in slept.indexed) '${utc(from)},${utc(to)},s$i,',
    ];
    return (sleep: utf8.encode(lines.join('\n')), stages: null);
  }

  @override
  Future<void> stop() async {}
}

void main() {
  tzdata.initializeTimeZones();
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  // die Sommerzeit liegt weit weg, Berlin ist hier immer UTC+1
  int hour(DateTime at) => at.toUtc().add(const Duration(hours: 1)).hour;
  bool byDay(Span s) => hour(s.$1) >= 10 && hour(s.$1) < 20 && length(s) < 180;
  bool evening(Span s) =>
      (hour(s.$1) == 18 || hour(s.$1) == 19) && length(s) < 300 && hour(s.$2) >= 18 && hour(s.$2) < 23;

  test('in jeder Reihenfolge gilt Mikas Angabe, nichts zählt doppelt, noch mal lesen ändert nichts', () async {
    final db = await dbOn(day);
    addTearDown(db.close);
    await db.savePrefs(const SettingsCompanion(sleepOn: Value(true)));
    final seen = <String, int>{};

    for (var seed = 0; seed < runs; seed++) {
      await db.delete(db.sleep).go();
      await db.delete(db.naps).go();
      final dice = Random(seed);
      final story = <String>[];
      final slept = <Span>[];
      var at = berlin(daysBefore(day, 2), 18, dice.nextInt(12) * 10);
      while (at.isBefore(berlin(day, 16))) {
        final long = dice.nextInt(3) == 0;
        final to = at.add(Duration(minutes: long ? 180 + dice.nextInt(30) * 10 : 20 + dice.nextInt(16) * 10));
        slept.add((at, to));
        at = to.add(Duration(minutes: 10 + dice.nextInt(dice.nextBool() ? 15 : 60) * 10));
        // sonst träfe es den frühen Abend zu selten
        if (hour(at) >= 12 && hour(at) < 18 && dice.nextInt(4) > 0) {
          at = at.add(Duration(minutes: (18 - hour(at)) * 60 + dice.nextInt(6) * 10));
        }
      }
      // jeder Quelle fehlt etwas anderes
      final ofWatch = [
        for (final s in slept)
          if (dice.nextInt(5) > 0) s,
      ];
      final ofFile = [
        for (final s in slept)
          if (dice.nextInt(5) > 0) s,
      ];
      final dropped = <Span>[];
      var now = berlin(daysBefore(day, 1), 5);
      String told() => 'Startwert $seed\n${slept.join('\n')}\n${story.join('\n')}';

      Future<void> read(bool file) async {
        final till = now;
        if (file) {
          final source = OneFile([
            for (final s in ofFile)
              if (!s.$2.isAfter(till)) s,
          ]);
          if (source.slept.isEmpty) return;
          await db.saveOldSleep((await readOldNights(db, source, SamsungFrom.folder, now: till))!.missing);
        } else {
          await db.saveWatchSleep(
            watchSleep(
              sessions: [
                for (final (from, to) in ofWatch)
                  if (!to.isAfter(till))
                    WatchSession(
                      startMs: from.millisecondsSinceEpoch,
                      endMs: to.millisecondsSinceEpoch,
                      staged: false,
                      awake: const [],
                    ),
              ],
              timeZone: 'Europe/Berlin',
              dayStartMin: 240,
              firstDay: daysBefore(day, 20),
              nowMs: till.millisecondsSinceEpoch,
            ),
          );
        }
      }

      Future<(List<SleepRow>, List<NapRow>)> stored() async =>
          (await db.select(db.sleep).get(), await db.select(db.naps).get());

      for (var step = 0; step < 10; step++) {
        now = now.add(Duration(minutes: dice.nextInt(8) * 60));
        final on = daysBefore(day, dice.nextInt(2));
        final before = {
          for (final s in await db.sleptBetween('', '9999'))
            if (s.night?.source == SleepSource.manual) s.day: s.night!.minutes,
        };
        final what = ['Uhr', 'Uhr', 'Datei', 'Abend-Check', 'Abend-Check leer', 'Zählt nicht'][dice.nextInt(6)];
        story.add('$now $what $on');
        switch (what) {
          case 'Uhr' || 'Datei':
            await read(what == 'Datei');
            final (nights, naps) = await stored();
            await read(what == 'Datei');
            final (sameNights, sameNaps) = await stored();
            expect(sameNights, nights, reason: told());
            expect(sameNaps, naps, reason: told());
          case 'Zählt nicht':
            final shown = await db.napsBetween('', '9999');
            if (shown.isEmpty) continue;
            final nap = shown[dice.nextInt(shown.length)];
            await db.dropNap(nap);
            dropped.add((nap.startAt, nap.endAt));
          default:
            final open = (await db.dayLogBefore(on)).draft;
            if (open.sleepTimed) continue;
            await db.saveDayLog(on, what == 'Abend-Check' ? const DayLogDraft(sleepMin: 420) : const DayLogDraft());
            before.remove(on);
        }
        seen[what] = (seen[what] ?? 0) + 1;

        final days = await db.sleptBetween('', '9999');
        for (final MapEntry(key: guessed, value: minutes) in before.entries) {
          final night = days.where((s) => s.day == guessed).firstOrNull?.night;
          expect(night, isNotNull, reason: told());
          if (night!.source == SleepSource.manual) {
            expect(night.minutes, minutes, reason: told());
          } else {
            expect(evening((night.bedAt!, night.upAt!)), isFalse, reason: told());
          }
        }
        final counted = <Span>[];
        for (final SleptDay(:night, :naps, day: of) in days) {
          final timed = [
            if (night?.bedAt != null) (night!.bedAt!, night.upAt!),
            for (final n in naps) (n.startAt, n.endAt),
          ];
          final known = [
            for (final s in slept)
              if (timed.any((t) => overlap(s, t))) s,
          ];
          final sum = (night?.bedAt == null ? 0 : night!.minutes) + naps.fold(0, (sum, n) => sum + n.minutes);
          expect(sum, lessThanOrEqualTo(known.fold<int>(0, (sum, s) => sum + length(s))), reason: '$of\n${told()}');
          expect(counted.where(known.contains), isEmpty, reason: '$of an zwei Tagen\n${told()}');
          counted.addAll(known);
          // was nachts lag, steckt schon in Mikas Zahl
          if (night?.source == SleepSource.manual) {
            expect(
              naps.where((n) => !byDay((n.startAt, n.endAt)) && !evening((n.startAt, n.endAt))),
              isEmpty,
              reason: '$of neben der Schätzung\n${told()}',
            );
          }
          expect(
            [
              for (final n in naps) (n.startAt, n.endAt),
              if (night?.bedAt != null && evening((night!.bedAt!, night.upAt!))) (night.bedAt!, night.upAt!),
            ].where((t) => dropped.any((d) => overlap(d, t))),
            isEmpty,
            reason: '$of weggenommen\n${told()}',
          );
        }
      }
    }
    expect(seen.values.every((n) => n > runs ~/ 4), isTrue, reason: '$seen');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
