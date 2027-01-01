import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/internal/versioned_schema.dart';
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/calendar/calendar.dart' show appDayOf;
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/journeys.dart';
import 'package:schritt/data/pair_tables.dart';
import 'package:schritt/data/shops.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/data/trips.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/data/focus.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/health_tables.dart' show dentist;
import 'package:schritt/data/migrate.dart';
import 'package:schritt/data/outing_tables.dart';
import 'package:schritt/data/prices.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/data/pulse_tables.dart';
import 'package:schritt/src/rust/api/cabinet.dart' show CabinetKind;
import 'package:schritt/src/rust/api/energy.dart' show MeterKind;
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/wardrobe.dart' show Care;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:sqlite3/sqlite3.dart';

import 'drift/app/generated/schema.dart';
import 'fake_server.dart' show someRow;
import 'new_areas.dart' show fillCabinet, fillEnergy, fillFlyers, fillPair;

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

// die nächste Fassung, wie sie einmal aussehen könnte
class NextDb extends AppDb {
  NextDb(super.e, {super.dir});

  @override
  int get schemaVersion => 24;

  @override
  MigrationStepWithVersion get upgrades => (from, db) async {
    if (from < 23) return super.upgrades(from, db);
    await db.customStatement('ALTER TABLE goals ADD COLUMN why TEXT');
    await db.customStatement("UPDATE goals SET why = 'neu', goal = 9");
    return 24;
  };
}

// die App, wie sie Fassung 2 angelegt hat
class SecondDb extends AppDb {
  SecondDb(super.e, {super.dir});

  @override
  int get schemaVersion => 2;
}

class ThirdDb extends AppDb {
  ThirdDb(super.e, {super.dir});

  @override
  int get schemaVersion => 3;
}

class FourthDb extends AppDb {
  FourthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 4;
}

class FifthDb extends AppDb {
  FifthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 5;
}

class SixthDb extends AppDb {
  SixthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 6;
}

class SeventhDb extends AppDb {
  SeventhDb(super.e, {super.dir});

  @override
  int get schemaVersion => 7;
}

class EighthDb extends AppDb {
  EighthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 8;
}

class NinthDb extends AppDb {
  NinthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 9;
}

class TenthDb extends AppDb {
  TenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 10;
}

class EleventhDb extends AppDb {
  EleventhDb(super.e, {super.dir});

  @override
  int get schemaVersion => 11;
}

class TwelfthDb extends AppDb {
  TwelfthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 12;
}

class ThirteenthDb extends AppDb {
  ThirteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 13;
}

class FourteenthDb extends AppDb {
  FourteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 14;
}

class FifteenthDb extends AppDb {
  FifteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 15;
}

class SixteenthDb extends AppDb {
  SixteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 16;
}

class SeventeenthDb extends AppDb {
  SeventeenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 17;
}

class EighteenthDb extends AppDb {
  EighteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 18;
}

class NineteenthDb extends AppDb {
  NineteenthDb(super.e, {super.dir});

  @override
  int get schemaVersion => 19;
}

class TwentiethDb extends AppDb {
  TwentiethDb(super.e, {super.dir});

  @override
  int get schemaVersion => 20;
}

class TwentyFirstDb extends AppDb {
  TwentyFirstDb(super.e, {super.dir});

  @override
  int get schemaVersion => 21;
}

class TwentySecondDb extends AppDb {
  TwentySecondDb(super.e, {super.dir});

  @override
  int get schemaVersion => 22;
}

class BrokenDb extends NextDb {
  BrokenDb(super.e, {super.dir});

  @override
  MigrationStepWithVersion get upgrades => (from, db) async {
    await super.upgrades(from, db);
    await db.customStatement('DROP TABLE moods');
    throw StateError('mittendrin');
  };
}

class OrphanDb extends NextDb {
  OrphanDb(super.e, {super.dir});

  @override
  MigrationStepWithVersion get upgrades => (from, db) async {
    if (from < 23) return super.upgrades(from, db);
    await db.customStatement('DELETE FROM meds');
    return 24;
  };
}

class EmptyNextDb extends AppDb {
  EmptyNextDb(super.e, {super.dir});

  @override
  int get schemaVersion => 24;

  @override
  MigrationStepWithVersion get upgrades =>
      (from, db) async => from < 23 ? super.upgrades(from, db) : 24;
}

// stirbt nach der Umstellung, bevor die App etwas davon hat
class DyingNextDb extends EmptyNextDb {
  DyingNextDb(super.e, {super.dir});

  @override
  MigrationStrategy get migration {
    final next = super.migration;
    return MigrationStrategy(
      onCreate: next.onCreate,
      onUpgrade: next.onUpgrade,
      beforeOpen: (_) async => throw StateError('tot'),
    );
  }
}

class HalfDb extends AppDb {
  HalfDb(super.e, {super.dir});

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => inOneGo(this, schemaVersion, () async {
      await m.createAll();
      throw StateError('mittendrin');
    }),
  );
}

