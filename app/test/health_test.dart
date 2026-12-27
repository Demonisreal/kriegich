import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/health_tables.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/health/health.dart';
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/src/rust/api/health.dart' show LabSign;
import 'package:schritt/src/rust/api/rows.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/tables.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  const day = '2026-12-22';

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(healthOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> add(String title, {String? preset, String? last, int? months, String? next, String? quiet}) async {
    await db.addCheckup(
      CheckupsCompanion(
        title: Value(title),
        preset: Value(preset),
        lastDay: Value(last),
        months: Value(months),
        nextDay: Value(next),
        quietUntil: Value(quiet),
      ),
    );
    return (await db.liveCheckups()).firstWhere((c) => c.title == title).id;
  }

  Future<Checkup> row(String id) async => (await db.liveCheckups()).firstWhere((c) => c.id == id);

  Future<Map<String, List<Map<String, Object?>>>> everything() async => {
    for (final t in db.allTables)
      t.actualTableName: [
        for (final r in await db.customSelect('SELECT * FROM "${t.actualTableName}" ORDER BY rowid').get()) r.data,
      ],
  };

  Future<String?> ask([String on = day]) async => (await checkupAsk(db, on))?.text;

  test('ab Werk steht nur der Zahnarzt da, ohne Datum und ohne Meldung', () async {
    final only = (await db.liveCheckups()).single;
    expect((only.title, only.preset, only.lastDay, only.months), ('Zahnarzt', dentist, null, 6));
    expect(await healthStatus(db, day), (text: 'Noch leer', due: false));
    expect(datesText(only, null), 'Noch kein Datum');
    expect(await ask(), isNull);
  });

  test('Kachel: nichts dran, dann etwas ab 28 Tagen vorher', () async {
    await db.wasThere((await db.liveCheckups()).single.id, '2026-07-14');
    expect(await healthStatus(db, '2026-12-16'), (text: 'Nichts dran', due: false));
    expect(await ask('2026-12-16'), isNull);
    expect(await healthStatus(db, '2026-12-17'), (text: 'Etwas steht an', due: true));
    expect(await ask('2026-12-17'), 'Zeit für einen Zahnarzttermin.');
  });

  test('auf „Heute“ steht je Vorlage ihr Satz, nie der eigene Titel', () async {
    final asked = <String, String?>{};
    for (final kind in checkupKinds) {
      final id = await add('Mein ${kind.name}', preset: kind.key, next: day);
      asked[kind.key] = await ask();
      await db.dropCheckup(id);
    }
    const something = 'In der Gesundheitsakte steht etwas an.';
    const vaccines = 'Zeit, den Impfpass prüfen zu lassen.';
    expect(asked, {
      'dentist': 'Zeit für einen Zahnarzttermin.',
      'checkup': 'Zeit für den Check-up beim Hausarzt.',
      'tetanus': vaccines,
      'vaccines': vaccines,
      for (final key in ['flu', 'tbe', 'skin', 'eyes', 'blood']) key: something,
    });
    await add('Quastenflosser', next: day);
    expect(await ask(), something);
  });

  test('„Termin steht“ ändert genau eine Spalte und legt nirgends etwas an', () async {
    final id = await add('Augenarzt', preset: 'eyes', last: '2025-01-10', months: 24);
    expect(await ask(), isNotNull);
    final before = await everything();
    await db.quietCheckup(id, '2027-02-09');
    final after = await everything();
    final [was, now] = [
      for (final all in [before, after]) all.remove('checkups')!.last,
    ];
    expect(after, before);
    expect(
      [
        for (final column in was.keys)
          if (was[column] != now[column]) column,
      ],
      ['quiet_until', 'updated_at'],
    );
    expect(now['quiet_until'], '2027-02-09');
    expect(await ask('2027-02-08'), isNull);
    expect(await ask('2027-02-09'), isNotNull);
  });

  test('„War dort“ setzt das Datum und löscht nächstes Datum und Ruhe, Rückgängig holt alle drei', () async {
    final id = await add('Zahn', last: '2026-01-10', months: 6, next: '2026-12-30', quiet: '2027-01-05');
    final before = await row(id);
    final undo = await db.wasThere(id, day);
    final after = await row(id);
    expect((after.lastDay, after.nextDay, after.quietUntil, after.months), (day, null, null, 6));
    await undo();
    expect((await row(id)).copyWith(updatedAt: before.updatedAt), before);
  });

  test('zweimal „War dort“ am selben Tag bleibt ein Eintrag mit einem Datum', () async {
    final id = (await db.liveCheckups()).single.id;
    await db.wasThere(id, day);
    await db.wasThere(id, day);
    expect([for (final c in await db.liveCheckups()) c.lastDay], [day]);
  });

  test('gelöscht und zurück: samt Ruhe wieder da', () async {
    final id = await add('Augenarzt', preset: 'eyes', next: '2027-01-10', quiet: '2027-01-05');
    final undo = await db.dropCheckup(id);
    expect(await db.checkupLike('eyes'), isNull);
    expect(await ask('2027-01-06'), isNull);
    await undo();
    expect((await db.checkupLike('eyes'))!.quietUntil, '2027-01-05');
    expect(await ask('2027-01-06'), isNotNull);
  });

  test('Bereich aus: keine Zeile, keine Kachel mit Stand, die Einträge bleiben', () async {
    await add('Augenarzt', next: day);
    await db.savePrefs(const SettingsCompanion(healthOn: Value(false)));
    expect(await ask(), isNull);
    expect(await healthStatus(db, day), (text: 'Aus', due: false));
    expect(await db.liveCheckups(), hasLength(2));
  });

  test('eine unlesbare Akte reißt „Heute“, „Mehr“ und den Bericht nicht mit', () async {
    final id = await add('Augenarzt', next: day);
    await db.changeCheckup(id, const CheckupsCompanion(nextDay: Value('2026-13-45')));
    expect(await checkupAsk(db, day), isNull);
    expect(await healthStatus(db, day), isNull);
    await db.customStatement('DROP TABLE checkups');
    expect(await checkupAsk(db, day), isNull);
    expect(await healthStatus(db, day), isNull);
    expect(await restoredText(db), 'Deine Einträge sind wieder da.');
  });

  test('entfernt heißt weg, die Zeile bleibt nicht als gelöscht liegen', () async {
    Future<List<Object?>> titles() async => [
      for (final r in await db.customSelect('SELECT title FROM checkups ORDER BY id').get()) r.data['title'],
    ];
    final id = await add('Augenarzt', preset: 'eyes', next: '2027-01-10', quiet: '2027-01-05');
    final before = await row(id);
    final undo = await db.dropCheckup(id);
    expect(await titles(), ['Zahnarzt']);
    await undo();
    expect((await row(id)).copyWith(updatedAt: before.updatedAt), before);
    await (await db.addCheckup(const CheckupsCompanion(title: Value('Vertippt'))))();
    expect(await titles(), ['Zahnarzt', 'Augenarzt']);
  });

  test('Daten in Worten, auch über Monatsende und Jahreswechsel', () async {
    final c = await row(await add('Zahn', last: '2026-07-14', months: 6));
    expect(datesText(c, '2027-01-14'), 'Zuletzt 14.\u00a0Juli 2026, wieder ab 14.\u00a0Januar 2027');
    expect(datesText(c, null), 'Zuletzt 14.\u00a0Juli 2026');
    expect(
      [
        for (final n in [1, 6, 12, 18, 24, 120]) everyText(n),
      ],
      [
        'jeden Monat', 'alle 6 Monate', 'jedes Jahr', 'alle 18 Monate', 'alle 2 Jahre', 'alle 10 Jahre', //
      ],
    );
    expect(
      [
        for (final d in ['2027-02-08', '2027-02-09']) isQuiet(c.copyWith(quietUntil: const Value('2027-02-09')), d),
      ],
      [true, false],
    );
  });

  test('am ruhigen Tag und nach dem Wiedereinstieg wartet die Vorsorge', () {
    const checkup = RowCandidate(kind: RowKind.checkup);
    const plant = RowCandidate(kind: RowKind.plant);
    const form = RowCandidate(kind: RowKind.form);
    expect(quietRow(candidates: [plant, checkup], dayIsQuiet: false, backToday: false), 1);
    expect(quietRow(candidates: [checkup, form], dayIsQuiet: false, backToday: false), 1);
    expect(quietRow(candidates: [checkup], dayIsQuiet: true, backToday: false), isNull);
    expect(quietRow(candidates: [checkup], dayIsQuiet: false, backToday: true), isNull);
  });

  LabLine line(String name, String raw, {String unit = '', String low = '', String high = ''}) =>
      (name: name, raw: raw, unit: unit, refLow: low, refHigh: high);

  Future<List<(String, String, String, double?, LabSign?)>> values() async => [
    for (final (:report, :value) in await db.labRows()) (report.day, value.name, value.raw, value.value, value.sign),
  ];

  group('Blutwerte', () {
    test('gespeichert wird, was dasteht, dazu die Zahl, wenn es eine ist', () async {
      final undo = await db.saveLab(
        day: '2026-07-14',
        lab: 'Labor am Markt',
        note: '',
        lines: [
          line('Vitamin D', '42', unit: 'ng/ml', low: '30', high: '100'),
          line('CRP', '<0,5', unit: 'mg/dl'),
          line('TSH', 'negativ'),
        ],
      );
      expect(await values(), [
        ('2026-07-14', 'Vitamin D', '42', 42.0, null),
        ('2026-07-14', 'CRP', '<0,5', 0.5, LabSign.below),
        ('2026-07-14', 'TSH', 'negativ', null, null),
      ]);
      final (:report, :value) = (await db.labRows()).first;
      expect((report.lab, value.unit, value.refLow, value.refHigh), ('Labor am Markt', 'ng/ml', '30', '100'));
      await undo();
      expect(await values(), isEmpty);
      expect(await db.select(db.labReports).get(), isEmpty);
    });

    test('ändern ersetzt die Zeilen, Rückgängig holt genau die alten', () async {
      await db.saveLab(day: '2026-07-14', lab: '', note: '', lines: [line('Eisen', '80'), line('Ferritin', '50')]);
      final before = await db.labRows();
      final id = before.first.report.id;
      final undo = await db.saveLab(id: id, day: '2026-07-15', lab: 'Neu', note: '', lines: [line('Eisen', '81')]);
      expect(await values(), [('2026-07-15', 'Eisen', '81', 81.0, null)]);
      await undo();
      expect(await db.labRows(), before);
      final back = await db.dropLab(id);
      expect(await db.select(db.labValues).get(), isEmpty);
      await back();
      expect(await db.labRows(), before);
    });

    test('zweimal am selben Tag: beide, in der Reihenfolge der Befunde', () async {
      for (final (day, raw) in [('2026-07-14', '42'), ('2026-01-10', '30'), ('2026-07-14', '44')]) {
        await db.saveLab(day: day, lab: '', note: '', lines: [line('Vitamin D', raw)]);
      }
      expect([for (final v in await values()) v.$3], ['42', '44', '30']);
    });
  });

  group('Impfungen', () {
    test('die Auffrischung ändert den Eintrag mit derselben Vorlage, Rückgängig gilt für beides', () async {
      final id = await add('Tetanus und Diphtherie', preset: 'tetanus', last: '2016-05-02', months: 120, quiet: day);
      final before = await db.liveCheckups();
      final undo = await db.saveShot(
        name: 'Tetanus und Diphtherie',
        day: '2026-12-01',
        booster: (title: 'Tetanus und Diphtherie', preset: 'tetanus', day: '2036-12-01'),
      );
      final now = await row(id);
      expect((now.lastDay, now.nextDay, now.months, now.quietUntil), ('2026-12-01', '2036-12-01', 120, null));
      expect(await db.liveCheckups(), hasLength(before.length));
      expect((await db.liveShots()).single.day, '2026-12-01');
      await undo();
      expect(await db.liveShots(), isEmpty);
      expect((await row(id)).copyWith(updatedAt: before.last.updatedAt), before.last);
    });

    test('ohne Eintrag entsteht einer, ein eigener Name nur einmal', () async {
      Future<Undo> shot(String day, String next) =>
          db.saveShot(name: 'Masern', day: day, booster: (title: 'Impfung: Masern', preset: null, day: next));
      final undo = await shot('2026-12-01', '2027-12-01');
      expect((await db.liveCheckups()).last.nextDay, '2027-12-01');
      await undo();
      expect((await db.liveCheckups()).map((c) => c.title), ['Zahnarzt']);
      await shot('2026-12-01', '2027-12-01');
      // nachgetragen: der jüngere Tag bleibt der letzte
      await shot('2024-12-01', '2028-01-01');
      expect(
        [for (final c in (await db.liveCheckups()).skip(1)) (c.lastDay, c.nextDay)],
        [('2026-12-01', '2028-01-01')],
      );
      expect([for (final s in await db.liveShots()) s.day], ['2026-12-01', '2024-12-01']);
    });

    test('ohne Auffrischung bleibt die Vorsorge, wie sie ist', () async {
      final before = await db.liveCheckups();
      await db.saveShot(name: 'Polio', day: '2026-12-01');
      expect(await db.liveCheckups(), before);
      final shot = (await db.liveShots()).single;
      final undo = await db.saveShot(id: shot.id, name: 'Polio', day: '2026-12-02');
      await undo();
      expect((await db.liveShots()).single, shot);
      await (await db.dropShot(shot.id))();
      expect((await db.liveShots()).single, shot);
    });
  });

  group('Befunde', () {
    Future<Finding> note(List<String> photos) async {
      await db.saveFinding(day: '2026-07-14', title: 'EKG', place: '', note: '', photos: photos);
      return (await db.liveFindings()).first;
    }

    test('ändern, löschen und zurück', () async {
      final ekg = await note(['photos/health/a.jpg']);
      final undo = await db.saveFinding(
        id: ekg.id,
        day: ekg.day,
        title: 'Arztbrief',
        place: 'Praxis',
        note: 'Notiz',
        photos: const [],
      );
      expect((await db.liveFindings()).single.title, 'Arztbrief');
      await undo();
      expect(await db.liveFindings(), [ekg]);
      final back = await db.dropFinding(ekg.id);
      expect(await db.liveFindings(), isEmpty);
      await back();
      expect(await db.liveFindings(), [ekg]);
      expect(await db.photoRows(), [('photos/health/a.jpg', null)]);
    });

    test('lose Fotos gehen, was ein Befund noch nennt, bleibt', () async {
      final home = Directory.systemTemp.createTempSync('schritt_befund_');
      addTearDown(() => home.deleteSync(recursive: true));
      await db.close();
      db = await bareDb(dir: home);
      File shot(String name) => File('${home.path}/photos/health/$name.jpg');
      for (final name in ['a', 'b']) {
        shot(name)
          ..createSync(recursive: true)
          ..writeAsBytesSync([255, 216]);
      }
      await note(['photos/health/a.jpg']);
      await db.dropLoose(['photos/health/a.jpg', 'photos/health/b.jpg']);
      expect((shot('a').existsSync(), shot('b').existsSync()), (true, false));
    });
  });

  test('die Kachel ist nicht leer, sobald irgendetwas in der Akte steht', () async {
    final undos = <Undo>[];
    for (final put in [
      () => db.saveLab(day: day, lab: '', note: '', lines: [line('Eisen', '80')]),
      () => db.saveShot(name: 'Polio', day: day),
      () => db.saveFinding(day: day, title: 'EKG', place: '', note: '', photos: const []),
    ]) {
      expect((await healthStatus(db, day))!.text, 'Noch leer');
      undos.add(await put());
      expect((await healthStatus(db, day))!.text, 'Nichts dran');
      expect(await restoredText(db), 'Deine Einträge sind wieder da, auch die Gesundheitsakte.');
      await undos.last();
    }
  });

  group('Medikamente daneben', () {
    Future<List<(String, String, bool, bool)>> marks() async => [
      for (final m in await db.medMarks()) (m.day, m.med.name, m.change != null, m.stopped),
    ];

    test('Beginn, Änderung und Ende', () async {
      const med = MedsCompanion(
        name: Value('Mittel A'),
        dose: Value('50 mg'),
        perIntake: Value(1),
        startDay: Value('2026-01-10'),
      );
      final id = await db.saveMed(med, [480]);
      await db.saveMed(med.copyWith(id: Value(id), dose: const Value('100 mg')), [480], doseFrom: '2026-05-02');
      await db.stopMed(id);
      final today = await db.today();
      expect(await marks(), [
        ('2026-01-10', 'Mittel A', false, false),
        ('2026-05-02', 'Mittel A', true, false),
        (today, 'Mittel A', false, true),
      ]);
      expect(medMarkText((await db.medMarks())[1]), 'Mittel A von 50\u00a0mg auf 100\u00a0mg');
    });

    test('Umstellen am selben Tag ist weder Ende noch Anfang', () async {
      Future<void> put(String id, String from, {String? to, String? after}) => db
          .into(db.meds)
          .insert(
            MedsCompanion.insert(
              id: id,
              name: 'Mittel A',
              perIntake: 1,
              startDay: from,
              deletedDay: Value(to),
              restartOf: Value(after),
              updatedAt: DateTime.now(),
            ),
          );
      await put('a', '2026-01-10', to: '2026-03-01');
      await put('b', '2026-03-01', to: '2026-04-01', after: 'a');
      await put('c', '2026-05-01', after: 'b');
      expect(await marks(), [
        ('2026-01-10', 'Mittel A', false, false),
        ('2026-04-01', 'Mittel A', false, true),
        ('2026-05-01', 'Mittel A', false, false),
      ]);
      expect(
        [for (final m in await db.medMarks()) medMarkText(m)],
        [
          'Mittel A eingetragen', 'Mittel A abgesetzt', 'Mittel A wieder eingetragen', //
        ],
      );
    });
  });

  group('bleibt auf dem Handy', () {
    test('weder Tabelle noch Titel stehen im Export', () async {
      await fillSample(db, today: await db.today(), days: 20, boegen: testBoegen);
      await add('Quastenflosser', last: '2026-07-14', next: '2027-01-14');
      await db.saveLab(day: day, lab: 'Quastenflosser', note: '', lines: [line('Quastenflosser', '42')]);
      await db.saveShot(name: 'Quastenflosser', day: day);
      await db.saveFinding(day: day, title: 'Quastenflosser', place: '', note: '', photos: ['photos/health/a.jpg']);
      final texts = [await exportJsonText(db), ...(await exportCsvTexts(db, day)).values];
      expect(texts.length, greaterThan(3));
      for (final text in texts) {
        for (final word in ['Quastenflosser', ...healthTables, 'photos/health', 'refLow', 'nextDay', 'Zahnarzt']) {
          expect(text.contains(word), isFalse, reason: word);
        }
      }
    });

    Iterable<File> sources(String dir) =>
        Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart') && !f.path.contains('.g.dart'));

    test('die Akte bindet nichts mit Netz, Teilen, Kalender oder Meldungen ein', () {
      const allowed = {
        'dart:async', 'dart:convert', //
        'package:drift/drift.dart',
        'package:material_ui/material_ui.dart',
        'package:sqlite3/sqlite3.dart',
        'src/rust/api/health.dart', 'src/rust/api/food.dart', //
        'theme.dart',
        'data/cause.dart', 'data/db.dart', 'data/health.dart', 'data/health_tables.dart', 'data/photo_files.dart', //
        'cause.dart', 'db.dart', 'health.dart', 'health_tables.dart', 'photo_files.dart', //
        'day_sheet.dart', 'checkup_editor.dart', 'fields.dart', 'lab_editor.dart', 'lab_screen.dart', //
        'shot_editor.dart', 'finding_editor.dart', 'finding_screen.dart', 'practice_screen.dart', 'symbols.dart', //
        // die Kamera speichert nur auf dem Handy
        'shell/camera_screen.dart', 'shell/own_photo.dart', 'account/secure.dart', //
        'settings/area_row.dart',
        'history/form_sheet.dart',
        'history/labels.dart',
        'tasks/count_stepper.dart',
        'today/today.dart', //
        'shell/editor_page.dart', 'shell/pick_time.dart', 'shell/section_card.dart', 'shell/section_page.dart', //
        'shell/suggestions.dart', //
      };
      final files = [
        ...sources('lib/features/health'),
        File('lib/data/health.dart'),
        File('lib/data/health_tables.dart'),
      ];
      expect(files, hasLength(greaterThan(5)));
      for (final f in files) {
        for (final m in RegExp("^(?:import|export) '([^']+)'", multiLine: true).allMatches(f.readAsStringSync())) {
          expect(allowed, contains(m[1]!.replaceAll('../', '')), reason: f.path);
        }
      }
    });

    test('nur diese Dateien kennen die Tabelle', () {
      expect(
        {
          for (final f in sources('lib'))
            if (RegExp(r'\b(checkups|labReports|labValues|db\.shots|db\.findings)\b').hasMatch(f.readAsStringSync()))
              f.path,
        },
        {
          for (final name in ['db', 'db.steps', 'health', 'health_tables']) 'lib/data/$name.dart',
          // „Frag Kriegich“ sucht auch in der Akte, nur auf dem Handy
          for (final name in ['data/ask', 'data/ask_texts', 'features/ask/ask_labels', 'src/rust/api/ask'])
            'lib/$name.dart',
        },
      );
      expect(deviceTables, containsAll(healthTables));
      expect(syncTables.map((t) => t.name), isNot(anyElement(isIn(healthTables))));
    });

    test('jede Tabelle der Akte fehlt im Export', () => expect(notExported, containsAll(healthTables)));

    test('der Tausch beim Einspielen prüft jede Tabelle der Akte', () => expect(ownHealth.keys.toSet(), healthTables));
  });
}
