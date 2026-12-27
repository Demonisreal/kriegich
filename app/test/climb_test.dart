import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/climb.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/key.dart' show dropReadTimes;
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/climb/climb.dart';
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/walks.dart' show NewWalk;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

final mountains = readMountains(File('assets/peaks/peaks.json').readAsStringSync());

// 1399 m nach Norden, also 2000 Schritte und 80 Höhenmeter
const _line = '[[[51.0,9.5],[51.01259,9.5]]]';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn('2027-01-12');
    await db.savePrefs(const SettingsCompanion(climbOn: Value(true), timeZone: Value('Europe/Berlin')));
  });
  tearDown(() => db.close());
  setUp(() {
    final kept = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final entry = call.arguments as Map;
        if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
        if (call.method == 'delete') kept.remove(entry['key']);
        return call.method == 'read' ? kept[entry['key']] : null;
      },
    );
  });

  List<Peak> peaks() => [for (final m in mountains) m.peak];

  Future<void> walk(String id, DateTime at) =>
      db.addWalk(id, NewWalk(startedMs: at.millisecondsSinceEpoch, line: _line));

  Future<List<(String, int)>> days() async => [for (final d in (await db.climbBook()).days) (d.day, d.count)];

  group('Bergdaten', () {
    test('alle Punkt für Punkt', () {
      final fixed = jsonDecode(File('../crates/domain/fixtures/climb/berge.json').readAsStringSync()) as List;
      expect([
        for (final m in mountains)
          [
            m.id,
            [for (final s in m.stages) s.height],
          ],
      ], fixed);
    });

    test('jede Etappe zwischen Tal und Gipfel weiß, wie man dort steht', () {
      for (final m in mountains) {
        expect(m.stages.last.name, 'Gipfel', reason: m.id);
        for (final (i, s) in m.stages.indexed) {
          // Klamm, Tor und Basislager brauchen schon im Tal einen Artikel
          final named = i > 0
              ? i < m.stages.length - 1
              : const ['zugspitze', 'kilimandscharo', 'denali', 'k2'].contains(m.id);
          expect(s.at != null, named, reason: '${m.id}, ${s.name}');
        }
        expect(
          [m.to.split(' ').first, m.on.split(' ').first],
          [
            isIn(['Zum', 'Zur']),
            'auf',
          ],
          reason: m.id,
        );
      }
      expect({for (final m in mountains) m.id}, containsAll(firstPeaks));
    });

    test('jedes eingetragene Foto liegt da, keins liegt ohne Eintrag', () {
      final named = {
        for (final m in mountains)
          for (final s in m.stages) ...[?s.photo?.file, ?s.halfway?.file],
      };
      final there = [
        for (final f in Directory('assets/peaks').listSync())
          if (f.path.endsWith('.webp')) f.uri.pathSegments.last,
      ];
      expect(there.toSet(), named);
    });
  });

  test('Kleineres und Gleiches schreibt nicht, auch nicht updated_at', () async {
    await db.saveClimbDays(const [TallyDay(day: '2027-01-10', count: 3000), TallyDay(day: '2027-01-11', count: 900)]);
    final old = DateTime.utc(2027, 1, 11);
    await db.update(db.climbDays).write(ClimbDaysCompanion(updatedAt: Value(old)));
    await db.saveClimbDays(const [TallyDay(day: '2027-01-10', count: 2999), TallyDay(day: '2027-01-11', count: 1200)]);
    expect(await days(), [('2027-01-10', 3000), ('2027-01-11', 1200)]);
    final rows = await db.select(db.climbDays).get();
    expect([for (final r in rows) r.updatedAt.isAtSameMomentAs(old)], [true, false]);
  });

  test('zehn Wochen zu, und kein gemerkter Weg fehlt', () async {
    await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12');
    for (var week = 0; week < 10; week++) {
      await walk('w$week', DateTime.utc(2027, 1, 13 + 7 * week, 14));
    }
    await db.countWalks(firstPick: '2027-01-12', today: '2027-03-31');
    expect((await days()).length, 10);
    expect((await days()).first, ('2027-01-13', 2000));
    // climbSpan allein reicht dafür nicht, ohne Lesestand gibt es nur 30 Tage her
    expect(climbSpan(today: '2027-03-31', firstPick: '2027-01-12')!.from, '2027-03-02');
  });

  Future<void> count([String today = '2027-01-12']) => db.countWalks(firstPick: '2027-01-12', today: today);

  test('gezählt wird ab Mitternacht am Tag der ersten Wahl, nichts davor', () async {
    await db.choosePeak(peaks(), 'brocken', today: '2027-01-12');
    await walk('am Abend davor', DateTime.utc(2027, 1, 11, 22, 30));
    await walk('kurz nach zwölf', DateTime.utc(2027, 1, 11, 23, 30));
    await count();
    expect(await days(), [('2027-01-12', 2000)]);
  });

  group('Tage aus einer Fassung, die vor der Wahl mitzählte,', () {
    final now = DateTime.utc(2027, 1, 13, 14);
    const old = [
      TallyDay(day: '2027-01-08', count: 6000), TallyDay(day: '2027-01-09', count: 6000), //
      TallyDay(day: '2027-01-10', count: 6000), TallyDay(day: '2027-01-11', count: 6000),
    ];

    Future<Climb> stand() async => (await loadClimb(db, mountains, now)).climb;

    setUp(() async {
      await db.choosePeak(peaks(), 'brocken', today: '2027-01-12');
      await db.saveClimbDays(const [...old, TallyDay(day: '2027-01-12', count: 1000)]);
    });

    test('machen keinen Gipfel, und die Wahl danach rückt mit', () async {
      expect(await climbStatus(db, now), 'Brocken, 657\u00a0m');
      expect((await stand()).summits, isEmpty);
      expect(await db.choosePeak(peaks(), 'watzmann', today: '2027-01-13'), isTrue);
      await db.saveClimbDays(const [TallyDay(day: '2027-01-13', count: 2000)]);
      const heights = [PeakHeight(peak: 'brocken', height: 657), PeakHeight(peak: 'watzmann', height: 750)];
      expect((await stand()).begun, heights);
      // noch einmal gelesen und gezählt ändert nichts
      await db.saveClimbDays(old);
      await db.countWalks(firstPick: '2027-01-12', today: '2027-01-13');
      expect((await stand()).begun, heights);
    });

    test('hielten den Brocken für geschafft: am zweiten Berg geht es ohne Warten weiter', () async {
      await db
          .into(db.climbPicks)
          .insert(
            ClimbPicksCompanion.insert(
              seq: const Value(2),
              peak: 'watzmann',
              atM: 524,
              day: '2027-01-12',
              updatedAt: now,
            ),
          );
      expect(await climbStatus(db, now), 'Watzmann, 710\u00a0m');
      await db.saveClimbDays(const [TallyDay(day: '2027-01-13', count: 2000)]);
      expect(await climbStatus(db, now), 'Watzmann, 790\u00a0m');
      expect(await db.choosePeak(peaks(), 'brocken', today: '2027-01-13'), isTrue);
      expect(await climbStatus(db, now), 'Brocken, 617\u00a0m');
    });
  });

  // jeder Weg an seinem eigenen Tag gespeichert, sonst tragen alle dieselbe Sekunde
  Future<void> savedLongAgo() =>
      db.customStatement("UPDATE walks SET updated_at = strftime('%Y-%m-%dT%H:%M:%SZ', started_at, '-100 days')");

  test('nach dem ersten Zählen kommen nur der jüngste Weg und die zwei Tage davor noch einmal dran', () async {
    for (var d = 1; d <= 20; d++) {
      await walk('w$d', DateTime.utc(2027, 1, 12 + d, 14));
    }
    await savedLongAgo();
    await count('2027-02-10');
    expect(await days(), hasLength(20));
    // was jetzt wiederkommt, wurde neu geladen
    await db.delete(db.climbDays).go();
    await walk('neu', DateTime.utc(2027, 2, 5, 14));
    await count('2027-02-10');
    expect([for (final (day, _) in await days()) day], ['2027-01-30', '2027-01-31', '2027-02-01', '2027-02-05']);
  });

  test('ein nachgetragener alter Weg zählt mit den anderen seines Tages zusammen', () async {
    await walk('a', DateTime.utc(2027, 1, 14, 9));
    await walk('b', DateTime.utc(2027, 1, 20, 9));
    await count('2027-01-20');
    await walk('spät', DateTime.utc(2027, 1, 14, 16));
    await count('2027-01-20');
    expect(await days(), [('2027-01-14', 4000), ('2027-01-20', 2000)]);
  });

  test('gelöscht, gezählt, zurückgeholt: der Weg zählt', () async {
    await walk('a', DateTime.utc(2027, 1, 14, 9));
    await db.deleteWalk('a');
    await walk('b', DateTime.utc(2027, 1, 20, 9));
    await savedLongAgo();
    await count('2027-01-20');
    await db.deleteWalk('a', deleted: false);
    await count('2027-01-20');
    expect(await days(), [('2027-01-14', 2000), ('2027-01-20', 2000)]);
  });

  test('bei falscher Uhr gespeichert oder für später: nichts geht verloren', () async {
    await walk('a', DateTime.utc(2027, 1, 14, 9));
    await walk('morgen', DateTime.utc(2027, 1, 21, 9));
    await count('2027-01-20');
    await walk('gestern', DateTime.utc(2027, 1, 15, 9));
    await (db.update(
      db.walks,
    )..where((w) => w.id.equals('gestern'))).write(WalksCompanion(updatedAt: Value(DateTime.utc(2020))));
    await count('2027-01-20');
    await count('2027-01-21');
    expect([for (final (day, _) in await days()) day], ['2027-01-14', '2027-01-15', '2027-01-21']);
  });

  test('scheitert das Speichern, zählt der Weg beim nächsten Mal', () async {
    await walk('a', DateTime.utc(2027, 1, 14, 9));
    await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON climb_days BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(count('2027-01-20'), throwsA(anything));
    await db.customStatement('DROP TRIGGER voll');
    await count('2027-01-20');
    expect(await days(), [('2027-01-14', 2000)]);
  });

  test('nach dem Einspielen zählt es wieder ganz', () async {
    await walk('a', DateTime.utc(2027, 1, 14, 9));
    await walk('b', DateTime.utc(2027, 1, 20, 9));
    await savedLongAgo();
    await count('2027-01-20');
    await db.delete(db.climbDays).go();
    await dropReadTimes();
    await count('2027-01-20');
    expect(await days(), hasLength(2));
  });

  Future<void> zone(String to) => db.savePrefs(SettingsCompanion(timeZone: Value(to)));

  test('nach einer Reise liegen die alten Wege an denselben Tagen', () async {
    // 18:00 in Berlin ist in Bangkok schon der nächste Tag
    for (var d = 0; d < 20; d += 2) {
      await walk('w$d', DateTime.utc(2027, 1, 13 + d, 17));
    }
    await count('2027-02-10');
    final before = await days();
    expect(before, hasLength(10));
    for (final to in ['Asia/Bangkok', 'America/New_York', 'Europe/Berlin']) {
      await zone(to);
      await dropReadTimes();
      await count('2027-02-10');
      expect(await days(), before, reason: to);
    }
  });

  test('ein Weg, der dort schon morgen ist, wartet und zählt dann', () async {
    await zone('Pacific/Auckland');
    // in Auckland der 21., in Berlin noch der 20.
    await walk('a', DateTime.utc(2027, 1, 20, 14));
    await zone('Europe/Berlin');
    await savedLongAgo();
    await count('2027-01-20');
    expect(await days(), isEmpty);
    await walk('b', DateTime.utc(2027, 1, 20, 15));
    await count('2027-01-20');
    await count('2027-01-21');
    expect(await days(), [('2027-01-20', 2000), ('2027-01-21', 2000)]);
  });

  test('die Wahl liegt nach heute: ab dem dritten Tag gilt der erste davon, für alle Wahlen danach', () async {
    await db.choosePeak(peaks(), 'watzmann', today: '2027-06-01');
    await db.choosePeak(peaks(), 'jenner', today: '2027-06-02');
    expect(await db.climbStart('2027-01-20'), isNull);
    expect(await db.climbStart('2027-01-20'), isNull);
    expect(await db.climbStart('2027-01-21'), isNull);
    expect(await db.climbStart('2027-01-22'), '2027-01-20');
    expect([for (final p in (await db.climbBook()).picks) p.on_], ['2027-01-20', '2027-01-20']);
    expect(await db.climbStart('2027-01-22'), '2027-01-20');
  });

  test('zwischendurch richtig oder noch weiter zurück: gezählt wird von vorn', () async {
    await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12');
    expect(await db.climbStart('2026-12-01'), isNull);
    expect(await db.climbStart('2027-01-12'), '2027-01-12');
    expect(await db.climbStart('2026-12-20'), isNull);
    expect(await db.climbStart('2026-11-01'), isNull);
    expect(await db.climbStart('2026-11-02'), isNull);
    expect((await db.climbBook()).picks.single.on_, '2027-01-12');
  });

  test('Tage nach heute stehen nicht unter heute', () async {
    await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12');
    await db.saveClimbDays(const [TallyDay(day: '2027-03-01', count: 2000)]);
    expect((await loadClimb(db, mountains, DateTime.utc(2027, 1, 20, 14))).todayM, 0);
  });

  test('gelöschter Weg senkt nichts', () async {
    await db.choosePeak(peaks(), 'brocken', today: '2027-01-12');
    await walk('a', DateTime.utc(2027, 1, 12, 14));
    await db.countWalks(firstPick: '2027-01-12', today: '2027-01-12');
    await db.deleteWalk('a');
    await db.countWalks(firstPick: '2027-01-12', today: '2027-01-12');
    expect(await days(), [('2027-01-12', 2000)]);
  });

  test('wählen, doppelt tippen, wechseln: der Tag der Wahl steht dabei', () async {
    expect(await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12'), isTrue);
    expect(await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12'), isTrue);
    await db.saveClimbDays(const [TallyDay(day: '2027-01-12', count: 2000)]);
    expect(await db.choosePeak(peaks(), 'jenner', today: '2027-01-13'), isTrue);
    final rows = await db.select(db.climbPicks).get();
    expect(
      [for (final r in rows) (r.seq, r.peak, r.atM, r.day)],
      [(1, 'watzmann', 0, '2027-01-12'), (2, 'jenner', 80, '2027-01-13')],
    );
    await db.saveClimbDays(const [TallyDay(day: '2027-01-13', count: 20000)]);
    final stand = await loadClimb(db, mountains, DateTime.utc(2027, 1, 13, 14));
    expect(stand.climb.begun, const [
      PeakHeight(peak: 'jenner', height: 603 + 230),
      PeakHeight(peak: 'watzmann', height: 670 + 80),
    ]);
    expect(stand.todayM, 230);
  });

  test('oben gewesen lässt sich nicht noch mal wählen, solange andere warten', () async {
    await db.choosePeak(peaks(), 'brocken', today: '2027-01-01');
    await db.saveClimbDays([for (var d = 1; d <= 5; d++) TallyDay(day: '2027-01-0$d', count: 6000)]);
    expect(await db.choosePeak(peaks(), 'brocken', today: '2027-01-06'), isFalse);
    expect(await db.choosePeak(peaks(), 'lusen', today: '2027-01-06'), isTrue);
    expect((await db.climbBook()).picks.last, const GoalPick(goal: 'lusen', at: 524, on_: '2027-01-06'));
  });

  test('eine Marke ohne Berg aus dem Zusammenführen wird nie gezeigt', () async {
    await db
        .into(db.climbPicks)
        .insert(
          ClimbPicksCompanion.insert(
            seq: const Value(1),
            peak: '',
            atM: 0,
            day: '2027-01-12',
            updatedAt: DateTime.now(),
          ),
        );
    final now = DateTime.utc(2027, 1, 12, 14);
    expect(await climbStatus(db, now), noPeakYet);
    expect(await db.choosePeak(peaks(), 'jenner', today: '2027-01-12'), isTrue);
    expect(await climbStatus(db, now), 'Jenner, 603\u00a0m');
    expect((await loadClimb(db, mountains, now)).climb.summits, isEmpty);
  });

  group('Aus einer kaputten Sicherung', () {
    Future<void> tally(String day, Object steps, [String at = '2027-01-12T09:00:00.000Z']) =>
        db.customStatement('INSERT INTO climb_days (day, steps, updated_at) VALUES (?, ?, ?)', [day, steps, at]);
    Future<void> pick(int seq, String peak, Object at, String day) => db.customStatement(
      "INSERT INTO climb_picks (seq, peak, at_m, day, updated_at) VALUES (?, ?, ?, ?, '2027-01-12T09:00:00.000Z')",
      [seq, peak, at, day],
    );
    final now = DateTime.utc(2027, 1, 12, 14);
    setUp(() async {
      await pick(1, 'watzmann', 0, '2027-01-11');
      await tally('2027-01-12', 2000);
    });

    for (final (day, steps) in [
      ('gestern', 500),
      ('2026-13-01', 500),
      ('2027-02-30', 500),
      ('2027-01-11', -1),
      ('2027-01-11', 4294967296),
      ('2027-01-11', 'viele'),
    ]) {
      test('$steps Schritte am Tag $day zählen nicht', () async {
        await tally(day, steps);
        expect(await days(), [('2027-01-12', 2000)]);
        expect((await loadClimb(db, mountains, now)).climb.now?.height, 670 + 80);
      });
    }

    test('ein Tag mit unlesbarem Stempel zählt', () async {
      await tally('2027-01-11', 2000, 'neulich');
      expect((await loadClimb(db, mountains, now)).climb.now?.height, 670 + 160);
    });

    test('eine Wahl mit unlesbarem Stempel gilt', () async {
      await pick(2, 'jenner', 80, '2027-01-12');
      await db.customStatement("UPDATE climb_picks SET updated_at = 'neulich'");
      expect(await climbStatus(db, now), 'Jenner, 603\u00a0m');
    });

    test('neu gelesen steht der Tag wieder richtig da', () async {
      await tally('2027-01-11', -1);
      await db.saveClimbDays(const [TallyDay(day: '2027-01-11', count: 700)]);
      expect(await days(), [('2027-01-11', 700), ('2027-01-12', 2000)]);
    });

    test('eine unlesbare Wahl wird übersprungen, ihre Nummer bleibt vergeben', () async {
      await pick(2, 'jenner', 0, 'gestern');
      await pick(3, 'jenner', -1, '2027-01-12');
      expect(await climbStatus(db, now), 'Watzmann, 750\u00a0m');
      expect(await db.choosePeak(peaks(), 'jenner', today: '2027-01-12'), isTrue);
      expect(await climbStatus(db, now), 'Jenner, 603\u00a0m');
      expect((await db.select(db.climbPicks).get()).last.seq, 4);
    });
  });

  test('Kachel: aus, ohne Berg, mit Höhe', () async {
    final now = DateTime.utc(2027, 1, 12, 14);
    expect(await climbStatus(db, now), noPeakYet);
    await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12');
    await db.saveClimbDays(const [TallyDay(day: '2027-01-12', count: 1000)]);
    expect(await climbStatus(db, now), 'Watzmann, 710\u00a0m');
    await db.savePrefs(const SettingsCompanion(climbOn: Value(false)));
    await db.customStatement('ALTER TABLE climb_days RENAME TO weg');
    // wer aus ist, rechnet nicht
    expect(await climbStatus(db, now), 'Aus');
  });

  test('um eins in der Nacht steht der Abend davor noch unter heute', () async {
    await db.choosePeak(peaks(), 'watzmann', today: '2027-01-12');
    await db.saveClimbDays(const [TallyDay(day: '2027-01-12', count: 2000), TallyDay(day: '2027-01-13', count: 100)]);
    final night = await loadClimb(db, mountains, DateTime.utc(2027, 1, 13, 0, 30));
    expect((night.day, night.todayM), ('2027-01-13', 90));
    final morning = await loadClimb(db, mountains, DateTime.utc(2027, 1, 13, 5));
    expect(morning.todayM, 10);
  });

  test('Etappen zwischen zwei Ständen und Fotos bis zur Höhe', () {
    final watzmann = mountains.firstWhere((m) => m.id == 'watzmann');
    expect(stageBetween(watzmann, 1900, 1930)?.name, 'Watzmannhaus');
    expect(stageBetween(watzmann, 1930, 2000), isNull);
    expect(stageBetween(watzmann, 2700, 2713), isNull);
    expect(nextStage(watzmann, 1930)?.name, 'Gipfel');
    expect(nextStage(watzmann, 2713), isNull);

    PeakPhoto shot(String file) => (
      file: file,
      title: 'Bild',
      author: 'Test Person',
      notice: null,
      license: 'CC BY 4.0',
      licenseUrl: Uri.https('example.org'),
      page: Uri.https('example.org'),
    );
    final [ramsau, hut, top] = watzmann.stages;
    final shown = Mountain(
      id: 'watzmann',
      name: watzmann.name,
      on: watzmann.on,
      to: watzmann.to,
      stages: [
        (name: ramsau.name, at: null, height: ramsau.height, photo: shot('tal'), halfway: null),
        (name: hut.name, at: hut.at, height: hut.height, photo: shot('haus'), halfway: shot('weg')),
        (name: top.name, at: top.at, height: top.height, photo: null, halfway: null),
      ],
    );
    List<(String, int)> upTo(int height) => [for (final w in wayPhotos(shown, height)) (w.where, w.height)];
    expect(upTo(670), [('Ramsau', 670)]);
    expect(upTo(1299), [('Ramsau', 670)]);
    expect(upTo(1300), [('Unterwegs', 1300), ('Ramsau', 670)]);
    expect(upTo(2713), [('Watzmannhaus', 1930), ('Unterwegs', 1300), ('Ramsau', 670)]);
  });
}