void main() {
  late Directory dir;
  late File file;
  late File copy;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('schritt_migrate_');
    file = File('test/assets/db/schritt-v1.db').copySync('${dir.path}/schritt.db');
    copy = File('${dir.path}/schritt-vor-v24.db');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  T look<T>(File f, T Function(Database raw) read) {
    final raw = sqlite3.open(f.path, mode: OpenMode.readOnly);
    unlock(raw, key);
    try {
      return read(raw);
    } finally {
      raw.close();
    }
  }

  // jede Zeile jeder Tabelle, dazu Fassung und Schema
  Map<String, Object> dump(File f) => look(f, (raw) {
    final tables = raw.select('SELECT name, sql FROM sqlite_master ORDER BY type, name');
    return {
      'fassung': raw.userVersion,
      'schema': [for (final t in tables) '${t.values}'],
      for (final t in raw.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
        t['name'] as String: [for (final row in raw.select('SELECT * FROM "${t['name']}"')) row.values],
    };
  });

  // schlägt das fehl: schemaVersion um 1 erhöhen und dart run drift_dev make-migrations laufen lassen
  test('das Schema ist so abgelegt, wie der Code es anlegt', () async {
    final db = AppDb(NativeDatabase.memory());
    expect(GeneratedHelper.versions.last, db.schemaVersion);
    expect(AppDb.newest, db.schemaVersion);
    await SchemaVerifier(GeneratedHelper())
        .migrateAndValidate(db, db.schemaVersion, options: const ValidationOptions(validateDropped: true));
    await db.close();
  });

  test('alle Indizes entstehen Wort für Wort wie bisher', () async {
    final db = AppDb(NativeDatabase.memory());
    final made = await db
        .customSelect("SELECT sql FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL ORDER BY name")
        .get();
    expect(
      [for (final row in made) row.read<String>('sql')],
      [
        'CREATE UNIQUE INDEX intakes_live ON intakes (med_id, local_day, slot_min) WHERE deleted_at IS NULL',
        'CREATE UNIQUE INDEX moods_live ON moods (day) WHERE deleted_at IS NULL',
        'CREATE INDEX pair_items_local ON pair_items (local_id)',
        "CREATE UNIQUE INDEX signs_live ON signs (kind) WHERE deleted_at IS NULL AND kind != 'own'",
        'CREATE UNIQUE INDEX sleep_live ON sleep (day) WHERE deleted_at IS NULL',
        'CREATE UNIQUE INDEX sleep_programs_live ON sleep_programs ((ended_day IS NULL)) '
            'WHERE ended_day IS NULL AND deleted_at IS NULL',
      ],
    );
    await db.close();
  });

  test('die Datei aus Fassung 1 geht auf und enthält ihre Zeilen', () async {
    final db = await AppDb.open(file, key);
    expect(await db.liveTasks(), isNotEmpty);
    expect(await db.liveMeds(), isNotEmpty);
    expect((await db.select(db.moods).get()).length, greaterThan(20));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();
  });

  // alte Zeilen stehen vorn in den neuen, neue Spalten hängen hinten an
  void kept(Map<String, Object> before, Map<String, Object> after) {
    for (final MapEntry(key: table, value: rows) in before.entries) {
      // Fassung 5 schaltet die Bereiche ein, das prüft allOn
      if (rows is! List || const ['schema', 'settings', 'area_switches'].contains(table)) continue;
      final now = (after[table]! as List).cast<List<Object?>>();
      expect(now, hasLength(rows.length), reason: table);
      for (final (i, row) in rows.cast<List<Object?>>().indexed) {
        expect(now[i].take(row.length), row, reason: table);
      }
    }
  }

  const fromV2 = ['consumption', 'symptoms', 'appetite', 'weights'];
  const fromV3 = ['session_reviews', 'task_notes', 'task_ratings', 'situations'];
  const fromV4 = ['tension_log', 'skills', 'diary_cards'];
  const fromV5 = ['rooms'];
  const fromV6 = ['dishes', 'groceries', 'ingredients', 'pots', 'meals', 'meal_plan', 'shopping'];
  const fromV8 = ['plan_items', 'task_aways'];
  const fromV9 = ['barcodes'];
  const fromV12 = ['outbox', 'clothes_asked', 'cloth_matches'];
  const fromV13 = ['lab_reports', 'lab_values', 'shots', 'findings', 'shelf_prices'];
  const fromV15 = ['proofs', 'places', 'focus_runs'];
  const fromV17 = ['shop_ticks', 'watched'];
  const fromV18 = ['wishes'];
  const fromV19 = [
    'film_marks', 'save_goals', 'save_steps', 'cars', 'car_log', 'climb_days', 'climb_picks', 'hut_days', //
    'hut_picks', 'cook_days', 'cook_runs', 'outings', 'outing_marks', 'makeovers', 'makeover_ideas',
    'pulse_hours', 'oxygen_nights', 'workouts',
  ];
  const fromV20 = ['fridge_rounds', 'pairs', 'pair_items'];
  const fromV21 = ['flyers', 'flyer_offers', 'flyer_names'];
  const fromV22 = ['cabinet_items', 'energy_deals', 'meters', 'meter_readings', 'meter_rates'];
  const fromV10 = [
    'sleep_programs', 'money_items', 'balances', 'expenses', 'ways', 'trips', //
    'gift_people', 'gifts', 'ideas', 'idea_log', 'clothes', 'clothes_log', 'plants', 'plant_log',
    'receipts',
    'receipt_lines',
    'receipt_names',
    'receipt_drafts',
    'purchases',
    'grocery_marks',
    'stash_items',
    'shops',
    'week_items', 'visits', 'visit_steps', 'signs', 'sign_days', 'sign_notes', 'small_views',
    'journeys', 'bath_steps', 'bath_rounds', 'topics', 'morsels', 'month_photos', 'month_skips', 'walks',
  ];
  // Kalorien ab Werk aus, ohne Ziel und Körperdaten; rot erst, wenn Mika sie einschaltet
  const kcalPrefs = [0, 1, null, null, null, null, null];
  // Filme ohne Grenze, Sparen mit 100 € Rest, Auto, Bergtour, Hütte, Vorkochen, Ausflug, Zimmer, Puls, Frag Kriegich
  const prefs20 = [null, null, 1, 10000, null, 1, 1, 1, null, null, 1, 1, 1, 1, 1, 1];
  // Kühlschrank auf mit leerer Nie-Liste, Preise mit zweitem Laden ab 5 €, Zu zweit
  const prefs21 = [1, '[]', 1, 500, 1];
  // Hausapotheke, Himmel, Strom und Heizung ohne Aufgabe
  const prefs22 = [1, 1, 1, null];
  // Schlafprogramm, Geld mit Monatsbeginn am letzten Tag, Losgehen, Geschenke, Ideen, Kleidung, Pflanzen, Akte,
  // geht bald leer, Vorrat, Einkaufen, Woche mit 20 min und Ruhetag Sonntag, Besuch, Mein Plan,
  // Wegfahren, Bad mit Musik ohne Aufgabe und Friseur alle 6 Wochen, Etwas Neues, Dein Monat, Deine Wege, Kassenbons,
  // Büro ordentlich, Heute Abend läuft
  const areaPrefs = [
    1, 1, 31, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, null, 7, 1, 1, 2, 14, //
    1, 1, 1, null, 6, null, null, null, 1, 1, 1,
    1, 'neat', 1, ...prefs20, ...prefs21, ...prefs22,
  ];

  const dentistOnly = [('Zahnarzt', dentist, 6, null)];

  // Haushalt soll immer da sein
  const homeOnly = [('Hackfleisch', false, null), ('Klopapier', true, null)];

  Future<void> allOn(AppDb db, {required bool wake}) async {
    final p = await db.prefs();
    expect([
      p.moodOn, p.sleepOn, p.sleepDiaryOn, p.consumptionOn, p.symptomsOn, p.bodyOn, p.apptsOn, p.weekReviewOn, //
      p.anxietyOn,
      p.activitiesOn,
      p.sessionOn,
      p.homeworkOn,
      p.situationsOn,
      p.ratingsOn,
      p.dbtOn,
      p.questionnairesOn, //
      p.householdOn,
      p.foodOn,
      p.sleepPlanOn,
      p.moneyOn,
      p.tripsOn,
      p.giftsOn,
      p.ideasOn,
      p.wardrobeOn,
      p.plantsOn,
      p.healthOn,
      p.lowOn,
      p.stashOn,
      p.shopOn,
      p.weekPlanOn,
      p.visitOn,
      p.signsOn,
      p.journeyOn,
      p.bathOn,
      p.learnOn,
      p.monthOn,
      p.mapOn,
      p.tvOn,
      p.savingsOn,
      p.carOn,
      p.climbOn,
      p.hutOn,
      p.batchOn,
      p.outingsOn,
      p.makeoverOn,
      p.pulseOn,
      p.pulseShown,
      p.askOn,
      p.fridgeOn,
      p.pricesOn,
      p.togetherOn,
      p.cabinetOn,
      p.skyOn,
      p.energyOn,
    ], everyElement(isTrue));
    expect([for (final c in await db.liveCheckups()) (c.title, c.preset, c.months, c.lastDay)], dentistOnly);
    expect((p.wakeOn, p.calendarOn, p.watchOn, p.tensionAt, p.openedAt), (wake, false, false, 70, null));
    expect(p.questionnaires, '["who5","phq9","gad7"]');
    final today = appDayOf(DateTime.now(), p.dayStartMin);
    expect(await db.medsOn(today), isTrue);
    expect([for (final f in await db.liveDiaryFields()) f.position], List.generate(8, (i) => i));
  }

  void addAlarm() {
    const at = '2026-12-01T08:00:00.000Z';
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute("INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')")
      ..execute("INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at) VALUES ('f', 390, 31, 'w', '$at')")
      ..close();
  }

  // eine Reihe entstünde sonst ungefragt aus einem alten Wecker, der Gegenstand bleibt gespeichert
  Future<void> singleAlarms(AppDb db) async {
    final all = await db.select(db.alarms).get();
    expect(all, isNotEmpty);
    expect({for (final a in all) (a.count, a.gapMin, a.shuffle, a.targetId)}, {(1, 5, true, 'w')});
  }

  test('von Fassung 1 auf 23: alte Zeilen unverändert, neue Bereiche an und leer', () async {
    addAlarm();
    final before = dump(file);
    final db = await AppDb.open(file, key);
    await allOn(db, wake: false);
    expect({for (final t in await db.allTasks()) t.homework}, {false});
    await singleAlarms(db);
    final nights = await db.select(db.sleep).get();
    expect(nights, isNotEmpty);
    expect({for (final n in nights) (n.source, n.bedAt, n.rested)}, {(SleepSource.manual, null, null)});
    expect({for (final m in await db.select(db.moods).get()) m.elevated}, {null});
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    for (final table in [
      ...fromV2,
      ...fromV3,
      ...fromV4,
      ...fromV5,
      ...fromV6,
      ...fromV8,
      ...fromV9,
      ...fromV10,
      ...fromV12,
      ...fromV13,
      ...fromV17,
      ...fromV18,
      ...fromV19,
      ...fromV20,
      ...fromV21,
      ...fromV22,
    ]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 2 auf 23: was in Fassung 2 eingetragen wurde, bleibt', () async {
    final second = await AppDb.openAs(file, key, SecondDb.new);
    // die Abfragen von drift kennen schon die neueste Fassung, darum roh
    const at = '2026-12-01T08:00:00.000Z';
    for (final sql in [
      'UPDATE settings SET sleep_diary_on = 1, body_on = 1',
      "INSERT INTO consumption (id, day, kind, amount, updated_at) VALUES ('k', '2036-12-01', 'caffeine', 2, '$at')",
      "INSERT INTO symptoms (id, day, kind, strength, updated_at) VALUES ('b', '2036-12-01', 'head', 0, '$at')",
      "INSERT INTO appetite (id, day, level, updated_at) VALUES ('a', '2036-12-01', 3, '$at')",
      "INSERT INTO weights (id, day, weight_g, updated_at) VALUES ('g', '2036-12-01', 80500, '$at')",
      "INSERT INTO sleep (id, day, minutes, source, rested, updated_at) VALUES ('n', '2036-12-01', 400, 'diary', 4, '$at')",
      "INSERT INTO anxiety_log (id, at, day, strength, updated_at) VALUES ('x', '$at', '2036-12-01', 6, '$at')",
      "INSERT INTO activities (id, name, updated_at) VALUES ('s', 'Spazieren', '$at')",
      'INSERT INTO activity_log (id, activity_id, day, started_at, before, updated_at) '
          "VALUES ('l', 's', '2036-12-01', '$at', 2, '$at')",
    ]) {
      await second.customStatement(sql);
    }
    await second.close();
    addAlarm();
    final before = dump(file);
    expect(before['fassung'], 2);

    final db = await AppDb.open(file, key);
    await allOn(db, wake: false);
    await singleAlarms(db);
    expect((await db.anxietyBetween('2036-12-01', '2036-12-01')).single.after, isNull);
    final entry = (await db.activityLogBetween('2036-12-01', '2036-12-01')).single;
    expect((entry.before, entry.mastery, entry.pleasure), (2, null, null));
    expect((await db.weightsBetween('2036-12-01', '2036-12-01')).single.weightG, 80500);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    for (final table in [...fromV3, ...fromV4, ...fromV5, ...fromV6, ...fromV8, ...fromV9, ...fromV10, ...fromV12]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 3 auf 23: Therapie-Einträge bleiben, alte Wecker bleiben Einzelwecker', () async {
    final third = await AppDb.openAs(file, key, ThirdDb.new);
    const at = '2026-12-10T08:00:00.000Z';
    final task = (await third.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    for (final sql in [
      'UPDATE settings SET session_on = 1, homework_on = 1, situations_on = 1, ratings_on = 1',
      "UPDATE tasks SET homework = 1 WHERE id = '$task'",
      "INSERT INTO appointments (id, title, at, kind, updated_at) VALUES ('t', 'Frau Kranz', '$at', 'therapy', '$at')",
      'INSERT INTO session_reviews (id, appointment_id, understood, overall, takeaway, updated_at) '
          "VALUES ('r', 't', 4, 5, 'Kleine Schritte', '$at')",
      "INSERT INTO task_notes (id, task_id, day, note, updated_at) VALUES ('n', '$task', '2036-12-10', 'Ging', '$at')",
      'INSERT INTO task_ratings (id, task_id, day, mastery, updated_at) '
          "VALUES ('b', '$task', '2036-12-10', 6, '$at')",
      'INSERT INTO situations (id, at, day, situation, feeling, strength, updated_at) '
          "VALUES ('s', '$at', '2036-12-10', 'Volle Bahn', 'Enge', 6, '$at')",
      "INSERT INTO consumption (id, day, kind, amount, updated_at) VALUES ('k', '2036-12-10', 'caffeine', 2, '$at')",
      "INSERT INTO appetite (id, day, level, updated_at) VALUES ('a', '2036-12-10', 3, '$at')",
      'INSERT INTO anxiety_log (id, at, day, strength, after, updated_at) '
          "VALUES ('x', '$at', '2036-12-10', 6, 2, '$at')",
    ]) {
      await third.customStatement(sql);
    }
    await third.close();
    addAlarm();
    final before = dump(file);
    expect(before['fassung'], 3);

    final db = await AppDb.open(file, key);
    await allOn(db, wake: false);
    await singleAlarms(db);
    expect((await db.situationsBetween('2036-12-10', '2036-12-10')).single.feeling, 'Enge');
    expect((await db.taskRatingsBetween('2036-12-10', '2036-12-10')).single.mastery, 6);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    for (final table in [...fromV4, ...fromV5, ...fromV6, ...fromV8, ...fromV9, ...fromV10, ...fromV12]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 4 auf 23: Bereiche einmal an, Medikamente ab heute, danach gilt die eigene Wahl', () async {
    final fourth = await AppDb.openAs(file, key, FourthDb.new);
    const at = '2026-12-20T08:00:00.000Z';
    for (final sql in [
      'DELETE FROM area_switches',
      'DELETE FROM alarms',
      'UPDATE settings SET quiet_from_min = 1380, quiet_to_min = 510, daily_goal = 2, day_start_min = 300, '
          'mood_on = 0, dbt_on = 0, wake_on = 0, questionnaires_on = 0, '
          "questionnaires = '[\"pss10\"]'",
      "INSERT INTO diary_fields (id, label, kind, position, updated_at) VALUES ('d', 'Stolz', 'feeling', 0, '$at')",
    ]) {
      await fourth.customStatement(sql);
    }
    await fourth.close();
    final before = dump(file);
    expect(before['fassung'], 4);

    var db = await AppDb.open(file, key);
    var prefs = await db.prefs();
    expect([prefs.moodOn, prefs.dbtOn, prefs.wakeOn, prefs.questionnairesOn], everyElement(isTrue));
    expect((prefs.quietFromMin, prefs.quietToMin, prefs.dailyGoal, prefs.dayStartMin), (1380, 510, 2, 300));
    // eine eigene Auswahl bleibt
    expect(prefs.questionnaires, '["pss10"]');
    expect([for (final f in await db.liveDiaryFields()) f.label], ['Stolz']);
    final switches = await db.select(db.areaSwitches).get();
    final today = appDayOf(DateTime.now(), prefs.dayStartMin);
    expect([for (final s in switches) (s.on, s.fromDay)], [(true, today)]);
    final yesterday = DateTime.parse('${today}T12:00Z').subtract(const Duration(days: 1));
    expect(await db.medsOn(yesterday.toIso8601String().substring(0, 10)), isFalse);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.savePrefs(const SettingsCompanion(moodOn: Value(false), wakeOn: Value(false)));
    await db.setMedsOn(false, today);
    await db.close();
    kept(before, dump(file));
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);

    db = await AppDb.open(file, key);
    prefs = await db.prefs();
    expect([prefs.moodOn, prefs.wakeOn, await db.medsOn(today)], everyElement(isFalse));
    await db.close();
  });

  test('von Fassung 5 auf 23: Bereiche bleiben, wie sie sind, Nächte ohne Meldung der Uhr', () async {
    final fifth = await AppDb.openAs(file, key, FifthDb.new);
    const at = '2026-12-21T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET mood_on = 0, opened_at = '$at'",
      'INSERT INTO sleep (id, day, minutes, source, bed_at, up_at, awake_min, rested, updated_at) '
          "VALUES ('n', '2036-12-01', 400, 'diary', '$at', '$at', 20, 4, '$at')",
    ]) {
      await fifth.customStatement(sql);
    }
    await fifth.close();
    final before = dump(file);
    expect(before['fassung'], 5);

    final db = await AppDb.open(file, key);
    final p = await db.prefs();
    expect((p.moodOn, p.sleepOn, p.watchOn, p.openedAt == null), (false, true, false, false));
    final night = (await db.sleepBetween('2036-12-01', '2036-12-01')).single;
    expect((night.minutes, night.source, night.rested), (400, SleepSource.diary, 4));
    expect({for (final n in await db.select(db.sleep).get()) n.watchMin}, {null});
    expect(await db.lastWatchNight(), isNull);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();
    final after = dump(file);
    // die neuen Spalten hängen hinten an, auch bei den Einstellungen
    for (final table in ['settings', 'area_switches', 'sleep']) {
      final rows = (after[table]! as List).cast<List<Object?>>();
      expect([for (final row in rows) row.take((before[table]! as List<List<Object?>>).first.length)], before[table]);
    }
    kept(before, after);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 5 auf 23: Haushalt an und leer, eigene Wahl und alte Aufgaben unverändert', () async {
    final fifth = await AppDb.openAs(file, key, FifthDb.new);
    const at = '2026-12-21T08:00:00.000Z';
    final task = (await fifth.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    for (final sql in [
      "UPDATE settings SET mood_on = 0, sleep_on = 0, wake_on = 1, opened_at = '$at', tension_at = 60",
      "UPDATE tasks SET homework = 1, area = 'haushalt', repeat_kind = 'everyNDays', every_n = 9 "
          "WHERE id = '$task'",
      "INSERT INTO tension_log (id, at, day, value, updated_at) VALUES ('t', '$at', '2036-12-21', 40, '$at')",
      "INSERT INTO skills (id, name, high, position, updated_at) VALUES ('s', 'Tee kochen', 0, 0, '$at')",
      'INSERT INTO diary_cards (id, day, "values", acted, skills, updated_at) '
          "VALUES ('d', '2036-12-21', '{}', '[]', '[]', '$at')",
    ]) {
      await fifth.customStatement(sql);
    }
    await fifth.close();
    final before = dump(file);
    expect(before['fassung'], 5);

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.householdOn, prefs.moodOn, prefs.sleepOn, prefs.wakeOn), (true, false, false, true));
    expect((prefs.tensionAt, prefs.openedAt?.toUtc()), (60, DateTime.parse(at)));
    expect({for (final t in await db.allTasks()) (t.roomId, t.minutes)}, {(null, null)});
    final old = (await db.allTasks()).firstWhere((t) => t.id == task);
    expect((old.homework, old.repeatKind, old.everyN), (true, RepeatKind.everyNDays, 9));
    expect(await db.liveRooms(), isEmpty);
    expect((prefs.foodOn, (await db.liveDishes()).length), (true, 0));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['area_switches'], before['area_switches']);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 6 auf 23: Essen an und leer, Räume und eigene Wahl unverändert', () async {
    final sixth = await AppDb.openAs(file, key, SixthDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    final task = (await sixth.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    for (final sql in [
      "UPDATE settings SET household_on = 0, watch_on = 1, mood_on = 0, opened_at = '$at', day_start_min = 300",
      "INSERT INTO rooms (id, name, position, updated_at) VALUES ('r', 'Bad', 0, '$at')",
      "UPDATE tasks SET room_id = 'r', minutes = 10 WHERE id = '$task'",
      "INSERT INTO sleep (id, day, minutes, source, watch_min, updated_at) VALUES ('n', '2036-12-01', 400, 'watch', 400, '$at')",
    ]) {
      await sixth.customStatement(sql);
    }
    await sixth.close();
    final before = dump(file);
    expect(before['fassung'], 6);

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.foodOn, prefs.householdOn, prefs.watchOn, prefs.moodOn), (true, false, true, false));
    expect((prefs.dayStartMin, prefs.openedAt?.toUtc()), (300, DateTime.parse(at)));
    expect((await db.liveRooms()).single.name, 'Bad');
    final old = (await db.allTasks()).firstWhere((t) => t.id == task);
    expect((old.roomId, old.minutes), ('r', 10));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // die neuen Tabellen nehmen gleich etwas an
    await db
        .into(db.dishes)
        .insert(DishesCompanion.insert(id: 'b', name: 'Brot', effort: Effort.none, updatedAt: DateTime.parse(at)));
    await db.planDish('2036-12-01', 'b');
    expect((await db.planBetween('2036-12-01', '2036-12-01')).single.$2.name, 'Brot');
    await db.customStatement('DELETE FROM meal_plan');
    await db.customStatement('DELETE FROM dishes');
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['area_switches'], before['area_switches']);
    final settings = (after['settings']! as List<List<Object?>>).single;
    final was = (before['settings']! as List<List<Object?>>).single;
    expect(
      [settings.take(was.length), settings.skip(was.length)],
      [
        was,
        [1, null, null, ...kcalPrefs, ...areaPrefs],
      ],
    );
    for (final table in [...fromV6, ...fromV8, ...fromV9, ...fromV10, ...fromV12]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 7 auf 23: jeder Wecker wechselt den Gegenstand, sonst bleibt alles', () async {
    final seventh = await AppDb.openAs(file, key, SeventhDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET wake_on = 1, food_on = 0, opened_at = '$at'",
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('k', 'Kaffeemaschine', 0.7, '$at')",
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, escape_min, "on", count, gap_min, updated_at) '
          "VALUES ('r', 390, 31, 'w', 7, 1, 4, 5, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, "on", updated_at) '
          "VALUES ('s', 540, 96, 'k', 0, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, updated_at, deleted_at) '
          "VALUES ('x', 600, 96, 'k', '$at', '$at')",
      "INSERT INTO dishes (id, name, effort, updated_at) VALUES ('b', 'Brot', 'none', '$at')",
    ]) {
      await seventh.customStatement(sql);
    }
    await seventh.close();
    final before = dump(file);
    expect(before['fassung'], 7);

    final db = await AppDb.open(file, key);
    expect(
      [for (final a in await db.liveAlarms()) (a.id, a.shuffle, a.targetId, a.on, a.count, a.escapeMin)],
      [('r', true, 'w', true, 4, 7), ('s', true, 'k', false, 1, 5)],
    );
    final prefs = await db.prefs();
    expect((prefs.wakeOn, prefs.foodOn), (true, false));
    expect((await db.liveDishes()).single.name, 'Brot');
    expect(await db.shuffleNews(), isTrue);
    await db.dismissHint('2027-01-01', 'wake-row');
    await db.undoHint('2027-01-01', 'wake-row');
    expect(await db.shuffleNews(), isTrue);
    await db.closeShuffleNews();
    expect(await db.shuffleNews(), isFalse);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, null, null, ...kcalPrefs, ...areaPrefs],
    ]);
    expect(after['area_switches'], before['area_switches']);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 8 auf 23: Medikamente mit festen Zeiten, nichts verschoben, alles andere unverändert', () async {
    final eighth = await AppDb.openAs(file, key, EighthDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    final task = (await eighth.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    for (final sql in [
      "UPDATE settings SET food_on = 0, dbt_on = 0, opened_at = '$at', day_start_min = 300",
      "UPDATE tasks SET repeat_kind = 'everyNDays', every_n = 9, note = 'alt' WHERE id = '$task'",
      'INSERT INTO meds (id, name, dose, per_intake, start_day, deleted_day, updated_at, deleted_at) '
          "VALUES ('m1', 'Altmittel', '50 mg', 0.5, '2036-11-01', '2036-11-20', '$at', '$at')",
      'INSERT INTO meds (id, name, dose, per_intake, start_day, restart_of, updated_at) '
          "VALUES ('m2', 'Altmittel', '100 mg', 1, '2036-12-01', 'm1', '$at')",
      "INSERT INTO med_slots (id, med_id, from_day, slots, updated_at) VALUES ('z', 'm2', '2036-12-01', '[480]', '$at')",
      'INSERT INTO intakes (id, med_id, local_day, slot_min, amount, taken_at, updated_at) '
          "VALUES ('e', 'm2', '2036-12-02', 480, 1, '$at', '$at')",
      'INSERT INTO dose_changes (id, med_id, day, from_dose, to_dose, from_per_intake, to_per_intake, updated_at) '
          "VALUES ('d', 'm2', '2036-12-05', '50 mg', '100 mg', 1, 1, '$at')",
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, shuffle, updated_at) '
          "VALUES ('f', 390, 31, 'w', 0, '$at')",
      "INSERT INTO hints_dismissed (day, what) VALUES ('9999-12-31', 'shuffle-news')",
      "INSERT INTO rooms (id, name, position, updated_at) VALUES ('r', 'Bad', 0, '$at')",
      "INSERT INTO dishes (id, name, effort, updated_at) VALUES ('b', 'Brot', 'none', '$at')",
      "INSERT INTO meal_plan (id, day, dish_id, updated_at) VALUES ('p', '2036-12-02', 'b', '$at')",
      "INSERT INTO skills (id, name, high, position, updated_at) VALUES ('s', 'Tee kochen', 0, 0, '$at')",
    ]) {
      await eighth.customStatement(sql);
    }
    await eighth.close();
    final before = dump(file);
    expect(before['fassung'], 8);

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect(
      (prefs.foodOn, prefs.dbtOn, prefs.dayStartMin, prefs.region, prefs.backDay),
      (false, false, 300, null, null),
    );
    final meds = await db.select(db.meds).get();
    expect(meds, hasLength(3));
    expect({for (final m in meds) (m.asNeeded, m.maxIn24h)}, {(false, null)});
    expect({for (final t in await db.allTasks()) t.cue}, {''});
    expect(await db.aways(), isEmpty);
    expect(await db.livePlanItems(PlanStage.crisis), isEmpty);
    expect((await db.liveAlarms()).single.shuffle, isFalse);
    expect(await db.shuffleNews(), isTrue);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // die neuen Tabellen nehmen gleich etwas an
    await db.savePlanItem(stage: PlanStage.crisis, kind: PlanKind.help, body: 'Rausgehen');
    await db
        .into(db.taskAways)
        .insert(TaskAwaysCompanion.insert(id: 'v', taskId: task, fromDay: '2036-12-01', updatedAt: DateTime.parse(at)));
    expect((await db.aways())[task], hasLength(1));
    await db.customStatement('DELETE FROM plan_items');
    await db.customStatement('DELETE FROM task_aways');
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, null, null, ...kcalPrefs, ...areaPrefs],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in [...fromV8, ...fromV9, ...fromV10, ...fromV12]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 9 auf 23: Kalorien aus, alte Töpfe und Mahlzeiten bleiben lesbar', () async {
    final ninth = await AppDb.openAs(file, key, NinthDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    final task = (await ninth.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    const parts = '[{"name":"Hackfleisch","amount":400.0,"unit":"g","groceryId":"h"},{"name":"Salz"}]';
    for (final sql in [
      "UPDATE settings SET food_on = 1, body_on = 0, region = 'nw', back_day = '2036-11-01', day_start_min = 300",
      "INSERT INTO dishes (id, name, effort, updated_at) VALUES ('c', 'Chili', 'cook', '$at')",
      "INSERT INTO groceries (id, name, kind, updated_at) VALUES ('h', 'Hackfleisch', 'food', '$at')",
      'INSERT INTO ingredients (id, dish_id, position, raw, name, amount, unit, grocery_id, updated_at) '
          "VALUES ('z', 'c', 0, '400 g Hackfleisch', 'Hackfleisch', 400, 'g', 'h', '$at')",
      'INSERT INTO pots (id, day, dish_id, name, servings, parts, updated_at) '
          "VALUES ('t', '2036-12-01', 'c', 'Chili', 2, '$parts', '$at')",
      'INSERT INTO meals (id, day, name, dish_id, pot_id, share, share_kind, liked, updated_at) '
          "VALUES ('m', '2036-12-01', 'Chili', 'c', 't', 1.5, 'portion', 3, '$at')",
      "INSERT INTO meal_plan (id, day, dish_id, updated_at) VALUES ('p', '2036-12-02', 'c', '$at')",
      "INSERT INTO shopping (id, grocery_id, origin, updated_at) VALUES ('e', 'h', 'dish', '$at')",
      "INSERT INTO weights (id, day, weight_g, updated_at) VALUES ('g', '2036-12-01', 80500, '$at')",
      "INSERT INTO plan_items (id, stage, kind, body, position, updated_at) VALUES ('r', 'crisis', 'help', 'Raus', 0, '$at')",
      "INSERT INTO task_aways (id, task_id, from_day, updated_at) VALUES ('v', '$task', '2036-12-01', '$at')",
    ]) {
      await ninth.customStatement(sql);
    }
    await ninth.close();
    final before = dump(file);
    expect(before['fassung'], 9);

    final db = await AppDb.open(file, key);
    expect((await db.potsBetween('2036-12-01', '2036-12-01')).single.parts, parts);
    expect((await db.liveMeals()).single.share, 1.5);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // die neue Tabelle nimmt gleich etwas an, jede Nummer nur einmal
    const pack = "INSERT INTO barcodes (id, ean, grocery_id, updated_at) VALUES (?, '4001', 'h', '$at')";
    await db.customStatement(pack, ['a']);
    await expectLater(db.customStatement(pack, ['b']), throwsA(anything));
    await db.customStatement('DELETE FROM barcodes');
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...kcalPrefs, ...areaPrefs],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final (table, added) in [
      ('ingredients', [null]),
      ('groceries', [null, null, null, null, 0, null, null, null, null]),
      ('pots', [null]),
      ('meals', [null, null, null, 0, null, null, null, null, null, null]),
    ]) {
      final row = (after[table]! as List<List<Object?>>).single;
      expect(row.skip((before[table]! as List<List<Object?>>).single.length), added, reason: table);
    }
    for (final table in [...fromV9, ...fromV10, ...fromV12]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 10 auf 23: neue Bereiche leer, Wecker, Medikamente, Erinnerungen und Nächte wie vorher', () async {
    final tenth = await AppDb.openAs(file, key, TenthDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    final task = (await tenth.customSelect('SELECT id FROM tasks LIMIT 1').getSingle()).read<String>('id');
    String night(String id, String day, String source, int? watch) =>
        'INSERT INTO sleep (id, day, minutes, source, bed_at, up_at, watch_min, rested, updated_at) '
        "VALUES ('$id', '$day', 420, '$source', '$at', '$at', $watch, 3, '$at')";
    for (final sql in [
      'UPDATE settings SET wake_on = 1, reminders_on = 1, quiet_from_min = 1380, quiet_to_min = 510, '
          "daily_goal = 2, day_start_min = 300, kcal_on = 1, kcal_goal = 2100, region = 'nw', opened_at = '$at'",
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, escape_min, "on", count, gap_min, shuffle, updated_at) '
          "VALUES ('r', 390, 31, 'w', 7, 1, 4, 5, 0, '$at')",
      "INSERT INTO meds (id, name, dose, per_intake, start_day, updated_at) "
          "VALUES ('m', 'Testmittel', '50 mg', 1, '2036-12-01', '$at')",
      "INSERT INTO med_slots (id, med_id, from_day, slots, updated_at) VALUES ('z', 'm', '2036-12-01', '[480]', '$at')",
      'INSERT INTO intakes (id, med_id, local_day, slot_min, amount, taken_at, updated_at) '
          "VALUES ('e', 'm', '2036-12-02', 480, 1, '$at', '$at')",
      "UPDATE tasks SET reminder_level = 'persistent', time_min = 600, note = 'alt' WHERE id = '$task'",
      "INSERT INTO appointments (id, title, at, kind, updated_at) VALUES ('t', 'Blutabnahme', '$at', 'other', '$at')",
      "INSERT INTO groceries (id, name, kind, updated_at) VALUES ('h', 'Hackfleisch', 'food', '$at')",
      "INSERT INTO groceries (id, name, kind, updated_at) VALUES ('k', 'Klopapier', 'household', '$at')",
      "INSERT INTO barcodes (id, ean, grocery_id, updated_at) VALUES ('b', '4001', 'h', '$at')",
      "INSERT INTO meals (id, day, name, kcal_min, kcal_max, updated_at) "
          "VALUES ('s', '2036-12-02', 'Suppe', 300, 400, '$at')",
      night('eigen', '2036-12-01', 'diary', null),
      night('uhr', '2036-12-02', 'watch', 400),
      night('beide', '2036-12-03', 'diary', 400),
      night('hand', '2036-12-04', 'manual', null),
    ]) {
      await tenth.customStatement(sql);
    }
    await tenth.close();
    final before = dump(file);
    expect(before['fassung'], 10);

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.sleepPlanOn, prefs.moneyOn, prefs.moneyStartDay, prefs.tripsOn), (true, true, 31, true));
    expect((prefs.giftsOn, prefs.ideasOn), (true, true));
    expect((prefs.wardrobeOn, prefs.plantsOn, prefs.healthOn), (true, true, true));
    expect((prefs.lowOn, prefs.stashOn, prefs.shopOn, prefs.mapOn), (true, true, true, true));
    expect([for (final g in await db.liveGroceries()) (g.name, g.keep, g.aisle)], unorderedEquals(homeOnly));
    final meal = (await db.liveMeals()).single;
    expect((meal.stashId, meal.stashTook, meal.kcalMin, meal.kcalMax), (null, 0, 300, 400));
    expect((prefs.weekPlanOn, prefs.visitOn, prefs.signsOn), (true, true, true));
    expect(await db.liveSigns(), isEmpty);
    expect((prefs.journeyOn, prefs.bathOn, prefs.learnOn, prefs.monthOn), (true, true, true, true));
    expect((prefs.bathMusic, prefs.bathTaskId, prefs.barberWeeks, prefs.barberQuiet), (true, null, 6, null));
    expect([for (final c in await db.liveCheckups()) (c.title, c.preset, c.months, c.lastDay)], dentistOnly);
    await db.customStatement('DELETE FROM checkups');
    expect(
      [for (final n in await db.sleepBetween('2036-12-01', '2036-12-04')) (n.id, n.timesOwn)],
      [('eigen', true), ('uhr', false), ('beide', false), ('hand', false)],
    );
    expect(
      [for (final a in (await db.activeWake()).alarms) (a.id, a.timeMin, a.count, a.escapeMin, a.shuffle, a.targetId)],
      [('r', 390, 4, 7, false, 'w')],
    );
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // jede neue Tabelle nimmt gleich etwas an, ein zweites laufendes Programm nicht
    const run =
        'INSERT INTO sleep_programs (id, start_day, until_day, up_min, floor_min, updated_at) '
        "VALUES (?, '2036-12-01', '2037-01-11', 1200, 480, '$at')";
    await db.customStatement(run, ['a']);
    await expectLater(db.customStatement(run, ['b']), throwsA(anything));
    for (final sql in [
      "INSERT INTO money_items (id, title, flow, cents, anchor_day, updated_at) "
          "VALUES ('a', 'Strom', 'cost', 100, '2036-12-01', '$at')",
      "INSERT INTO balances (id, day, at, cents, updated_at) VALUES ('a', '2036-12-01', '$at', 100, '$at')",
      "INSERT INTO expenses (id, day, at, cents, updated_at) VALUES ('a', '2036-12-01', '$at', 100, '$at')",
      "INSERT INTO ways (id, name, minutes, updated_at) VALUES ('a', 'Amt', 20, '$at')",
      'INSERT INTO trips (id, title, at, way_id, way_min, ready_min, breakfast_min, buffer_min, updated_at) '
          "VALUES ('a', 'Amt', '$at', 'a', 20, 20, 0, 10, '$at')",
      "INSERT INTO gift_people (id, name, updated_at) VALUES ('a', 'Oma', '$at')",
      "INSERT INTO gifts (id, person_id, what, updated_at) VALUES ('a', 'a', 'Buch', '$at')",
      "INSERT INTO ideas (id, title, kind, updated_at) VALUES ('a', 'Park', 'place', '$at')",
      "INSERT INTO idea_log (id, idea_id, day, updated_at) VALUES ('a', 'a', '2036-12-01', '$at')",
      "INSERT INTO clothes (id, name, part, added_day, updated_at) VALUES ('a', 'Jeans', 'bottom', '2036-12-01', '$at')",
      "INSERT INTO clothes_log (id, cloth_id, day, at, what, updated_at) "
          "VALUES ('a', 'a', '2036-12-01', '$at', 'worn', '$at')",
      "INSERT INTO plants (id, name, added_day, updated_at) VALUES ('a', 'Monstera', '2036-12-01', '$at')",
      "INSERT INTO plant_log (id, plant_id, day, at, what, updated_at) "
          "VALUES ('a', 'a', '2036-12-01', '$at', 'watered', '$at')",
      "INSERT INTO checkups (id, title, updated_at) VALUES ('a', 'Sehtest', '$at')",
      "INSERT INTO receipts (id, shop, shop_key, day, total_cents, updated_at) "
          "VALUES ('a', 'Rewe', 'REWE', '2036-12-01', 379, '$at')",
      "INSERT INTO receipt_lines (id, receipt_id, position, raw, kind, grocery_id, cents, updated_at) "
          "VALUES ('a', 'a', 0, 'KLOPAPIER', 'goods', 'k', 379, '$at')",
      "INSERT INTO receipt_names (id, shop_key, raw_key, grocery_id, updated_at) "
          "VALUES ('a', 'REWE', 'KLOPAPIER', 'k', '$at')",
      "INSERT INTO receipt_drafts (id, created_at, updated_at) VALUES ('a', '$at', '$at')",
      "INSERT INTO purchases (id, grocery_id, day, line_id, updated_at) VALUES ('a', 'k', '2036-12-01', 'a', '$at')",
      "INSERT INTO grocery_marks (id, grocery_id, day, kind, updated_at) VALUES ('a', 'k', '2036-12-01', 'empty', '$at')",
      "INSERT INTO stash_items (id, kind, name, place, since_day, updated_at) "
          "VALUES ('a', 'food', 'Suppe', 'freezer', '2036-12-01', '$at')",
      "INSERT INTO shops (id, name, updated_at) VALUES ('a', 'Rewe', '$at')",
      "INSERT INTO week_items (id, day, task_id, updated_at) VALUES ('a', '2036-12-01', '$task', '$at')",
      "INSERT INTO visits (id, at, serve, must_only, updated_at) VALUES ('a', '$at', 'coffee', 0, '$at')",
      'INSERT INTO visit_steps (id, visit_id, title, day, minutes, must, updated_at) '
          "VALUES ('a', 'a', 'Lüften', '2036-12-01', 5, 1, '$at')",
      "INSERT INTO signs (id, kind, days, from_day, updated_at) VALUES ('a', 'left', 3, '2036-12-01', '$at')",
      "INSERT INTO sign_days (sign_id, day, yes, updated_at) VALUES ('a', '2036-12-01', 1, '$at')",
      "INSERT INTO sign_notes (id, day, sign_ids, answer, updated_at) "
          "VALUES ('a', '2036-12-01', '[\"a\"]', 'no', '$at')",
      "INSERT INTO small_views (id, from_day, to_day, updated_at) VALUES ('a', '2036-12-01', '2036-12-03', '$at')",
      "INSERT INTO journeys (id, start_day, end_day, updated_at) VALUES ('a', '2036-12-28', '2037-01-02', '$at')",
      'INSERT INTO bath_steps (id, part, name, secs, in_long, in_short, in_two, position, updated_at) '
          "VALUES ('a', 'teeth', 'Zähne putzen', 120, 1, 1, 1, 0, '$at')",
      "INSERT INTO bath_rounds (id, day, length, done_at, updated_at) VALUES ('a', '2036-12-01', 'long', '$at', '$at')",
      "INSERT INTO topics (id, name, active, updated_at) VALUES ('a', 'Weltraum', 1, '$at')",
      'INSERT INTO morsels (id, topic_id, position, title, body, short, sources, updated_at) '
          "VALUES ('a', 'a', 0, 'Mond', 'Lang', 'Kurz', '[]', '$at')",
      "INSERT INTO month_photos (id, day, path, updated_at) VALUES ('a', '2036-12-01', 'photos/month/a.jpg', '$at')",
      "INSERT INTO month_skips (id, month, key, updated_at) VALUES ('a', '2036-12', 'seen', '$at')",
      "INSERT INTO walks (id, day, started_at, line, updated_at) VALUES ('a', '2036-12-01', '$at', '[]', '$at')",
    ]) {
      await db.customStatement(sql);
    }
    // von jeder gemessenen Art lebt nur ein Zeichen
    await expectLater(
      db.customStatement(
        "INSERT INTO signs (id, kind, days, from_day, updated_at) VALUES ('b', 'left', 3, '2036-12-01', '$at')",
      ),
      throwsA(anything),
    );
    for (final table in ['checkups', ...fromV10.reversed]) {
      expect(await db.customSelect('SELECT 1 FROM $table').get(), hasLength(1), reason: table);
      await db.customStatement('DELETE FROM $table');
    }
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...areaPrefs],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV10) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 11 auf 23: Medikamente ohne eigene Zahlen, Einnahmen mit bekannter Uhrzeit', () async {
    final eleventh = await AppDb.openAs(file, key, EleventhDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET kcal_on = 1, day_start_min = 300, opened_at = '$at'",
      'INSERT INTO meds (id, name, dose, per_intake, start_day, updated_at) '
          "VALUES ('m', 'Testmittel', '75 mg', 1.5, '2036-12-01', '$at')",
      'INSERT INTO med_slots (id, med_id, from_day, slots, updated_at) '
          "VALUES ('z', 'm', '2036-12-01', '[480,1200]', '$at')",
      'INSERT INTO dose_changes (id, med_id, day, from_dose, to_dose, from_per_intake, to_per_intake, updated_at) '
          "VALUES ('d', 'm', '2036-12-05', '50 mg', '75 mg', 1, 1.5, '$at')",
      for (final (id, day, slot, n) in [('e', '04', 480, 1), ('f', '05', 480, 1.5), ('g', '05', 1200, 1.5)])
        'INSERT INTO intakes (id, med_id, local_day, slot_min, amount, taken_at, updated_at) '
            "VALUES ('$id', 'm', '2036-12-$day', $slot, $n, '$at', '$at')",
      "INSERT INTO med_counts (id, med_id, amount, counted_at, updated_at) VALUES ('c', 'm', 40, '$at', '$at')",
      "INSERT INTO area_switches (id, area, \"on\", from_day, updated_at) VALUES ('s', 'x', 0, '2036-12-01', '$at')",
    ]) {
      await eleventh.customStatement(sql);
    }
    await eleventh.close();
    final before = dump(file);
    expect(before['fassung'], 11);

    final db = await AppDb.open(file, key);
    expect({for (final s in await db.select(db.medSlots).get()) s.pieces}, {null});
    expect([for (final c in await db.doseChangesOf('m')) (c.fromPlan, c.toPlan, c.toPerIntake)], [(null, null, 1.5)]);
    expect({for (final t in await db.select(db.intakes).get()) t.timeKnown}, {true});
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, 1, 'neat', 1, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 12 auf 23: Abgleich aus und leer, Nährwerte leer, alles andere unverändert', () async {
    final twelfth = await AppDb.openAs(file, key, TwelfthDb.new);
    const at = '2026-12-22T08:00:00.000Z';
    const parts = '[{"name":"Mehl","grams":500.0,"kcal100":340.0}]';
    for (final sql in [
      "UPDATE settings SET kcal_on = 1, opened_at = '$at'",
      "INSERT INTO groceries (id, name, kind, kcal100, updated_at) VALUES ('g', 'Mehl', 'food', 340, '$at')",
      "INSERT INTO pots (id, day, name, servings, parts, updated_at) VALUES ('t', '2036-12-01', 'Brot', 2, '$parts', '$at')",
      "INSERT INTO meals (id, day, name, kcal_min, kcal_max, updated_at) VALUES ('m', '2036-12-01', 'Döner', 500, 900, '$at')",
      "INSERT INTO clothes (id, name, part, added_day, updated_at) VALUES ('j', 'Jeans', 'bottom', '2036-12-01', '$at')",
      "INSERT INTO plants (id, name, light, added_day, updated_at) VALUES ('p', 'Fensterpflanze', 'hell', '2036-12-01', '$at')",
    ]) {
      await twelfth.customStatement(sql);
    }
    await twelfth.close();
    final before = dump(file);
    expect(before['fassung'], 12);
    final settings = (before['settings']! as List).single as List;

    final db = await AppDb.open(file, key);
    final flour = await (db.select(db.groceries)..where((g) => g.id.equals('g'))).getSingle();
    expect((flour.kcal100, flour.protein100, flour.fat100, flour.carbs100), (340, null, null, null));
    final meal = await db.select(db.meals).getSingle();
    expect(
      [meal.kcalMax, meal.proteinMin, meal.proteinMax, meal.fatMin, meal.fatMax, meal.carbsMin, meal.carbsMax],
      [900, null, null, null, null, null, null],
    );
    expect(potParts(await db.select(db.pots).getSingle()).single.kcal100, 340);
    final state = await db.select(db.syncState).getSingle();
    expect((state.id, state.phase, state.checkDue, state.epoch), (1, 'none', 0, null));
    expect(await db.select(db.outbox).get(), isEmpty);
    expect((await db.liveClothes()).single.name, 'Jeans');
    final plant = await db.select(db.plants).getSingle();
    expect((plant.name, plant.light, plant.water, plant.fromPhoto), ('Fensterpflanze', 'hell', null, null));
    // die neuen Tabellen nehmen gleich etwas an
    await db.keepMatches(
      ['j'],
      [
        (ids: ['j', 'x'], why: 'Passt.', style: null),
      ],
    );
    expect((await db.liveMatches()).single.refused, isFalse);
    expect((await db.askedClothes()).keys, ['j']);
    await db.customStatement('DELETE FROM cloth_matches');
    await db.customStatement('DELETE FROM clothes_asked');
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept(before, after);
    expect(((after['settings']! as List).single as List).take(settings.length), settings);
    expect(after['area_switches'], before['area_switches']);
    for (final table in [...fromV12, ...fromV13]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect('${after['schema']}', isNot(contains('TRIGGER')));
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 13 auf 23: Akte bekommt leere Tabellen, Kassenbons an, alles andere unverändert', () async {
    final thirteenth = await AppDb.openAs(file, key, ThirteenthDb.new);
    const at = '2026-12-23T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET health_on = 0, kcal_on = 1, opened_at = '$at'",
      "INSERT INTO checkups (id, title, last_day, months, updated_at) VALUES ('a', 'Sehtest', '2026-07-14', 24, '$at')",
      "INSERT INTO plants (id, name, water, added_day, updated_at) VALUES ('p', 'Topf', 'wenig', '2036-12-01', '$at')",
      "UPDATE sync_state SET check_due = 4000000000",
      "INSERT INTO receipts (id, shop, shop_key, day, total_cents, updated_at) "
          "VALUES ('b', 'Rewe', 'REWE', '2026-12-01', 732, '$at')",
      "INSERT INTO groceries (id, name, kind, updated_at) "
          "VALUES ('milch', 'Milch', 'food', '$at'), ('brot', 'Brot', 'food', '$at'), ('eier', 'Eier', 'food', '$at')",
      "INSERT INTO receipt_lines (id, receipt_id, position, raw, kind, grocery_id, packs, cents, updated_at) "
          "VALUES ('l1', 'b', 0, 'MILCH', 'goods', 'milch', 1, 189, '$at'), "
          "('l2', 'b', 1, 'BROT', 'goods', 'brot', 2, 249, '$at'), "
          "('l3', 'b', 2, 'EIER 6X58G', 'goods', 'eier', 6, 294, '$at')",
    ]) {
      await thirteenth.customStatement(sql);
    }
    await thirteenth.close();
    final before = dump(file);
    expect(before['fassung'], 13);

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.receiptsOn, prefs.healthOn, prefs.kcalOn), (true, false, true));
    expect((await db.liveCheckups()).last.title, 'Sehtest');
    final lines = await (db.select(db.receiptLines)..orderBy([(l) => OrderingTerm(expression: l.position)])).get();
    expect([for (final l in lines) (l.unclear, l.wrong)], [(false, false), (true, false), (true, false)]);
    final (:seen, shops: _, day: _) = await db.knownPrices();
    expect(seen.map((id, prices) => MapEntry(id, prices.single.cents)), {'milch': 189});
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    // nach jeder Umstellung ist der Vollvergleich neu fällig
    kept({...before}..remove('sync_state'), after);
    final settings = (before['settings']! as List).single as List;
    expect((after['settings']! as List).single, [...settings, 1, 'neat', 1, ...prefs20, ...prefs21, ...prefs22]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV13) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('von Fassung 14 auf 23: jeder Wecker klingelt weiter wie bisher, keiner gilt nur für einen Tag', () async {
    final fourteenth = await AppDb.openAs(file, key, FourteenthDb.new);
    const at = '2026-12-23T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET wake_on = 1, opened_at = '$at'",
      "INSERT INTO wake_targets (id, name, threshold, updated_at) VALUES ('w', 'Wasserkocher', 0.7, '$at')",
      'INSERT INTO alarms (id, time_min, weekdays, target_id, escape_min, "on", count, gap_min, shuffle, updated_at) '
          "VALUES ('r', 390, 31, 'w', 7, 1, 4, 10, 0, '$at'), ('t', 150, 127, 'w', 5, 0, 1, 5, 1, '$at')",
      "INSERT INTO trips (id, title, at, way_min, ready_min, breakfast_min, buffer_min, updated_at) "
          "VALUES ('z', 'Zahnarzt', '2026-12-24T09:00:00.000Z', 25, 45, 20, 10, '$at')",
    ]) {
      await fourteenth.customStatement(sql);
    }
    await fourteenth.close();
    final before = dump(file);
    expect(before['fassung'], 14);

    final db = await AppDb.open(file, key);
    expect((await db.prefs()).wakeOn, isTrue);
    final all = {for (final a in await db.liveAlarms()) a.id: a};
    expect(all.keys, unorderedEquals(['r', 't']));
    expect({for (final a in all.values) (a.onlyDay, a.tripId, a.tripStart)}, {(null, null, null)});
    final row = all['r']!;
    expect(
      (row.timeMin, row.weekdays, row.targetId, row.escapeMin, row.on, row.count, row.gapMin, row.shuffle),
      (390, 31, 'w', 7, true, 4, 10, false),
    );
    expect(all['t']!.on, isFalse);
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, 'neat', 1, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  // sicherung-v15.db hat Aufgaben je Modus, Abschlüsse je Art und ein geschriebenes proof_data
  test('von Fassung 15 auf 23: jeder Abschluss bleibt Wort für Wort, Nachweise, Orte und Sitzung leer', () async {
    final fifteenth = await AppDb.openAs(file, key, FifteenthDb.new);
    const at = '2026-12-23T08:00:00.000Z';
    for (final mode in Proof.values) {
      await fifteenth.customStatement(
        'INSERT INTO tasks (id, title, repeat_kind, start_day, proof_mode, updated_at) '
        "VALUES ('${mode.name}', 'Lüften', 'daily', '2026-12-01', '${mode.name}', '$at')",
      );
      await fifteenth.customStatement(
        'INSERT INTO completions (id, task_id, local_day, time_zone, done_at, proof_type, proof_data) '
        "VALUES ('c-${mode.name}', '${mode.name}', '2026-12-22', 'Europe/Berlin', '$at', '${mode.name}', "
        "${mode == Proof.note ? "'alt'" : 'NULL'})",
      );
    }
    await fifteenth.close();
    final before = dump(file);
    expect(before['fassung'], 15);

    final db = await AppDb.open(file, key);
    final done = [
      for (final c in await db.liveCompletions())
        if (c.id.startsWith('c-')) c,
    ];
    expect(
      {for (final c in done) (c.proofType, c.proofData)},
      {for (final mode in Proof.values) (mode, mode == Proof.note ? 'alt' : null)},
    );
    expect({for (final t in await db.allTasks()) (t.timerMin, t.placeId)}, {(null, null)});
    for (final mode in Proof.values) {
      expect((await db.task(mode.name)).proofMode, mode);
      expect(await db.proofsOf(mode.name), isEmpty);
    }
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['completions'], before['completions']);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, 'neat', 1, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV15) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('bricht die Umstellung auf 16 ab, bleibt Fassung 15 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, FifteenthDb.new)).close();
    final before = dump(file);
    // der Name ist schon vergeben, places scheitert also nach tasks und proofs
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX places ON tasks (title)')
      ..close();
    await expectLater(AppDb.open(file, key), throwsA(anything));
    final after = dump(file);
    expect(after['fassung'], 15);
    kept({...before}..remove('sync_state'), after);
    expect(after.keys, isNot(contains('proofs')));
    expect('${after['schema']}', isNot(contains('timer_min')));
  });

  test('von Fassung 16 auf 23: Kleidung und Outfits bleiben, Note und „Wie schick?“ leer, keine Nickerchen', () async {
    final sixteenth = await AppDb.openAs(file, key, SixteenthDb.new);
    const at = '2026-12-23T08:00:00.000Z';
    for (final sql in [
      'UPDATE settings SET wardrobe_on = 0, daily_goal = 3',
      'INSERT INTO clothes (id, name, part, warmth, wears, occasions, color, tone, care, added_day, updated_at) '
          "VALUES ('h', 'Hemd', 'top', 1, 2, 6, 'Weiß', 'light', NULL, '2026-12-01', '$at'), "
          "('j', 'Jeans', 'bottom', 2, 5, 3, 'Blau', 'dark', '${Care.values.first.name}', '2026-12-01', '$at')",
      "INSERT INTO clothes_log (id, cloth_id, day, at, what, updated_at) "
          "VALUES ('l', 'h', '2026-12-22', '$at', 'worn', '$at')",
      'INSERT INTO cloth_matches (id, pieces, why, refused, updated_at) '
          "VALUES ('ja', '[\"h\",\"j\"]', 'Beides ist schlicht.', 0, '$at'), "
          "('nein', '[\"j\"]', 'Zu wenig.', 1, '$at')",
      "INSERT INTO clothes_asked (id, at, updated_at) VALUES ('h', '$at', '$at')",
    ]) {
      await sixteenth.customStatement(sql);
    }
    await sixteenth.close();
    final before = dump(file);
    expect(before['fassung'], 16);

    final db = await AppDb.open(file, key);
    expect(
      [for (final c in await db.liveClothes()) (c.name, c.formal, c.delicate)],
      [('Hemd', null, false), ('Jeans', null, false)],
    );
    expect(
      {for (final m in await db.liveMatches()) (m.id, m.refused, m.style)},
      {('ja', false, null), ('nein', true, null)},
    );
    final prefs = await db.prefs();
    expect((prefs.office, prefs.wardrobeOn, prefs.dailyGoal), (Office.neat, false, 3));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, 'neat', 1, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    expect(after['naps'], isEmpty);
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('bricht die Umstellung auf 17 ab, bleibt Fassung 16 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, SixteenthDb.new)).close();
    // die Spalte gibt es schon, settings scheitert also nach clothes und cloth_matches
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('ALTER TABLE settings ADD COLUMN office TEXT')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 16);
  });

  test('von Fassung 17 auf 23: Reisen, Wege, Läden und Nickerchen bleiben, keine Abfahrt, keine Haken', () async {
    final seventeenth = await AppDb.openAs(file, key, SeventeenthDb.new);
    const at = '2026-12-24T08:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET journey_on = 0, trips_on = 0, office = 'smart', daily_goal = 3",
      'INSERT INTO journeys (id, place, start_day, end_day, leave_min, kind, feel, rain, packing, leaving, med_pieces, '
          'meds_packed_at, updated_at) '
          "VALUES ('berge', 'Berge', '2027-02-05', '2027-02-08', 555, 'Urlaub', 'cold', 1, "
          "'[{\"name\":\"Socken\",\"done\":true}]', '[]', '{\"m\":12}', '$at', '$at'), "
          "('ohne', '', '2027-03-05', '2027-03-05', NULL, '', NULL, NULL, '[]', '[]', '{}', NULL, '$at')",
      "INSERT INTO ways (id, name, minutes, updated_at) VALUES ('w', 'Amt', 20, '$at')",
      'INSERT INTO trips (id, title, at, way_id, way_min, ready_min, breakfast_min, buffer_min, updated_at) '
          "VALUES ('t', 'Amt', '2027-01-05T09:00:00.000Z', 'w', 20, 20, 0, 10, '$at')",
      "INSERT INTO shops (id, name, aisles, used_at, updated_at) VALUES ('s', 'Rewe', '[\"bread\"]', '$at', '$at')",
      'INSERT INTO naps (id, day, start_at, end_at, minutes, in_pause, updated_at) '
          "VALUES ('n', '2026-12-23', '$at', '$at', 40, 1, '$at')",
    ]) {
      await seventeenth.customStatement(sql);
    }
    await seventeenth.close();
    final before = dump(file);
    expect(before['fassung'], 17);

    final db = await AppDb.open(file, key);
    expect(
      [for (final j in await db.liveJourneys()) (j.id, j.leaveMin, j.tripId)],
      [('berge', 555, null), ('ohne', null, null)],
    );
    expect((await db.select(db.trips).getSingle()).title, 'Amt');
    expect((await db.liveShops()).single.aisles, '["bread"]');
    final prefs = await db.prefs();
    expect((prefs.tvOn, prefs.journeyOn, prefs.tripsOn, prefs.office), (true, false, false, Office.smart));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // beide neuen Tabellen und der Verweis nehmen gleich etwas an, ein Weg, den es nicht gibt, nicht
    await db.customStatement("UPDATE journeys SET trip_id = 't' WHERE id = 'berge'");
    await expectLater(db.customStatement("UPDATE journeys SET trip_id = 'fehlt' WHERE id = 'ohne'"), throwsA(anything));
    await db.customStatement("UPDATE journeys SET trip_id = NULL");
    for (final sql in [
      "INSERT INTO shop_ticks (id, shop_id, visit, aisle, at, updated_at) VALUES ('a', 's', '$at', 'bread', '$at', '$at')",
      "INSERT INTO watched (id, day, title, item_id, updated_at) VALUES ('a', '2026-12-24', 'Testfilm', 'x1', '$at')",
    ]) {
      await db.customStatement(sql);
    }
    for (final table in fromV17) {
      expect(await db.customSelect('SELECT 1 FROM $table').get(), hasLength(1), reason: table);
      await db.customStatement('DELETE FROM $table');
    }
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    // die Proben oben legen im Zähler der outbox eine leere Zeile an
    kept(
      {...before}
        ..remove('sync_state')
        ..remove('sqlite_sequence'),
      after,
    );
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, 1, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV17) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('eine laufende stille Sitzung aus Fassung 17 läuft weiter, Verweise und Trigger bleiben heil', () async {
    final seventeenth = await AppDb.openAs(file, key, SeventeenthDb.new);
    await seventeenth.customStatement(
      'INSERT INTO focus_runs (id, task_id, step_id, step_period, local_day, started_at, ends_at, minutes) '
      "VALUES (1, 'lueften', 'schritt', '2026-12-24', '2026-12-24', '2026-12-24T08:00:00.000Z', "
      "'2026-12-24T08:25:00.000Z', 25)",
    );
    await seventeenth.close();
    final before = dump(file);

    var db = await AppDb.open(file, key);
    final run = (await db.focusRun())!;
    expect((run.taskId, run.stepId, run.localDay, run.minutes), ('lueften', 'schritt', '2026-12-24', 25));
    expect((run.startAt, run.gapMin, run.runId), (null, null, null));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    Future<Object?> pragma(String name) async => (await db.customSelect('PRAGMA $name').getSingle()).data.values.single;
    expect((await pragma('foreign_keys'), await pragma('legacy_alter_table')), (1, 0));
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    await db.close();
    final after = dump(file);
    expect(after['focus_runs'], [
      [...(before['focus_runs']! as List<List<Object?>>).single, null, null, null],
    ]);
    expect('${after['schema']}', isNot(anyOf(contains('TRIGGER'), contains('tmp_for_copy'))));

    db = await AppDb.open(file, key);
    await db.customStatement("UPDATE sync_state SET phase = 'active'");
    await db.setGoal(4, '2036-12-01');
    expect({for (final o in await db.select(db.outbox).get()) o.tbl}, {'settings', 'goals'});
    // die Runde aus „Haushalt“ hat keine Aufgabe
    await db.customStatement("UPDATE focus_runs SET task_id = NULL, gap_min = 5, run_id = 'r'");
    expect(await db.focusRun(), isNull);
    await db.close();
  });

  test('eine laufende stille Sitzung übersteht die Umstellung auch aus Fassung 16', () async {
    final sixteenth = await AppDb.openAs(file, key, SixteenthDb.new);
    await sixteenth.customStatement(
      'INSERT INTO focus_runs (id, task_id, local_day, started_at, ends_at, minutes) '
      "VALUES (1, 'lueften', '2026-12-24', '2026-12-24T08:00:00.000Z', '2026-12-24T08:25:00.000Z', 25)",
    );
    await sixteenth.close();
    final db = await AppDb.open(file, key);
    final run = (await db.focusRun())!;
    expect((run.taskId, run.stepId, run.minutes, run.gapMin), ('lueften', null, 25, null));
    expect(run.endsAt.isAtSameMomentAs(DateTime.utc(2026, 12, 24, 8, 25)), isTrue);
    await db.close();
  });

  test('bricht die Umstellung auf 18 ab, bleibt Fassung 17 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, SeventeenthDb.new)).close();
    // der Name ist schon vergeben, watched scheitert also nach settings, journeys und shop_ticks
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX watched ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 17);
  });

  test('von Fassung 18 auf 23: Ziele, Wege und Gesehenes bleiben, keine Autobahn, kein Ort, keine Wünsche', () async {
    final eighteenth = await AppDb.openAs(file, key, EighteenthDb.new);
    const at = '2026-12-24T18:00:00.000Z';
    for (final sql in [
      "UPDATE settings SET trips_on = 0, tv_on = 0, office = 'smart', daily_goal = 3",
      'INSERT INTO ways (id, name, minutes, items, updated_at, deleted_at) '
          "VALUES ('amt', 'Amt', 20, '[\"Ausweis\"]', '$at', NULL), ('weg', 'Sporthalle', 12, '[]', '$at', '$at')",
      'INSERT INTO trips (id, title, at, way_id, way_min, ready_min, breakfast_min, buffer_min, updated_at) '
          "VALUES ('t', 'Amt', '2027-01-05T09:00:00.000Z', 'amt', 20, 20, 0, 10, '$at')",
      "INSERT INTO watched (id, day, title, series, item_id, updated_at) "
          "VALUES ('f', '2026-12-23', 'Folge 3', 'Leuchtturm Nord', 'x1', '$at')",
    ]) {
      await eighteenth.customStatement(sql);
    }
    await eighteenth.close();
    final before = dump(file);
    expect(before['fassung'], 18);

    final db = await AppDb.open(file, key);
    expect(
      [for (final w in await db.select(db.ways).get()) (w.id, w.minutes, w.items, w.roads, w.place)],
      [('amt', 20, '["Ausweis"]', '[]', null), ('weg', 12, '[]', '[]', null)],
    );
    expect((await db.liveWays()).single.id, 'amt');
    expect((await db.select(db.trips).getSingle()).wayId, 'amt');
    expect((await db.select(db.watched).getSingle()).series, 'Leuchtturm Nord');
    final prefs = await db.prefs();
    expect((prefs.tvOn, prefs.tripsOn, prefs.office, prefs.dailyGoal), (false, false, Office.smart, 3));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    // die neue Tabelle nimmt gleich etwas an, auch nur einen Titel
    await db.customStatement("INSERT INTO wishes (id, title, updated_at) VALUES ('a', 'Testfilm', '$at')");
    final wish = await db.select(db.wishes).getSingle();
    expect((wish.year, wish.tmdbId, wish.kind, wish.seasons, wish.sentAt), (null, null, null, null, null));
    await db.customStatement('DELETE FROM wishes');
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    // die Probe oben legt im Zähler der outbox eine leere Zeile an
    kept(
      {...before}
        ..remove('sync_state')
        ..remove('sqlite_sequence'),
      after,
    );
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV18) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('bricht die Umstellung auf 19 ab, bleibt Fassung 18 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, EighteenthDb.new)).close();
    // der Name ist schon vergeben, wishes scheitert also nach den Spalten in ways
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX wishes ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 18);
  });

  // drei Zeilen in jeder Tabelle, zurück kommen ihre Namen
  Future<List<String>> cram(AppDb db) async {
    final tables = [
      for (final t in await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
        if (!const ['settings', 'sync_state', 'sqlite_sequence'].contains(t.read<String>('name')))
          t.read<String>('name'),
    ];
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db.customStatement('PRAGMA ignore_check_constraints = ON');
    for (final table in tables) {
      // gleiche Nummer heißt gleiche Kennung, so zeigt jeder Verweis auf eine Zeile
      for (final n in [1, 2, 3]) {
        final row = await someRow(db, table, n);
        await db.customStatement(
          'INSERT OR IGNORE INTO "$table" (${row.keys.map((c) => '"$c"').join(', ')}) '
          'VALUES (${row.keys.map((_) => '?').join(', ')})',
          [...row.values],
        );
      }
    }
    return tables;
  }

  test('von Fassung 19 auf 23: keine Zeile aus keiner Tabelle geht verloren', () async {
    final nineteenth = await AppDb.openAs(file, key, NineteenthDb.new);
    await nineteenth.customStatement(
      "UPDATE settings SET tv_on = 0, trips_on = 0, office = 'smart', daily_goal = 3, time_zone = 'Asia/Bangkok'",
    );
    final tables = await cram(nineteenth);
    await nineteenth.close();
    final before = dump(file);
    expect(before['fassung'], 19);
    for (final table in tables) {
      expect(before[table], isNotEmpty, reason: table);
    }

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.tvOn, prefs.tripsOn, prefs.office, prefs.dailyGoal), (false, false, Office.smart, 3));
    expect(
      (prefs.filmAge, prefs.filmNever, prefs.savingsKeepCents, prefs.savingsMonthCents),
      (null, null, 10000, null),
    );
    expect((prefs.hutName, prefs.dogName, prefs.pulseShown, prefs.askOn), (null, null, true, true));
    expect({for (final d in await db.customSelect('SELECT timing FROM dishes').get()) d.data['timing']}, {null});
    expect({for (final w in await db.customSelect('SELECT zone FROM walks').get()) w.data['zone']}, {'Asia/Bangkok'});
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...prefs20, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV19) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);
  });

  test('nach der Umstellung auf 20 nimmt jede neue Tabelle etwas an, ein Verweis ins Leere nicht', () async {
    await (await AppDb.openAs(file, key, NineteenthDb.new)).close();
    final db = await AppDb.open(file, key);
    const at = '2026-12-25T18:00:00.000Z';
    for (final sql in [
      "INSERT INTO film_marks (id, kind, title, mark, updated_at) VALUES ('f', 'movie', 'Testfilm', 0, '$at')",
      'INSERT INTO save_goals (id, title, cents, price_day, position, updated_at) '
          "VALUES ('z', 'Fahrrad', 60000, '2026-12-25', 0, '$at')",
      'INSERT INTO save_steps (id, goal_id, at, day, cents, way, updated_at) '
          "VALUES ('s', 'z', '$at', '2026-12-25', 500, 'account', '$at')",
      "INSERT INTO cars (id, updated_at) VALUES ('a', '$at')",
      "INSERT INTO car_log (id, car_id, kind, day, updated_at) VALUES ('t', 'a', 'fuel', '2026-12-25', '$at')",
      "INSERT INTO climb_days (day, steps, updated_at) VALUES ('2026-12-25', 900, '$at')",
      "INSERT INTO climb_picks (seq, peak, at_m, day, updated_at) VALUES (1, '', 0, '2026-12-25', '$at')",
      "INSERT INTO hut_days (day, hands, updated_at) VALUES ('2026-12-25', 0, '$at')",
      "INSERT INTO hut_picks (seq, part, at_hands, day, updated_at) VALUES (1, 'lantern', 0, '2026-12-25', '$at')",
      "INSERT INTO cook_days (id, day, days, picks, updated_at) VALUES ('k', '2026-12-27', 4, '[]', '$at')",
      "INSERT INTO cook_runs (id, cook_day_id, started_at) VALUES (1, 'k', '$at')",
      "INSERT INTO outings (id, day, title, stay_min, updated_at) VALUES ('o', '2026-12-28', 'Waldsee', 90, '$at')",
      "INSERT INTO outing_marks (spot, title, updated_at) VALUES ('Q0', 'Alte Mühle', '$at')",
      'INSERT INTO makeovers (id, kind, budget_cents, no_drill, no_paint, day, updated_at) '
          "VALUES ('r', 'living', 0, 1, 0, '2026-12-25', '$at')",
      'INSERT INTO makeover_ideas (id, makeover_id, position, title, effect, steps, updated_at) '
          "VALUES ('i', 'r', 0, 'Lampe', 'Heller.', '[]', '$at')",
      'INSERT INTO pulse_hours (hour, bpm) VALUES (490000, 62)',
      "INSERT INTO oxygen_nights (day, percent) VALUES ('2026-12-25', 95)",
      "INSERT INTO workouts (id, day, start_at, end_at, kind) VALUES ('w', '2026-12-25', '$at', '$at', 'walk')",
    ]) {
      await db.customStatement(sql);
    }
    for (final table in fromV19) {
      expect(await db.customSelect('SELECT 1 FROM $table').get(), hasLength(1), reason: table);
    }
    final car = await db.select(db.cars).getSingle();
    expect((car.title, car.fuel, car.seasonTires, car.quiet, car.tasks), ('', null, null, '{}', '[]'));
    final outing = await db.select(db.outings).getSingle();
    expect((outing.size, outing.food, outing.country, outing.driveOwn), (OutingSize.big, OutingFood.take, 'DE', false));
    expect((outing.spendId, outing.paidCents), (null, null));
    // kein Verweis, die Zahlung kann auch ein Bon sein
    await db.customStatement("UPDATE outings SET spend_id = 'bon'");
    expect((await db.select(db.outingMarks).getSingle()).mark, isNull);
    expect((await db.select(db.workouts).getSingle()).kind, WorkoutKind.walk);
    for (final sql in [
      "UPDATE save_steps SET goal_id = 'fehlt'",
      "UPDATE car_log SET car_id = 'fehlt'",
      "UPDATE outings SET trip_id = 'fehlt'",
      "UPDATE makeover_ideas SET makeover_id = 'fehlt'",
    ]) {
      await expectLater(db.customStatement(sql), throwsA(anything), reason: sql);
    }
    await db.close();
  });

  test('bricht die Umstellung auf 20 ab, bleibt Fassung 19 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, NineteenthDb.new)).close();
    // der Name ist schon vergeben, workouts scheitert also nach settings und allen anderen Tabellen
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX workouts ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 19);
  });

  test('von Fassung 20 auf 23: keine Zeile aus keiner Tabelle geht verloren', () async {
    final twentieth = await AppDb.openAs(file, key, TwentiethDb.new);
    await twentieth.customStatement(
      "UPDATE settings SET ask_on = 0, stash_on = 0, film_never = '[27]', savings_keep_cents = 20000, daily_goal = 3",
    );
    final tables = await cram(twentieth);
    await twentieth.close();
    final before = dump(file);
    expect(before['fassung'], 20);
    for (final table in tables) {
      expect(before[table], isNotEmpty, reason: table);
    }

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.askOn, prefs.stashOn, prefs.filmNever, prefs.savingsKeepCents), (false, false, '[27]', 20000));
    expect((prefs.fridgeOn, prefs.foodNever, prefs.pricesOn, prefs.secondShopCents), (true, '[]', true, 500));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...prefs21, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV20) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);

    // die neuen Tabellen nehmen gleich etwas an
    final again = await AppDb.open(file, key);
    await again.saveFridgeRound(const [FridgeThing(id: 'quark', name: 'Quark')]);
    expect((await again.select(again.fridgeRounds).getSingle()).ideas, isNull);
    await fillPair(again);
    final pair = await again.select(again.pairs).getSingle();
    expect((pair.state, pair.sameHome, pair.addShared), (PairState.open, true, false));
    final there = await (again.select(again.pairItems)..where((i) => i.localId.isNull())).getSingle();
    expect((there.version, there.theirBuy, there.theirTick), (0, null, false));
    await expectLater(
      again.into(again.pairItems).insert(PairItemsCompanion.insert(id: 'los', pairId: 'gibt es nicht')),
      throwsA(anything),
    );
    await again.close();
  });

  test('bricht die Umstellung auf 21 ab, bleibt Fassung 20 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, TwentiethDb.new)).close();
    // der Name ist schon vergeben, also scheitert erst der letzte Schritt
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX pair_items_local ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 20);
  });

  test('von Fassung 21 auf 23: keine Zeile aus keiner Tabelle geht verloren, Angebote sind leer', () async {
    final twentyFirst = await AppDb.openAs(file, key, TwentyFirstDb.new);
    await twentyFirst.customStatement("UPDATE settings SET prices_on = 0, food_never = '[\"Rosenkohl\"]'");
    final tables = await cram(twentyFirst);
    await twentyFirst.close();
    final before = dump(file);
    expect(before['fassung'], 21);
    expect(tables, containsAll(fromV20));
    for (final table in tables) {
      expect(before[table], isNotEmpty, reason: table);
    }

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.pricesOn, prefs.foodNever), (false, '["Rosenkohl"]'));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in [...fromV21, ...fromV22]) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);

    // die neuen Tabellen nehmen gleich etwas an, ein Verweis ins Leere nicht
    final again = await AppDb.open(file, key);
    await fillFlyers(again);
    for (final sql in [
      "UPDATE flyer_offers SET flyer_id = 'fehlt'",
      "UPDATE flyer_names SET grocery_id = 'fehlt'",
      "INSERT INTO flyer_names SELECT 'zweite', name_key, grocery_id, 0, updated_at, NULL FROM flyer_names",
    ]) {
      await expectLater(again.customStatement(sql), throwsA(anything), reason: sql);
    }
    await again.close();
  });

  test('bricht die Umstellung auf 22 ab, bleibt Fassung 21 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, TwentyFirstDb.new)).close();
    // der Name ist schon vergeben, also scheitert erst der letzte Schritt
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX flyer_names ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 21);
  });

  test('von Fassung 22 auf 23: keine Zeile aus keiner Tabelle geht verloren, Hausapotheke und Zähler leer', () async {
    final twentySecond = await AppDb.openAs(file, key, TwentySecondDb.new);
    await twentySecond.customStatement('UPDATE settings SET prices_on = 0, together_on = 0');
    final tables = await cram(twentySecond);
    await twentySecond.close();
    final before = dump(file);
    expect(before['fassung'], 22);
    expect(tables, containsAll(fromV21));
    for (final table in tables) {
      expect(before[table], isNotEmpty, reason: table);
    }

    final db = await AppDb.open(file, key);
    final prefs = await db.prefs();
    expect((prefs.pricesOn, prefs.togetherOn, prefs.cabinetOn, prefs.energyOn), (false, false, true, true));
    await SchemaVerifier(GeneratedHelper()).migrateAndValidate(db, 23);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 23);
    kept({...before}..remove('sync_state'), after);
    expect(after['settings'], [
      [...(before['settings']! as List<List<Object?>>).single, ...prefs22],
    ]);
    expect(after['area_switches'], before['area_switches']);
    for (final table in fromV22) {
      expect(after[table], isEmpty, reason: table);
    }
    expect(dump(File('${dir.path}/schritt-vor-v23.db')), before);

    // die neuen Tabellen nehmen gleich etwas an, ein Verweis ins Leere nicht
    final again = await AppDb.open(file, key);
    await fillCabinet(again);
    await fillEnergy(again);
    for (final sql in [
      "UPDATE meters SET deal_id = 'fehlt'",
      "UPDATE meter_readings SET meter_id = 'fehlt'",
      "UPDATE meter_rates SET meter_id = 'fehlt'",
    ]) {
      await expectLater(again.customStatement(sql), throwsA(anything), reason: sql);
    }
    expect((await again.select(again.meters).getSingle()).kind, MeterKind.power);
    expect({for (final c in await again.select(again.cabinetItems).get()) c.kind}, CabinetKind.values.toSet());
    await again.close();
  });

  test('bricht die Umstellung auf 23 ab, bleibt Fassung 22 mit allen Zeilen', () async {
    await (await AppDb.openAs(file, key, TwentySecondDb.new)).close();
    // der Name ist schon vergeben, also scheitert erst der letzte Schritt
    final raw = sqlite3.open(file.path);
    unlock(raw, key);
    raw
      ..execute('CREATE INDEX meter_rates ON tasks (title)')
      ..close();
    final before = dump(file);
    await expectLater(AppDb.open(file, key), throwsA(anything));
    expect(dump(file), before);
    expect(before['fassung'], 22);
  });

  test('die Trigger liegen nur in der Verbindung und tun ohne Einrichtung nichts', () async {
    final db = await AppDb.open(file, key);
    await db.setGoal(3, '2036-12-01');
    expect(await db.select(db.outbox).get(), isEmpty);
    await db.customStatement("UPDATE sync_state SET phase = 'active'");
    await db.setGoal(4, '2036-12-01');
    expect({for (final o in await db.select(db.outbox).get()) o.tbl}, {'settings', 'goals'});
    await db.close();
    expect('${dump(file)['schema']}', isNot(contains('TRIGGER')));
  });

  test('nach einer Umstellung ist der Vollvergleich neu fällig, sonst nicht', () async {
    var db = await AppDb.open(file, key);
    const busy = 'UPDATE sync_state SET check_due = 4000000000, checking = 1, check_cursor = 9';
    await db.customStatement(busy);
    await db.close();
    db = await AppDb.open(file, key);
    expect((await db.select(db.syncState).getSingle()).checkDue, 4000000000);
    await db.close();
    final next = await AppDb.openAs(file, key, EmptyNextDb.new);
    final state = await next.select(next.syncState).getSingle();
    expect((state.checkDue, state.checking), (0, false));
    await next.close();
  });

  test('auch, wenn die App gleich nach der Umstellung stirbt', () async {
    final db = await AppDb.open(file, key);
    await db.customStatement('UPDATE sync_state SET check_due = 4000000000, checking = 1');
    await db.close();
    await expectLater(AppDb.openAs(file, key, DyingNextDb.new), throwsA(anything));
    expect(dump(file)['fassung'], 24);
    final next = await AppDb.openAs(file, key, EmptyNextDb.new);
    final state = await next.select(next.syncState).getSingle();
    expect((state.checkDue, state.checking), (0, false));
    await next.close();
  });

  test('Hinweis zum Wechseln: nicht bei einem einzigen Gegenstand und nicht bei einer neuen App', () async {
    addAlarm();
    final moved = await AppDb.open(file, key);
    expect(await moved.liveAlarms(), hasLength(1));
    expect(await moved.shuffleNews(), isFalse);
    await moved.close();
    final fresh = await AppDb.open(File('${dir.path}/neu.db'), key);
    expect(await fresh.shuffleNews(), isFalse);
    await fresh.close();
  });

  test('ein stillgelegter Wecker bleibt nach dem Umstellen still', () async {
    addAlarm();
    final db = await AppDb.open(file, key);
    expect((await db.prefs()).wakeOn, isFalse);
    expect((await db.activeWake()).alarms, isEmpty);
    await db.close();
  });

  test('neu angelegt sind Therapie, Fragebögen und Medikamente aus', () async {
    final db = AppDb(NativeDatabase.memory());
    final p = await db.prefs();
    expect((p.wakeOn, p.apptsOn, p.householdOn, p.foodOn), (true, true, true, true));
    expect([
      p.dbtOn, p.questionnairesOn, p.anxietyOn, p.sessionOn, p.homeworkOn, p.situationsOn, p.ratingsOn, //
      p.sleepDiaryOn, p.consumptionOn, p.symptomsOn, p.bodyOn, p.activitiesOn,
      await db.medsOn(await db.today()),
    ], everyElement(isFalse));
    expect(p.questionnaires, '[]');
    expect(await db.liveDiaryFields(), isEmpty);
    await db.close();
  });

  test('bricht das Anlegen ab, bleibt keine halbe Datenbank liegen', () async {
    file.deleteSync();
    await expectLater(AppDb.openAs(file, key, HalfDb.new), throwsA(anything));
    final again = await AppDb.open(file, key);
    expect((await again.prefs()).dailyGoal, 1);
    await again.close();
  });

  test('neue Fassung: Daten da, vorher eine verschlüsselte Kopie', () async {
    final before = dump(file);
    final db = await AppDb.openAs(file, key, NextDb.new);
    expect((await db.customSelect('PRAGMA foreign_keys').getSingle()).data.values.single, 1);
    await db.close();

    final after = dump(file);
    expect(after['fassung'], 24);
    expect(after['completions'], before['completions']);
    expect((after['goals']! as List).first, contains('neu'));

    expect(dump(copy), before);
    expect(String.fromCharCodes(copy.readAsBytesSync().take(15)), isNot('SQLite format 3'));
    final wrong = sqlite3.open(copy.path);
    expect(() => unlock(wrong, key.replaceFirst('00', 'ff')), throwsA(isA<WrongKey>()));
    wrong.close();
    expect(File('${copy.path}.tmp').existsSync(), isFalse);

    // beim nächsten Start ist nichts mehr zu tun
    await (await AppDb.openAs(file, key, NextDb.new)).close();
  });

  test('Fehler mittendrin: alte Fassung, alle Daten, kein halbes Schema', () async {
    final before = dump(file);
    await expectLater(AppDb.openAs(file, key, BrokenDb.new), throwsA(anything));
    expect(dump(file), before);

    final old = await AppDb.open(file, key);
    expect(await old.liveTasks(), isNotEmpty);
    await old.close();
  });

  test('zeigt danach ein Verweis ins Leere, wird auch zurückgerollt', () async {
    final before = dump(file);
    await expectLater(AppDb.openAs(file, key, OrphanDb.new), throwsA(anything));
    expect(dump(file), before);
  });

  test('eine vorhandene Kopie wird nie überschrieben', () async {
    copy.writeAsStringSync('schon da');
    await (await AppDb.openAs(file, key, NextDb.new)).close();
    expect(copy.readAsStringSync(), 'schon da');
    expect(dump(file)['fassung'], 24);
  });

  test('Rest einer abgebrochenen Kopie stört nicht', () async {
    File('${copy.path}.tmp').writeAsStringSync('halb');
    await (await AppDb.openAs(file, key, NextDb.new)).close();
    expect(dump(copy)['fassung'], 1);
  });

  test('klappt die Kopie nicht, wird nicht migriert', () async {
    final before = file.readAsBytesSync();
    // ein Ordner an dieser Stelle, VACUUM INTO kann dort nichts anlegen
    Directory('${copy.path}.tmp').createSync();
    await expectLater(AppDb.openAs(file, key, NextDb.new), throwsA(isA<CopyFailed>()));
    expect(file.readAsBytesSync(), before);
    expect(copy.existsSync(), isFalse);
  });

  test('eine neuere Datei wird nicht angefasst', () async {
    await (await AppDb.openAs(file, key, NextDb.new)).close();
    copy.deleteSync();
    final before = file.readAsBytesSync();
    await expectLater(AppDb.open(file, key), throwsA(isA<NewerData>()));
    expect(file.readAsBytesSync(), before);
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), ['schritt.db']);
  });
}
