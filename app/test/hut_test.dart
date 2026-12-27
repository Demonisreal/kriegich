import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/hut.dart';
import 'package:schritt/features/hut/hut.dart';
import 'package:schritt/features/hut/hut_screen.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/hut.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const _day = '2027-01-12';
final _at = DateTime.utc(2027, 1, 12, 9);

void main() {
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await dbOn(_day);
    await db.savePrefs(const SettingsCompanion(hutOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<void> sql(String text) => db.customStatement(text);
  Future<Map<String, int>> hands() async => {for (final d in await db.select(db.hutDays).get()) d.day: d.hands};
  Future<int> count([String day = _day]) => db.countHands(day);

  Future<void> tick(String title, {String day = _day, bool homework = false}) async {
    await sql(
      "INSERT INTO tasks (id, title, repeat_kind, start_day, homework, updated_at) "
      "VALUES ('$title', '$title', 'daily', '2027-01-01', ${homework ? 1 : 0}, '$_at')",
    );
    await db.complete(title, day, 'Europe/Berlin');
  }

  Future<void> cook([String day = _day]) => sql(
    "INSERT INTO pots (id, day, name, servings, parts, updated_at) VALUES ('topf-$day', '$day', 'Suppe', 2, '[]', '$_at')",
  );

  Future<void> walk([String day = _day]) => sql(
    "INSERT INTO walks (id, day, started_at, line, updated_at) VALUES ('weg-$day', '$day', '$_at', '[]', '$_at')",
  );

  Future<void> plant(String what) async {
    await sql(
      "INSERT OR IGNORE INTO plants (id, name, summer_days, winter_days, added_day, updated_at) "
      "VALUES ('efeu', 'Efeu', 7, 14, '2027-01-01', '$_at')",
    );
    await sql(
      "INSERT INTO plant_log (id, plant_id, day, at, what, updated_at) "
      "VALUES ('$what', 'efeu', '$_day', '$_at', '$what', '$_at')",
    );
  }

  test('jedes Teil aus Rust hat eine Zeichnung', () {
    expect([for (final p in HutPart.values) p.id], hutParts());
  });

  test('ein Teil, das die Zeichnung noch nicht kennt, ist nicht „Alles steht“', () {
    HutStand stand(String? building) => HutStand.of(
      Hut(
        done: const [],
        building: building,
        begun: const [HutBegun(part_: 'fence', stage: HutStage.half)],
        next: const ['fence', 'bench'],
      ),
    );
    expect((stand('fence').whole, stand('fence').building), (false, null));
    expect(buildingLine(stand('fence')), 'Etwas Neues. Diese Fassung kann es noch nicht zeigen.');
    expect(stand('fence').next, [HutPart.bench]);
    expect(stand('fence').begun, isEmpty);
    expect(stand(null).whole, isTrue);
  });

  test('das erste Öffnen steht auch mit 0 da und zählt nichts von vorher', () async {
    await cook('2027-01-11');
    expect(await count(), 0);
    expect(await hands(), {_day: 0});
  });

  test('Müll 1, dazu Kochen 2, dazu Pflanzen und Weg 3', () async {
    await tick('Müll rausbringen');
    expect(await count(), 1);
    await tick('Spülen');
    expect(await count(), 1);
    await cook();
    expect(await count(), 2);
    await plant('watered');
    await walk();
    expect(await count(), 3);
    expect(await hands(), {_day: 3});
  });

  test('jeder Bereich allein bringt einen Handgriff', () async {
    const at = "'2027-01-12 09:00'";
    final deeds = {
      'Bad': "INSERT INTO bath_rounds (id, day, length, done_at, updated_at) VALUES ('x', '$_day', 'short', $at, $at)",
      'Idee': "INSERT INTO idea_log (id, idea_id, day, updated_at) VALUES ('x', 'x', '$_day', $at)",
      'Aktivität':
          "INSERT INTO activity_log (id, activity_id, day, started_at, updated_at) VALUES ('x', 'x', '$_day', $at, $at)",
      'Weg': "INSERT INTO walks (id, day, started_at, line, updated_at) VALUES ('x', '$_day', $at, '[]', $at)",
      'Schritte': "INSERT INTO climb_days (day, steps, updated_at) VALUES ('$_day', 1000, $at)",
      'Gelernt':
          "INSERT INTO morsels (id, topic_id, position, title, body, short, sources, read_day, updated_at) "
          "VALUES ('x', 'x', 1, 'x', 'x', 'x', '[]', '$_day', $at)",
      'Einkauf': "INSERT INTO purchases (id, grocery_id, day, updated_at) VALUES ('x', 'x', '$_day', $at)",
      'Film': "INSERT INTO watched (id, day, title, item_id, updated_at) VALUES ('x', '$_day', 'x', 'x', $at)",
    };
    await sql('PRAGMA foreign_keys = OFF');
    for (final MapEntry(key: name, value: row) in deeds.entries) {
      await sql(row);
      expect(await count(), 1, reason: name);
      final table = RegExp(r'INTO (\w+)').firstMatch(row)![1];
      if (table != 'climb_days') {
        await sql("UPDATE $table SET deleted_at = $at");
        expect(await count(), 0, reason: '$name gelöscht');
      }
      await sql('DELETE FROM $table');
    }
    await sql("INSERT INTO climb_days (day, steps, updated_at) VALUES ('$_day', 999, $at)");
    expect(await count(), 0);
  });

  test('Medikamente, Arzt, Therapie, Kummer mit der Pflanze und ihr Foto zählen nicht', () async {
    await sql('PRAGMA foreign_keys = OFF');
    await sql(
      "INSERT INTO intakes (id, med_id, local_day, slot_min, amount, taken_at, updated_at) "
      "VALUES ('e', 'm', '$_day', 480, 1, '$_at', '$_at')",
    );
    await tick('Tabletten nehmen');
    await tick('Gedankenprotokoll', homework: true);
    await plant('trouble');
    await plant('photo');
    expect(await count(), 0);
  });

  for (final title in [
    'Insulin spritzen',
    'Thrombosespritze setzen',
    'Blutdruck messen',
    'Blutzucker messen',
    'Zucker messen',
    'Puls messen',
    'Fieber messen',
    'Stimmung eintragen',
    'Stimmungstagebuch',
    'Symptome aufschreiben',
    'Kopfschmerzen notieren',
    'GEWICHT EINTRAGEN',
    'Morgens wiegen',
    'Auf die Waage',
  ]) {
    test('„$title“ bringt keinen Handgriff', () async {
      await tick(title);
      expect(await count(), 0);
    });
  }

  for (final title in [
    'Pflanzen einsprühen',
    'Fenster ausmessen',
    'Stimmungslicht aufhängen',
    'Terrasse abspritzen',
    'Blutorangen kaufen',
    'Zucker kaufen',
    'Gewichte heben',
    'Mehl abwiegen',
    'Nicht rauchen',
  ]) {
    test('„$title“ bringt einen Handgriff', () async {
      await tick(title);
      expect(await count(), 1);
    });
  }

  test('ein zurückgenommener Haken senkt nichts', () async {
    await tick('Müll rausbringen');
    await cook();
    expect(await count(), 2);
    await sql("UPDATE pots SET deleted_at = '$_at'");
    expect(await count(), 1);
    expect(await hands(), {_day: 2});
  });

  test('gleich oder weniger schreibt nichts, sonst gliche der Server endlos ab', () async {
    await tick('Müll rausbringen');
    await count();
    final before = await db.select(db.hutDays).get();
    var written = 0;
    final watch = db.tableUpdates().listen((_) => written++);
    addTearDown(watch.cancel);
    await count();
    await sql("UPDATE completions SET deleted_at = '$_at'");
    await count();
    await pumpEventQueue();
    expect(await db.select(db.hutDays).get(), before);
    expect(written, 0);
  });

  test('nach dem letzten Öffnen nachgetragen zählt 7 Tage zurück, nie vor dem ersten Öffnen', () async {
    await count('2027-01-03');
    await count('2027-01-11');
    for (final day in ['2027-01-02', '2027-01-05', '2027-01-06', '2027-01-09']) {
      await cook(day);
    }
    await count();
    expect(await hands(), {'2027-01-03': 0, '2027-01-06': 1, '2027-01-09': 1, '2027-01-11': 0, _day: 0});
  });

  test('Montag früh 0, abends viel, nach drei Wochen ist alles da', () async {
    const monday = '2027-01-04';
    await count('2027-01-02');
    expect(await count(monday), 0);
    expect(await hands(), {'2027-01-02': 0, monday: 0});
    await tick('Müll rausbringen', day: monday);
    await cook(monday);
    await walk(monday);
    await cook('2027-01-06');
    await cook('2027-01-25');
    expect(await count('2027-01-25'), 1);
    expect(await hands(), {'2027-01-02': 0, monday: 3, '2027-01-06': 1, '2027-01-25': 1});
  });

  test('erst mit vorgestellter Uhr geöffnet: danach geht trotzdem kein Tag verloren', () async {
    await count('2027-06-01');
    await count('2027-01-04');
    await cook('2027-01-04');
    await cook('2027-01-08');
    await count('2027-01-25');
    expect(await hands(), {'2027-06-01': 0, '2027-01-04': 1, '2027-01-08': 1, '2027-01-25': 0});
  });

  test('60 Tage Lücke, jeden Tag etwas geschafft: alles gezählt und schnell', () async {
    await count('2027-01-01');
    final days = [for (var i = 0; i <= 60; i++) daysBefore('2027-03-02', 60 - i)];
    for (final day in days) {
      await cook(day);
      await walk(day);
    }
    await sql(
      "INSERT INTO tasks (id, title, repeat_kind, start_day, updated_at) "
      "VALUES ('muell', 'Müll rausbringen', 'daily', '2027-01-01', '$_at')",
    );
    for (final day in days) {
      await db.complete('muell', day, 'Europe/Berlin');
    }
    final watch = Stopwatch()..start();
    expect(await count('2027-03-02'), 3);
    final first = watch.elapsedMilliseconds;
    expect(await hands(), {for (final day in days) day: 3});
    watch.reset();
    await count('2027-03-02');
    debugPrint('60 Tage nachgezählt: $first ms, danach ${watch.elapsedMilliseconds} ms');
    expect(first, lessThan(1000));
  });

  test('zwei Zählungen zugleich vertragen sich', () async {
    await tick('Müll rausbringen');
    expect(await Future.wait([count(), count()]), [1, 1]);
    expect(await hands(), {_day: 1});
  });

  group('Wählen', () {
    Future<List<(int, String, int, String)>> picks() async => [
      for (final p in await db.select(db.hutPicks).get()) (p.seq, p.part, p.atHands, p.day),
    ];
    Future<HutStand> stand() async => HutStand.of(hutNow(book: await db.hutBook()));
    setUp(
      () => sql(
        "INSERT INTO hut_days (day, hands, updated_at) VALUES ('2027-01-10', 3, '$_at'), ('2027-01-11', 2, '$_at')",
      ),
    );

    test('wechseln und zurück: die Bank behält ihren Stand', () async {
      expect((await stand()).building, HutPart.bench);
      await db.chooseHutPart('stove', _day);
      final away = await stand();
      expect(away.building, HutPart.stove);
      expect(away.begun, {HutPart.bench: HutStage.half});
      await db.chooseHutPart('bench', _day);
      expect((await stand()).begun, {HutPart.bench: HutStage.half});
      expect(await picks(), [(1, 'stove', 5, _day), (2, 'bench', 5, _day)]);
    });

    test('was gerade dran ist oder schon steht, schreibt keine Zeile', () async {
      await db.chooseHutPart('bench', _day);
      await db.chooseHutPart('lantern', _day);
      expect(await picks(), isEmpty);
      await Future.wait([db.chooseHutPart('stove', _day), db.chooseHutPart('stove', _day)]);
      expect(await picks(), hasLength(1));
    });
  });

  group('Aus einer kaputten Sicherung', () {
    for (final (day, count) in [
      ('gestern', '3'),
      ('2026-13-01', '3'),
      ('2027-01-11', '-1'),
      ('2027-01-11', "'viele'"),
      ('2027-01-11', '4294967295'),
    ]) {
      test('$count am Tag $day baut nichts', () async {
        await sql(
          "INSERT INTO hut_days (day, hands, updated_at) VALUES ('2027-01-10', 3, '$_at'), ('$day', $count, '$_at')",
        );
        expect(await hutStatus(db), 'Laterne hängt');
        await cook();
        expect(await db.countHands(_day), 1);
      });
    }

    test('eine unlesbare Wahl wird übersprungen', () async {
      await sql(
        "INSERT INTO hut_picks (seq, part, at_hands, day, updated_at) VALUES "
        "(1, 'stove', 0, '$_day', '$_at'), (2, 'bench', 0, 'gestern', '$_at'), (3, 'bench', -1, '$_day', '$_at')",
      );
      expect(hutNow(book: await db.hutBook()).building, 'stove');
    });

    test('eine Wahl mit unlesbarem Stempel gilt', () async {
      await sql(
        "INSERT INTO hut_picks (seq, part, at_hands, day, updated_at) VALUES (1, 'stove', 0, '$_day', 'neulich')",
      );
      expect(hutNow(book: await db.hutBook()).building, 'stove');
    });

    test('unlesbare Schritte halten das Zählen nicht auf', () async {
      await sql("INSERT INTO climb_days (day, steps, updated_at) VALUES ('$_day', -1, '$_at')");
      await cook();
      expect(await db.countHands(_day), 1);
    });

    test('ein Tag, den es nicht gibt, wird nicht jedes Mal neu geschrieben', () async {
      await sql("INSERT INTO hut_days (day, hands, updated_at) VALUES ('2027-01-10', 1, '$_at')");
      await cook('2027-01-11x');
      await db.countHands(_day);
      expect((await hands()).keys, ['2027-01-10', _day]);
    });
  });

  test('Kachel: Anfang, zuletzt Fertiges mit seinem Verb, aus', () async {
    expect(await hutStatus(db), 'Vier Wände und ein Dach');
    expect(await hands(), isEmpty);
    await sql("INSERT INTO hut_days (day, hands, updated_at) VALUES ('2027-01-10', 3, '$_at')");
    expect(await hutStatus(db), 'Laterne hängt');
    await db.savePrefs(const SettingsCompanion(hutOn: Value(false)));
    expect(await hutStatus(db), 'Aus');
    expect(
      [for (final p in HutPart.values) p.there],
      ['Laterne hängt', 'Bank steht', 'Holzstapel steht', 'Ofen steht', 'Fensterläden hängen', 'Blumenkasten hängt'],
    );
  });
}
