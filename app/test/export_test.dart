import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show DriftSqlType, GeneratedColumn, Value, driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/naps.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/help/help_screen.dart';
import 'package:schritt/features/history/evening_check.dart';
import 'package:schritt/features/history/history_screen.dart';
import 'package:schritt/features/history/pdf_export.dart' show clearShared;
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/features/settings/export_screen.dart';
import 'package:schritt/features/settings/settings_screen.dart';
import 'package:schritt/features/shell/shell.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort, Formula;
import 'package:schritt/src/rust/api/questionnaire.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind, Complaint, Rated, SleepTimes, Substance;
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';

enum Goes {
  // mit eigenen Zeilen in einer CSV-Datei, dazu im JSON
  table,
  json,
  nowhere,
}

// Kommt eine Tabelle dazu, muss sie hier hinein. Schlüssel, Kennwörter und die Update-Adresse: immer nowhere.
const decided = {
  'settings': Goes.json,
  'tasks': Goes.json,
  'task_rules': Goes.json,
  'subtasks': Goes.json,
  'completions': Goes.table,
  'goals': Goes.json,
  'goal_days': Goes.json,
  'token_events': Goes.json,
  'auto_rescue': Goes.json,
  'meds': Goes.json,
  'dose_changes': Goes.table,
  'med_slots': Goes.json,
  'intakes': Goes.table,
  'med_counts': Goes.json,
  'area_switches': Goes.json,
  'cal_links': Goes.nowhere,
  'hints_dismissed': Goes.nowhere,
  'walks': Goes.nowhere,
  'sync_state': Goes.nowhere,
  'outbox': Goes.nowhere,
  'proofs': Goes.json,
  'shop_ticks': Goes.json,
  'watched': Goes.json,
  'wishes': Goes.json,
  'film_marks': Goes.json,
  'save_goals': Goes.json,
  'save_steps': Goes.json,
  'cars': Goes.json,
  'car_log': Goes.json,
  'climb_days': Goes.json,
  'climb_picks': Goes.json,
  'hut_days': Goes.json,
  'hut_picks': Goes.json,
  'cook_days': Goes.json,
  'cook_runs': Goes.nowhere,
  'fridge_rounds': Goes.nowhere,
  'flyers': Goes.nowhere,
  'flyer_offers': Goes.nowhere,
  'flyer_names': Goes.json,
  'pairs': Goes.nowhere,
  'pair_items': Goes.nowhere,
  'outings': Goes.json,
  'outing_marks': Goes.json,
  'makeovers': Goes.json,
  'makeover_ideas': Goes.json,
  'pulse_hours': Goes.nowhere,
  'oxygen_nights': Goes.nowhere,
  'workouts': Goes.nowhere,
  'cabinet_items': Goes.nowhere,
  'energy_deals': Goes.json,
  'meters': Goes.json,
  'meter_readings': Goes.json,
  'meter_rates': Goes.json,
  'places': Goes.nowhere,
  'focus_runs': Goes.nowhere,
  'wake_targets': Goes.json,
  'wake_refs': Goes.nowhere,
  'alarms': Goes.json,
  'wake_log': Goes.json,
  'rooms': Goes.json,
  'dishes': Goes.json,
  'groceries': Goes.json,
  'ingredients': Goes.json,
  'pots': Goes.json,
  'meals': Goes.table,
  'meal_plan': Goes.json,
  'shopping': Goes.json,
  'moods': Goes.table,
  'sleep': Goes.table,
  'naps': Goes.table,
  'consumption': Goes.table,
  'symptoms': Goes.table,
  'appetite': Goes.table,
  'weights': Goes.table,
  'side_effects': Goes.table,
  'appointments': Goes.table,
  'appointment_notes': Goes.table,
  'milestones': Goes.json,
  'anxiety_log': Goes.table,
  'activities': Goes.json,
  'activity_log': Goes.table,
  'diagnoses': Goes.table,
  'questionnaire_answers': Goes.table,
  'session_reviews': Goes.table,
  'task_notes': Goes.table,
  'task_ratings': Goes.table,
  'situations': Goes.table,
  'tension_log': Goes.table,
  'skills': Goes.json,
  'diary_fields': Goes.json,
  'diary_cards': Goes.table,
  'plan_items': Goes.json,
  'task_aways': Goes.json,
  'barcodes': Goes.json,
  'sleep_programs': Goes.json,
  'money_items': Goes.json,
  'balances': Goes.json,
  'expenses': Goes.json,
  'ways': Goes.json,
  'trips': Goes.json,
  'gift_people': Goes.json,
  'gifts': Goes.json,
  'ideas': Goes.json,
  'idea_log': Goes.json,
  'clothes': Goes.json,
  'clothes_log': Goes.json,
  'cloth_matches': Goes.json,
  'clothes_asked': Goes.json,
  'plants': Goes.json,
  'plant_log': Goes.json,
  'checkups': Goes.nowhere,
  'lab_reports': Goes.nowhere,
  'lab_values': Goes.nowhere,
  'shots': Goes.nowhere,
  'findings': Goes.nowhere,
  'purchases': Goes.json,
  'grocery_marks': Goes.json,
  'receipts': Goes.json,
  'receipt_lines': Goes.json,
  'receipt_names': Goes.json,
  'receipt_drafts': Goes.nowhere,
  'stash_items': Goes.json,
  'shops': Goes.json,
  'shelf_prices': Goes.json,
  'signs': Goes.json,
  'sign_days': Goes.json,
  'sign_notes': Goes.json,
  'small_views': Goes.json,
  'week_items': Goes.json,
  'visits': Goes.json,
  'visit_steps': Goes.json,
  'journeys': Goes.json,
  'bath_steps': Goes.json,
  'bath_rounds': Goes.json,
  'topics': Goes.json,
  'morsels': Goes.json,
  // das Heft bleibt auf dem Handy
  'month_photos': Goes.nowhere,
  'month_skips': Goes.nowhere,
};

const _at = '2036-12-01T08:00:00.000Z';

typedef Columns = ({Set<String> csv, Set<String> jsonOnly});

// steht an jeder Tabelle und sagt beim Lesen nichts; deleted_at entscheidet, ob die Zeile überhaupt mitkommt
const technical = {'id', 'updated_at', 'deleted_at'};

// Kommt an eine dieser Tabellen eine Spalte dazu, muss sie hier hinein
const Map<String, Columns> columns = {
  'completions': (csv: {'task_id', 'local_day', 'done_at'}, jsonOnly: {'time_zone', 'proof_type', 'proof_data'}),
  'dose_changes': (
    csv: {'med_id', 'day', 'from_dose', 'to_dose', 'from_per_intake', 'to_per_intake', 'from_plan', 'to_plan'},
    jsonOnly: {},
  ),
  'intakes': (csv: {'med_id', 'local_day', 'slot_min', 'amount', 'taken_at'}, jsonOnly: {'time_known'}),
  'moods': (csv: {'day', 'mood', 'drive', 'word', 'elevated'}, jsonOnly: {}),
  'sleep': (
    csv: {'day', 'minutes', 'source', 'bed_at', 'latency_min', 'wakings', 'awake_min', 'up_at', 'rested'},
    jsonOnly: {'watch_min', 'times_own'},
  ),
  'naps': (csv: {'day', 'minutes'}, jsonOnly: {'start_at', 'end_at', 'in_pause'}),
  'consumption': (csv: {'day', 'kind', 'amount'}, jsonOnly: {}),
  'symptoms': (csv: {'day', 'kind', 'strength'}, jsonOnly: {}),
  'appetite': (csv: {'day', 'level'}, jsonOnly: {}),
  'weights': (csv: {'day', 'weight_g'}, jsonOnly: {}),
  'side_effects': (csv: {'med_id', 'day', 'what', 'strength'}, jsonOnly: {}),
  'appointments': (csv: {'title', 'kind', 'at'}, jsonOnly: {}),
  'appointment_notes': (csv: {'body', 'done_at', 'created_at'}, jsonOnly: {}),
  'anxiety_log': (csv: {'at', 'day', 'strength', 'minutes', 'trigger', 'helped', 'after'}, jsonOnly: {}),
  'activity_log': (csv: {'activity_id', 'day', 'started_at', 'before', 'after', 'mastery', 'pleasure'}, jsonOnly: {}),
  'diagnoses': (csv: {'label', 'suspected', 'icd'}, jsonOnly: {'key'}),
  // safety_max zählt auch einen berichtigten Fehltipp, ohne Erklärung daneben führt er in die Irre
  'questionnaire_answers': (csv: {'bogen_id', 'version', 'day', 'answers', 'complete'}, jsonOnly: {'at', 'safety_max'}),
  'session_reviews': (csv: {'appointment_id', 'understood', 'topics', 'approach', 'overall', 'takeaway'}, jsonOnly: {}),
  'task_notes': (csv: {'task_id', 'day', 'note'}, jsonOnly: {}),
  'task_ratings': (csv: {'task_id', 'day', 'mastery', 'pleasure'}, jsonOnly: {}),
  'situations': (csv: {'at', 'day', 'situation', 'feeling', 'strength', 'thought', 'behavior'}, jsonOnly: {}),
  'tension_log': (csv: {'at', 'day', 'value'}, jsonOnly: {}),
  'diary_cards': (csv: {'day', 'values', 'acted', 'skills'}, jsonOnly: {}),
  // der Name steht dabei; Kalorien aus einem Topf stehen nirgends, die rechnet die App erst beim Zeigen
  'meals': (
    csv: {
      'day', 'at', 'name', 'pot_id', 'share', 'share_kind', 'liked', 'kcal_min', 'kcal_max', //
      'protein_min', 'protein_max', 'fat_min', 'fat_max', 'carbs_min', 'carbs_max',
    },
    jsonOnly: {'dish_id', 'stash_id', 'stash_took'},
  ),
};

final secret = RegExp(r'(^|_)(secret|passw\w*|kennwort|token|url|uri|address|adresse|[a-z]*key|pin|salt)(_|$)');

const heads = {
  'aufgaben': 'tag;uhrzeit;aufgabe;bereich;bewaeltigung;freude;notiz',
  'medikamente': 'art;tag;uhrzeit;geplant;medikament;dosis;wert',
  'stimmung-schlaf':
      'tag;stimmung;antrieb;wort;aufgedreht;schlaf_min;schlaf_quelle;ins_bett;aufgestanden;einschlafen_min;wach'
      ';wach_min;erholung;nickerchen_min',
  'tagesfelder': 'tag;koffein;alkohol;nikotin;kopf;magen;herzrasen;zittern;appetit;gewicht_kg',
  'frageboegen-diagnosen': 'art;tag;name;version;beendet;punkte;antworten;verdacht;icd',
  'protokolle': 'art;tag;uhrzeit;titel;staerke;danach;text',
  'dbt': 'art;tag;uhrzeit;feld;wert;gehandelt',
  'termine': 'art;tag;uhrzeit;titel;text;werte',
  'essen':
      'tag;uhrzeit;gericht;portionen;bewertung;gekocht_am;anteil;gramm;kcal'
      ';eiweiss;fett;kohlenhydrate',
};

const day = '2026-12-22';

// liest wie eine Tabellenkalkulation: Semikolon, "" für ein Anführungszeichen, Umbruch nur in Anführungszeichen
List<List<String>> cells(String csv) {
  final rows = [
    [''],
  ];
  var quoted = false;
  for (var i = 1; i < csv.length; i++) {
    final c = csv[i];
    if (c == '"') {
      if (quoted && i + 1 < csv.length && csv[i + 1] == '"') {
        rows.last.last += '"';
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (quoted) {
      rows.last.last += c;
    } else if (c == ';') {
      rows.last.add('');
    } else if (c == '\n') {
      rows.add(['']);
    } else if (c != '\r') {
      rows.last.last += c;
    }
  }
  return rows..removeLast();
}

void main() {
  late AppDb db;
  late List<Bogen> boegen;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    boegen = await testBoegen();
  });
  setUp(() async {
    db = await bareDb();
    rootBundle.clear();
  });
  tearDown(() => db.close());

  Future<Map<String, String>> csv() async => {
    for (final MapEntry(key: name, value: text) in (await exportCsvTexts(db, day, boegen: testBoegen)).entries)
      RegExp('^kriegich-(.+)-$day.csv\$').firstMatch(name)![1]!: text,
  };

  Future<List<String>> lines(String slug) async => (await csv())[slug]!.split('\r\n');

  Future<Map<String, List<Map<String, dynamic>>>> tables() async => {
    for (final MapEntry(key: name, value: rows)
        in (jsonDecode(await exportJsonText(db)) as Map<String, dynamic>)['tables'].entries)
      name: (rows as List).cast(),
  };

  Future<String> done(String title, String day, DateTime at, {Area area = Area.haushalt}) async {
    final id = await db.saveTask(
      TasksCompanion(
        title: Value(title),
        area: Value(area),
        repeatKind: const Value(RepeatKind.daily),
        startDay: Value(day),
      ),
      [],
    );
    await db
        .into(db.completions)
        .insert(
          CompletionsCompanion.insert(id: newId(), taskId: id, localDay: day, timeZone: 'Europe/Berlin', doneAt: at),
        );
    return id;
  }

  group('Tabellen', () {
    test('über jede ist entschieden, ob sie in den Export kommt', () async {
      expect(
        {for (final t in db.allTables) t.actualTableName},
        decided.keys.toSet(),
        reason: 'Neue Tabelle? Hier und in export.dart (notExported, CSV) entscheiden.',
      );
      final hidden = {
        for (final MapEntry(key: name, value: goes) in decided.entries)
          if (goes == Goes.nowhere) name,
      };
      expect(notExported, hidden);
      expect((await tables()).keys.toSet(), decided.keys.toSet().difference(hidden));
    });

    test('kein gemerkter Weg steht in JSON oder CSV', () async {
      await fillSample(db, today: await db.today(), days: 20, boegen: testBoegen);
      final line = (await db.select(db.walks).getSingle()).line;
      expect(line, contains('0.0204'));
      for (final text in [await exportJsonText(db), ...(await csv()).values]) {
        expect(text, isNot(contains('0.0204')));
      }
    });

    test('Puls, Sauerstoff und Trainings stehen in keiner Datei, Sparen und Auto im JSON', () async {
      await fillSample(db, today: await db.today(), days: 20, boegen: testBoegen);
      expect(await db.select(db.pulseHours).get(), isNotEmpty);
      final json = await exportJsonText(db);
      expect(json, allOf(contains('"Fahrrad"'), contains('"Bremsen"'), contains('"film_marks"')));
      for (final text in [json, ...(await csv()).values]) {
        expect(text, isNot(matches(RegExp('pulse_hours|oxygen_nights|workouts|cook_runs|bpm|percent'))));
      }
    });

    test('die Notiz zum Nachweis steht im JSON, Ort und laufender Timer nicht', () async {
      await fillSample(db, today: await db.today(), days: 5, boegen: testBoegen);
      final id = (await db.liveTasks()).first.id;
      // heute lassen die Beispieldaten frei
      await db.complete(id, await db.today(), 'Europe/Berlin', proof: ProofDraft.note('Nach dem Essen'));
      final at = DateTime(2026, 12, 23, 14);
      await db
          .into(db.places)
          .insert(PlacesCompanion.insert(id: 'ort', name: 'Sporthalle', lat: 0.0307, lon: 0.0409, updatedAt: at));
      await db
          .into(db.focusRuns)
          .insert(
            FocusRunsCompanion.insert(
              taskId: Value(id),
              localDay: '2026-12-24',
              startedAt: at,
              endsAt: at,
              minutes: 10,
            ),
          );
      final text = await exportJsonText(db);
      final proofs = ((jsonDecode(text) as Map)['tables'] as Map)['proofs'] as List;
      expect([for (final p in proofs) (p as Map)['note']], contains('Nach dem Essen'));
      for (final plain in [text, ...(await csv()).values]) {
        expect(plain, isNot(matches(RegExp('Sporthalle|0\\.0307|0\\.0409|focus_runs'))));
      }
    });

    test('je Tabelle mit CSV ist über jede Spalte entschieden', () {
      expect(columns.keys.toSet(), {
        for (final MapEntry(key: name, value: goes) in decided.entries)
          if (goes == Goes.table) name,
      });
      for (final t in db.allTables) {
        if (columns[t.actualTableName] case (:final csv, :final jsonOnly)) {
          expect(csv.intersection(jsonOnly), isEmpty);
          expect(
            {for (final c in t.$columns) c.name}.difference(technical),
            csv.union(jsonOnly),
            reason: '${t.actualTableName}: neue Spalte? In export.dart ausgeben oder hier als jsonOnly eintragen.',
          );
        }
      }
    });

    test('keine Spalte heißt nach Schlüssel, Kennwort oder Adresse', () {
      for (final name in [
        'api_key',
        'apikey',
        'server_address',
        'base_uri',
        'pin',
        'pin_hash',
        'salt',
        'password_hash',
      ]) {
        expect(secret.hasMatch(name), isTrue, reason: name);
      }
      for (final name in ['pinned', 'during', 'salted', 'keywords', 'cal_keywords', 'curious', 'position']) {
        expect(secret.hasMatch(name), isFalse, reason: name);
      }
      expect(
        [
          for (final t in db.allTables)
            if (!notExported.contains(t.actualTableName))
              for (final c in t.$columns)
                if (secret.hasMatch(c.name)) '${t.actualTableName}.${c.name}',
        ],
        // der Name aus diagnoses.json, woher ein Rezept stammt und woher ein Nährwert, dazu vereinfachte Bon-Namen
        [
          'diagnoses.key',
          'dishes.source_url',
          'groceries.source_key',
          'receipts.shop_key',
          'receipt_names.shop_key',
          'receipt_names.raw_key',
          'flyer_names.name_key',
        ],
      );
    });

    test('der Schlüssel der Datenbank steht in keiner Datei', () async {
      final dir = Directory.systemTemp.createTempSync('schritt_export_');
      addTearDown(() => dir.deleteSync(recursive: true));
      const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
      final locked = await AppDb.open(File('${dir.path}/schritt.db'), key);
      addTearDown(locked.close);
      await fillSample(locked, today: await locked.today(), days: 20, boegen: testBoegen);
      final all = [await exportJsonText(locked), ...(await exportCsvTexts(locked, day)).values].join().toLowerCase();
      expect(all.contains(key), isFalse);
      expect(all.contains(dir.path), isFalse);
    });
  });

  group('JSON', () {
    test('90 Tage: jede Zeile und jede Spalte, mit denselben Werten wie in der Datenbank', () async {
      await fillSample(db, today: await db.today(), boegen: testBoegen);
      final out = await tables();
      var rows = 0;
      for (final t in db.allTables) {
        final name = t.actualTableName;
        if (notExported.contains(name)) continue;
        final raw = await db.customSelect('SELECT * FROM "$name" ORDER BY rowid').get();
        expect(out[name], hasLength(raw.length), reason: name);
        rows += raw.length;
        for (final (i, row) in raw.indexed) {
          final json = out[name]![i];
          final left = name == 'settings' ? {'read_calendar_ids', 'target_calendar_id'} : const <String>{};
          expect(json, hasLength(t.$columns.length - left.length), reason: name);
          for (final GeneratedColumn(name: column, :type) in t.$columns) {
            if (left.contains(column)) continue;
            final there = row.data[column];
            final here = json[column.replaceAllMapped(RegExp('_(.)'), (m) => m[1]!.toUpperCase())];
            final want = switch (type) {
              _ when there == null => null,
              DriftSqlType.bool => there == 1,
              DriftSqlType.dateTime => DateTime.parse(there as String),
              _ => there,
            };
            expect(want is DateTime ? DateTime.parse(here as String) : here, want, reason: '$name.$column');
          }
        }
      }
      expect(rows, greaterThan(1000));
      final again = [for (final json in out['completions']!) Completion.fromJson(json)];
      final kept = await db.select(db.completions).get();
      expect([for (final c in again) (c.id, c.doneAt.toLocal())], [for (final c in kept) (c.id, c.doneAt)]);
    });

    test('die gewählten Kalender gehören zum Handy und fehlen, die Stichwörter nicht', () async {
      await db.savePrefs(
        const SettingsCompanion(readCalendarIds: Value('["cal-17"]'), targetCalendarId: Value('cal-18')),
      );
      expect(await exportJsonText(db), isNot(contains('cal-1')));
      expect((await tables())['settings']!.single['calKeywords'], contains('Praxis'));
    });

    test('Zeitpunkte als ISO mit Abstand zu UTC, Tage als Tag', () async {
      final at = DateTime(2026, 7, 1, 8, 5);
      await done('Müll', '2026-07-01', at);
      final text = await exportJsonText(db, at: at);
      final all = jsonDecode(text) as Map<String, dynamic>;
      final row = all['tables']['completions'].single as Map<String, dynamic>;
      expect(all['app'], 'Kriegich');
      for (final stamp in [all['exportedAt'], row['doneAt']]) {
        expect(stamp, matches(r'^2026-07-01T08:05:00\.000[+-]\d\d:\d\d$'));
        expect(DateTime.parse(stamp as String).isAtSameMomentAs(at), isTrue);
      }
      expect(row['localDay'], '2026-07-01');
    });

    test('Gelöschtes bleibt im JSON mit deletedAt und fehlt in den Tabellen', () async {
      final gone = await db.addTension(DateTime(2026, 12, 1, 12), 90);
      await db.addTension(DateTime(2026, 12, 1, 13), 40);
      await db.deleteTension(gone);
      final rows = (await tables())['tension_log']!;
      expect([for (final r in rows) (r['value'], r['deletedAt'] != null)], [(90, true), (40, false)]);
      expect((await lines('dbt')).where((l) => l.startsWith('"spannung"')), [contains(';40;')]);
    });
  });

  group('CSV', () {
    test('ohne Einträge gibt es keine Datei, mit einem genau eine', () async {
      expect(await csv(), isEmpty);
      // nur eingeschaltet, die Standardfelder der Tagebuchkarte sind kein Eintrag
      await db.setDbtOn(true);
      expect(await csv(), isEmpty);
      await db.addTension(DateTime(2026, 12, 1, 12), 40);
      expect((await exportCsvTexts(db, day)).keys, ['kriegich-dbt-$day.csv']);
    });

    test('Semikolon, Anführungszeichen, Umbruch und Umlaute kommen heil zurück, mit BOM', () async {
      const nasty = 'Größe; „süß“ "ja"\nzweite Zeile, 5 €';
      await done(nasty, '2026-12-01', DateTime(2026, 12, 1, 8, 5));
      final text = (await csv())['aufgaben']!;
      expect(utf8.encode(text).take(3), [0xEF, 0xBB, 0xBF]);
      expect(text, contains('"Größe; „süß“ ""ja""\nzweite Zeile, 5 €"'));
      expect(cells(text), [
        heads['aufgaben']!.split(';'),
        ['2026-12-01', '08:05', nasty, 'Haushalt', '', '', ''],
      ]);
    });

    test('was wie eine Formel beginnt, bekommt ein Apostroph, Zahlen nicht', () async {
      for (final (i, title) in ['=1+1', '+49 170', '-5 Grad', '@SUM(A1)', ' =1+1', '\t=1', 'a=b', '5-3'].indexed) {
        await done(title, '2026-12-01', DateTime(2026, 12, 1, 8, i));
      }
      expect(
        [for (final row in cells((await csv())['aufgaben']!).skip(1)) row[2]],
        ["'=1+1", "'+49 170", "'-5 Grad", "'@SUM(A1)", "' =1+1", "'\t=1", 'a=b', '5-3'],
      );
      // die App lässt keine negativen Zahlen zu, die Spalte schon
      await db
          .into(db.weights)
          .insert(WeightsCompanion.insert(id: 'w', day: '2026-12-01', weightG: -500, updatedAt: DateTime.now()));
      expect((await lines('tagesfelder'))[1], '"2026-12-01";;;;;;;;;-0,5');
    });

    test('Aufgaben: Bewertung und Notiz stehen bei ihrer Erledigung, auch wenn die Aufgabe gelöscht ist', () async {
      final id = await done('Gedankenprotokoll', '2026-12-01', DateTime(2026, 12, 1, 18, 30), area: Area.kontakt);
      await db.rate(Rated(taskId: id, day: '2026-12-01'), (mastery: 0, pleasure: 7));
      await db.saveTaskNote(id, '2026-12-01', 'Ging leicht.');
      // ohne Erledigung zählt eine Notiz nicht
      await db.saveTaskNote(id, '2026-12-02', 'Verwaist');
      await db.deleteTask(id);
      expect(await lines('aufgaben'), [
        '\uFEFF${heads['aufgaben']}',
        '"2026-12-01";"18:30";"Gedankenprotokoll";"Kontakt";0;7;"Ging leicht."',
        '',
      ]);
    });

    test('Medikamente: jede Einnahme mit der Dosis von damals, auch bei abgesetzten', () async {
      final id = await db.saveMed(
        const MedsCompanion(
          name: Value('Metoprolol'),
          dose: Value('50 mg'),
          perIntake: Value(1),
          startDay: Value('2026-11-01'),
        ),
        [8 * 60],
      );
      for (final (day, amount) in [('2026-11-30', 1.0), ('2026-12-01', 0.5)]) {
        await db
            .into(db.intakes)
            .insert(
              IntakesCompanion.insert(
                id: newId(),
                medId: id,
                localDay: day,
                slotMin: 8 * 60,
                amount: amount,
                takenAt: DateTime.parse('$day 08:10'),
                updatedAt: DateTime.now(),
              ),
            );
      }
      await db.saveMed(MedsCompanion(id: Value(id), dose: const Value('100 mg')), [8 * 60], doseFrom: '2026-12-01');
      await db.addSideEffect(medId: id, day: '2026-12-02', what: 'Übelkeit', strength: 2);
      await db.stopMed(id);
      expect(await lines('medikamente'), [
        '\uFEFF${heads['medikamente']}',
        '"einnahme";"2026-11-30";"08:10";"08:00";"Metoprolol";"50 mg";1',
        '"einnahme";"2026-12-01";"08:10";"08:00";"Metoprolol";"100 mg";0,5',
        '"dosis-aenderung";"2026-12-01";;;"Metoprolol";"100 mg";"50 mg auf 100 mg"',
        '"nebenwirkung";"2026-12-02";;;"Metoprolol";;"Übelkeit, Stärke 2"',
        '',
      ]);
    });

    test('Medikamente: verschiedene Stückzahlen je Uhrzeit, alte Einnahmen behalten ihre', () async {
      const med = MedsCompanion(
        name: Value('Mittel A'),
        dose: Value('10 mg'),
        perIntake: Value(1),
        startDay: Value('2026-11-01'),
      );
      const slots = [8 * 60, 20 * 60];
      final id = await db.saveMed(med, slots);
      await db.take(id, '2026-11-30', slots.last, 1);
      await db.saveMed(
        med.copyWith(id: Value(id)),
        slots,
        pieces: [1, 2.5],
        doseFrom: '2026-12-01',
      );
      await db.take(id, '2026-12-01', slots.last, 2.5);
      final [_, before, after, change, _] = await lines('medikamente');
      expect(before, endsWith(';"20:00";"Mittel A";"10 mg";1'));
      expect(after, endsWith(';"20:00";"Mittel A";"10 mg";2,5'));
      expect(
        change,
        '"dosis-aenderung";"2026-12-01";;;"Mittel A";"10 mg";'
        '"08:00 1 Stück, 20:00 1 Stück auf 08:00 1 Stück, 20:00 2½ Stück"',
      );
    });

    test('Medikamente: bei Bedarf statt einer geplanten Uhrzeit', () async {
      final id = await db.saveMed(
        const MedsCompanion(
          name: Value('Mittel A'),
          dose: Value('10 mg'),
          perIntake: Value(1),
          startDay: Value('2026-11-01'),
          asNeeded: Value(true),
        ),
        const [],
      );
      await db.takeAsNeeded(id, DateTime(2026, 12, 1, 14, 20), 1.5);
      expect((await lines('medikamente'))[1], '"einnahme";"2026-12-01";"14:20";"bei Bedarf";"Mittel A";"10 mg";1,5');
    });

    test('Stimmung und Schlaf: je Tag eine Zeile, auch wenn nur eins von beiden da ist', () async {
      await db.saveDayLog('2026-12-01', const DayLogDraft(mood: 4, drive: 2, word: 'müde', elevated: false));
      await db.saveSleepDiary(
        '2026-12-02',
        SleepTimes(
          bedAtMs: DateTime(2026, 12, 1, 23, 15).millisecondsSinceEpoch,
          upAtMs: DateTime(2026, 12, 2, 7).millisecondsSinceEpoch,
          minutes: 430,
        ),
        latencyMin: 20,
        wakings: 2,
        awakeMin: 15,
        rested: 3,
      );
      await db.saveDayLog('2026-12-03', const DayLogDraft(sleepMin: 390));
      await db.saveWatchNights([
        WatchNight(
          day: '2026-12-04',
          bedAtMs: DateTime(2026, 12, 3, 23, 5).millisecondsSinceEpoch,
          upAtMs: DateTime(2026, 12, 4, 6, 40).millisecondsSinceEpoch,
          minutes: 432,
          awakeMin: 23,
        ),
      ]);
      await db.saveWatchSleep(
        WatchSleep(
          nights: [],
          naps: [
            for (final (d, from) in [('2026-12-04', 13), ('2026-12-04', 16), ('2026-12-05', 14)])
              WatchNap(
                day: d,
                startMs: DateTime.parse('$d $from:00').millisecondsSinceEpoch,
                endMs: DateTime.parse('$d $from:30').millisecondsSinceEpoch,
                minutes: 30,
                inPause: false,
              ),
          ],
        ),
      );
      expect(await lines('stimmung-schlaf'), [
        '\uFEFF${heads['stimmung-schlaf']}',
        '"2026-12-01";4;2;"müde";"nein";;;;;;;;;',
        '"2026-12-02";;;;;430;"Schlaftagebuch";"23:15";"07:00";20;2;15;3;',
        '"2026-12-03";;;;;390;"von Hand";;;;;;;',
        '"2026-12-04";;;;;432;"von der Uhr";"23:05";"06:40";;;23;;60',
        '"2026-12-05";;;;;;;;;;;;;30',
        '',
      ]);
    });

    test('Tagesfelder: jede Spalte ihr Wert, 0 ist ein Eintrag', () async {
      await db.saveDayLog(
        '2026-12-01',
        const DayLogDraft(
          appetite: 5,
          consumption: {Substance.caffeine: 3, Substance.alcohol: 0, Substance.nicotine: 7},
          symptoms: {Complaint.head: 0, Complaint.stomach: 1, Complaint.heart: 2, Complaint.tremor: 3},
        ),
      );
      await db.saveWeight('2026-12-01', 72500);
      await db.saveWeight('2026-12-02', 72000);
      expect(await lines('tagesfelder'), [
        '\uFEFF${heads['tagesfelder']}',
        '"2026-12-01";3;0;7;0;1;2;3;5;72,5',
        '"2026-12-02";;;;;;;;;72',
        '',
      ]);
    });

    test('Bögen: Punkte nur beendet und in der aktuellen Version, Antworten immer', () async {
      final phq = boegen.firstWhere((b) => b.id == 'phq9');
      final values = {for (final (i, item) in phq.items.indexed) item.id: i % 3};
      final at = DateTime(2026, 12, 1, 19);
      Future<void> fill(String bogen, int version, bool complete, int hour, [Map<String, int?>? answers]) => db
          .into(db.questionnaireAnswers)
          .insert(
            QuestionnaireAnswersCompanion.insert(
              id: newId(),
              bogenId: bogen,
              version: version,
              day: '2026-12-01',
              at: DateTime(2026, 12, 1, hour),
              answers: jsonEncode(answers ?? values),
              complete: complete,
              updatedAt: at,
            ),
          );
      await fill('phq9', phq.version, true, 10);
      await fill('phq9', phq.version + 1, true, 11);
      await fill('phq9', phq.version, false, 12);
      await fill('weg', 1, true, 13, {'a': 2, 'b': null});
      await db.saveDiagnose(
        const DiagnosesCompanion(label: Value('Heuschnupfen'), icd: Value('J30.1'), suspected: Value(true)),
      );
      final points = (await questionnaireScore(
        json: phq.json,
        values: [for (final MapEntry(key: item, :value) in values.entries) QValue(item: item, value: value)],
      )).total!;
      expect(points, greaterThan(0));
      final answers = [for (final MapEntry(key: item, :value) in values.entries) '$item=$value'].join(', ');
      expect(await lines('frageboegen-diagnosen'), [
        '\uFEFF${heads['frageboegen-diagnosen']}',
        '"bogen";"2026-12-01";"PHQ-9";${phq.version};"ja";${points.round()};"$answers";;',
        '"bogen";"2026-12-01";"PHQ-9";${phq.version + 1};"ja";;"$answers";;',
        '"bogen";"2026-12-01";"PHQ-9";${phq.version};"nein";;"$answers";;',
        '"bogen";"2026-12-01";"weg";1;"ja";;"a=2, b=";;',
        '"diagnose";;"Heuschnupfen";;;;;"ja";"J30.1"',
        '',
      ]);
    });

    test('liegt kein Bogen bei, stehen Kennung und Antworten trotzdem da, nur die Punkte fehlen', () async {
      await fillSample(db, today: await db.today(), days: 20, boegen: testBoegen);
      final fills = await db.liveAnswers();
      final csv = (await exportCsvTexts(db, day))['kriegich-frageboegen-diagnosen-$day.csv']!;
      final rows = cells(csv).where((row) => row.first == 'bogen');
      expect(rows, hasLength(fills.length));
      expect({for (final row in rows) row[2]}, {'who5', 'phq9', 'gad7'});
      expect({for (final row in rows) row[5]}, {''});
      expect(rows.map((row) => row[6]), everyElement(contains('1=')));
    });

    test('Protokolle: Stimmungen einer Aktivität stehen nicht unter Stärke', () async {
      await db.addAnxiety(
        at: DateTime(2026, 12, 1, 9, 5),
        strength: 8,
        minutes: 20,
        trigger: 'Bahn\nLärm',
        helped: 'Atmen\nMusik',
      );
      await db.update(db.anxietyLog).write(const AnxietyLogCompanion(after: Value(3)));
      final walk = await db.addActivity('Spazieren');
      await db
          .into(db.activityLog)
          .insert(
            ActivityLogCompanion.insert(
              id: 'a',
              activityId: walk,
              day: '2026-12-01',
              startedAt: DateTime(2026, 12, 1, 15, 30),
              before: const Value(2),
              after: const Value(4),
              mastery: const Value(6),
              pleasure: const Value(8),
              updatedAt: DateTime.now(),
            ),
          );
      await db.deleteActivity(walk);
      await db.addSituation(
        at: DateTime(2026, 12, 2, 10),
        situation: 'Streit am Telefon',
        feeling: 'Angst',
        strength: 7,
        thought: 'Das war unfair',
      );
      expect(await lines('protokolle'), [
        '\uFEFF${heads['protokolle']}',
        '"angst";"2026-12-01";"09:05";"Bahn, Lärm";8;3;"Dauer 20 Minuten, Geholfen: Atmen, Musik"',
        '"aktivitaet";"2026-12-01";"15:30";"Spazieren";;;'
            '"Stimmung vorher 2, Stimmung nachher 4, Bewältigung 6, Freude 8"',
        '"situation";"2026-12-02";"10:00";"Streit am Telefon";7;;"Gefühl: Angst, Gedanke: Das war unfair"',
        '',
      ]);
    });

    test('DBT: eine Zeile je Feld, entfernte Felder und Skills behalten ihren Namen', () async {
      await db.setDbtOn(true);
      await db.addSkill('Igelball', high: true);
      final skill = (await db.liveSkills()).single.id;
      final of = {for (final f in await db.liveDiaryFields()) f.label: f.id};
      await db.addTension(DateTime(2026, 12, 1, 12, 5), 80);
      await db
          .into(db.diaryCards)
          .insert(
            DiaryCardsCompanion.insert(
              id: 'k',
              day: '2026-12-01',
              values: jsonEncode({of['Wut']: 3, of['Substanzen']: 0}),
              // „gehandelt“ geht auch ohne Stärke
              acted: jsonEncode([of['Selbstverletzung']]),
              skills: jsonEncode([skill]),
              updatedAt: DateTime.now(),
            ),
          );
      await db.deleteDiaryField(of['Wut']!);
      await db.deleteSkill(skill);
      expect(await lines('dbt'), [
        '\uFEFF${heads['dbt']}',
        '"spannung";"2026-12-01";"12:05";"Spannung";80;',
        '"tagebuchkarte";"2026-12-01";;"Wut";3;',
        '"tagebuchkarte";"2026-12-01";;"Selbstverletzung";;"ja"',
        '"tagebuchkarte";"2026-12-01";;"Substanzen";0;"nein"',
        '"tagebuchkarte";"2026-12-01";;"Skills";"Igelball";',
        '',
      ]);
    });

    test('Essen: jede Mahlzeit mit Topf, Gelöschtes fehlt, Gerichte bleiben im JSON', () async {
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)),
        '400 g Hackfleisch',
      );
      final pot = await db.cook(await db.dish(id), '2026-12-01');
      await db.saveMeal(
        MealsCompanion(
          day: const Value('2026-12-02'),
          at: Value(DateTime(2026, 12, 2, 12, 5)),
          name: const Value('Chili'),
          dishId: Value(id),
          potId: Value(pot.id),
          share: const Value(1.5),
          shareKind: const Value(ShareKind.portion),
          liked: const Value(3),
        ),
      );
      await db.saveMeal(const MealsCompanion(day: Value('2026-12-01'), name: Value('Suppe bei Oma')));
      final gone = await db.saveMeal(const MealsCompanion(day: Value('2026-12-01'), name: Value('Döner')));
      await db.deleteMeal(gone);
      await db.deletePot(pot.id);
      expect(await lines('essen'), [
        '\uFEFF${heads['essen']}',
        '"2026-12-01";;"Suppe bei Oma";;;;;;;;;',
        '"2026-12-02";"12:05";"Chili";1,5;"Gern";"2026-12-01";;;;;;',
        '',
      ]);
      expect((await tables())['ingredients']!.single['raw'], '400 g Hackfleisch');
    });

    test('Essen: Anteil und Gramm in eigenen Spalten, eigene Kalorien dabei, der Rest im JSON', () async {
      await db.savePrefs(
        const SettingsCompanion(
          foodOn: Value(true),
          kcalOn: Value(true),
          kcalGoal: Value(2200),
          heightCm: Value(180),
          birthYear: Value(1990),
          formula: Value(Formula.m),
          activity: Value(1.6),
        ),
      );
      final id = await db.saveDish(
        const DishesCompanion(name: Value('Chili'), effort: Value(Effort.cook)),
        '400 g Hackfleisch',
      );
      final line = LineSpot((await db.dishLines(id)).single.id);
      await db.savePack('4006381333931', name: 'Hack', kcal100: 230, source: KcalSource.off, spot: line);
      final pot = await db.cook(await db.dish(id), '2026-12-01');
      await db.setPotWeight(pot.id, 800);
      for (final (share, kind) in [(0.5, ShareKind.fraction), (300.0, ShareKind.grams)]) {
        await db.saveMeal(
          MealsCompanion(
            day: const Value('2026-12-01'),
            name: const Value('Chili'),
            potId: Value(pot.id),
            share: Value(share),
            shareKind: Value(kind),
          ),
        );
      }
      await db.saveMeal(
        const MealsCompanion(
          day: Value('2026-12-02'),
          name: Value('Döner'),
          kcalMin: Value(500),
          kcalMax: Value(900),
          proteinMin: Value(19),
          proteinMax: Value(36.5),
          carbsMin: Value(0),
        ),
      );
      expect((await lines('essen')).skip(1), [
        '"2026-12-01";;"Chili";;;"2026-12-01";0,5;;;;;',
        '"2026-12-01";;"Chili";;;"2026-12-01";;300;;;;',
        '"2026-12-02";;"Döner";;;;;;800;32;;0',
        '',
      ]);

      final out = await tables();
      final prefs = out['settings']!.single;
      expect(
        [
          for (final name in ['kcalGoal', 'heightCm', 'birthYear', 'formula', 'activity']) prefs[name],
        ],
        [2200, 180, 1990, 'm', 1.6],
      );
      expect((out['barcodes']!.single['ean'], out['groceries']!.single['kcal100']), ('4006381333931', 230));
      final cooked = out['pots']!.single;
      expect([cooked['weightG'], cooked['parts']], [800, contains('"kcal100":230.0')]);
    });

    test('Termine: Rückblick beim eigenen Termin, abgehakte Notiz mit Tag', () async {
      final id = await db.saveAppointment(title: 'Frau Kranz', at: DateTime(2026, 12, 1, 15), kind: ApptKind.therapy);
      await db.saveAppointment(title: 'Dr. Berg', at: DateTime(2026, 12, 5, 10, 30), kind: ApptKind.psychiatry);
      await db.saveSessionReview(id, understood: 4, topics: 3, overall: 5, takeaway: 'Pausen einplanen.');
      final wrote = DateTime(2026, 12, 2, 1);
      await db
          .into(db.appointmentNotes)
          .insert(
            AppointmentNotesCompanion.insert(
              id: 'n',
              body: 'Neues Rezept',
              doneAt: Value(DateTime(2026, 12, 5, 11)),
              createdAt: wrote,
              updatedAt: wrote,
            ),
          );
      expect(await lines('termine'), [
        '\uFEFF${heads['termine']}',
        '"termin";"2026-12-01";"15:00";"Frau Kranz";"Psychotherapie";',
        '"termin";"2026-12-05";"10:30";"Dr. Berg";"Psychiater";',
        // nachts um eins ist noch der Tag davor
        '"notiz";"2026-12-01";"01:00";;"Neues Rezept";"abgehakt am 2026-12-05"',
        '"stundenrueckblick";"2026-12-01";"15:00";"Frau Kranz";"Pausen einplanen.";"verstanden 4, Themen 3, insgesamt 5"',
        '',
      ]);
    });

    test('90 Tage: jede Zeile der Datenbank steht genau einmal in ihrer Tabelle', () async {
      await fillSample(db, today: await db.today(), boegen: testBoegen);
      final out = {for (final MapEntry(key: slug, value: text) in (await csv()).entries) slug: cells(text)};
      expect(out.keys, heads.keys);
      for (final MapEntry(key: slug, value: rows) in out.entries) {
        expect(rows.first.join(';'), heads[slug]);
        for (final row in rows) {
          expect(row, hasLength(rows.first.length), reason: '$slug $row');
        }
      }
      Future<int> live(String table) async {
        final all = await db.customSelect('SELECT count(*) AS n FROM "$table" WHERE deleted_at IS NULL').getSingle();
        return all.read<int>('n');
      }

      int kinds(String slug, String kind) => out[slug]!.where((row) => row.first == kind).length;
      int filled(String slug, String column) {
        final at = out[slug]!.first.indexOf(column);
        return out[slug]!.skip(1).where((row) => row[at].isNotEmpty).length;
      }

      int dayFields(List<String> columns) => columns.fold(0, (sum, c) => sum + filled('tagesfelder', c));

      expect(
        {
          'completions': out['aufgaben']!.length - 1,
          'task_notes': filled('aufgaben', 'notiz'),
          'intakes': kinds('medikamente', 'einnahme'),
          'dose_changes': kinds('medikamente', 'dosis-aenderung'),
          'side_effects': kinds('medikamente', 'nebenwirkung'),
          'moods': filled('stimmung-schlaf', 'stimmung'),
          'sleep': filled('stimmung-schlaf', 'schlaf_min'),
          'naps': filled('stimmung-schlaf', 'nickerchen_min'),
          'consumption': dayFields(['koffein', 'alkohol', 'nikotin']),
          'symptoms': dayFields(['kopf', 'magen', 'herzrasen', 'zittern']),
          'appetite': filled('tagesfelder', 'appetit'),
          'weights': filled('tagesfelder', 'gewicht_kg'),
          'questionnaire_answers': kinds('frageboegen-diagnosen', 'bogen'),
          'diagnoses': kinds('frageboegen-diagnosen', 'diagnose'),
          'anxiety_log': kinds('protokolle', 'angst'),
          'activity_log': kinds('protokolle', 'aktivitaet'),
          'situations': kinds('protokolle', 'situation'),
          'tension_log': kinds('dbt', 'spannung'),
          'appointments': kinds('termine', 'termin'),
          'appointment_notes': kinds('termine', 'notiz'),
          'session_reviews': kinds('termine', 'stundenrueckblick'),
          'meals': out['essen']!.length - 1,
          'diary_cards': {
            for (final row in out['dbt']!)
              if (row.first == 'tagebuchkarte') row[1],
          }.length,
          // die Testdaten bewerten nur Aktivitäten
          'task_ratings': 0,
        },
        {
          for (final MapEntry(key: table, value: goes) in decided.entries)
            if (goes == Goes.table) table: await live(table),
        },
      );
      expect(filled('frageboegen-diagnosen', 'punkte'), kinds('frageboegen-diagnosen', 'bogen'));
    });
  });

  group('Dateien', () {
    late Directory cache;
    setUp(() => cache = Directory.systemTemp.createTempSync('schritt_export_'));
    tearDown(() => cache.deleteSync(recursive: true));

    Set<String> names() => {for (final f in cache.listSync(recursive: true).whereType<File>()) f.uri.pathSegments.last};

    test('JSON ohne BOM, CSV mit, und der nächste Start räumt sie weg', () async {
      await db.addTension(DateTime.now(), 40);
      final [json] = await writeExport(db, ExportFormat.json, dir: () async => cache);
      expect(json.readAsBytesSync().first, '{'.codeUnitAt(0));
      final [csv] = await writeExport(db, ExportFormat.csv, dir: () async => cache);
      expect(json.uri.pathSegments.last, matches(r'^kriegich-export-\d{4}-\d\d-\d\d\.json$'));
      expect(csv.uri.pathSegments.last, matches(r'^kriegich-dbt-\d{4}-\d\d-\d\d\.csv$'));
      expect(csv.readAsBytesSync().take(3), [0xEF, 0xBB, 0xBF]);

      for (final name in ['share_plus/kriegich-export-$day.json', 'Kriegich-$day-$day.pdf', 'schritt-$day-$day.pdf']) {
        File('${cache.path}/$name').createSync(recursive: true);
      }
      for (final name in ['Kriegich-sicherung-$day.db', 'schritt-13.apk', 'anderes.json']) {
        File('${cache.path}/$name').createSync();
      }
      await clearShared(dir: () async => cache);
      expect(names(), {'Kriegich-sicherung-$day.db', 'schritt-13.apk', 'anderes.json'});
    });

    test('bricht das Schreiben ab, bleibt nichts liegen, auch nichts vom Lauf davor', () async {
      await fillSample(db, today: await db.today(), days: 20, boegen: testBoegen);
      await writeExport(db, ExportFormat.json, dir: () async => cache);
      expect(names(), hasLength(1));
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => writeExport(db, ExportFormat.csv, dir: () async => cache),
          _Unwritable('kriegich-termine'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(names(), isEmpty);
    });

    test('ein neuer Lauf räumt den alten weg und nimmt einen eigenen Ordner, geteilte Kopien bleiben', () async {
      File('${cache.path}/share_plus/kriegich-export-$day.json').createSync(recursive: true);
      final [first] = await writeExport(db, ExportFormat.json, dir: () async => cache);
      final [second] = await writeExport(db, ExportFormat.json, dir: () async => cache);
      expect(first.path, isNot(second.path));
      expect((first.existsSync(), second.existsSync()), (false, true));
      expect(File('${cache.path}/share_plus/kriegich-export-$day.json').existsSync(), isTrue);
    });

    test('was sich nicht löschen lässt, hält das Aufräumen nicht auf und wirft nicht', () async {
      final stuck = Directory('${cache.path}/a')..createSync();
      final closed = Directory('${cache.path}/b')..createSync();
      File('${stuck.path}/kriegich-export-$day.json').createSync();
      for (var i = 0; i < 5; i++) {
        File('${cache.path}/c$i/kriegich-dbt-$day.csv').createSync(recursive: true);
      }
      Process.runSync('chmod', ['555', stuck.path]);
      Process.runSync('chmod', ['000', closed.path]);
      addTearDown(() => Process.runSync('chmod', ['755', stuck.path, closed.path]));
      try {
        await clearShared(dir: () async => cache);
      } finally {
        Process.runSync('chmod', ['755', stuck.path, closed.path]);
      }
      expect(names(), {'kriegich-export-$day.json'});
      await clearShared(dir: () async => throw const FileSystemException('kein Ordner'));
    });
  });

  group('Seite', () {
    late Directory cache;
    late List<List<String>> shared;
    late bool fails;
    late bool noMenu;
    // hält das Schreiben an, solange der Test es will
    Completer<void>? hold;

    setUp(() {
      cache = Directory.systemTemp.createTempSync('schritt_export_');
      shared = [];
      fails = false;
      noMenu = false;
      hold = null;
      final channels = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      channels.setMockMethodCallHandler(paths, (_) async {
        await hold?.future;
        return fails ? throw PlatformException(code: 'x') : cache.path;
      });
      channels.setMockMethodCallHandler(share, (call) async {
        // wie Share.kt: Ordner leeren, Kopien anlegen, erst dann das Menü; das Ziel liest nur die Kopie
        final copies = Directory('${cache.path}/share_plus')..createSync();
        for (final f in copies.listSync()) {
          f.deleteSync();
        }
        final paths = [for (final p in call.arguments['paths'] as List) p as String];
        for (final p in paths) {
          File(p).copySync('${copies.path}/${p.split('/').last}');
        }
        if (noMenu) throw PlatformException(code: 'Share failed');
        shared.add([for (final p in paths) p.split('/').last]);
        return '';
      });
      addTearDown(() {
        channels.setMockMethodCallHandler(paths, null);
        channels.setMockMethodCallHandler(share, null);
        cache.deleteSync(recursive: true);
      });
    });

    List<String> left() =>
        [for (final f in cache.listSync(recursive: true).whereType<File>()) f.path.replaceFirst('${cache.path}/', '')]
          ..sort();

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pumpAndSettle();
      }
    }

    Future<void> until(WidgetTester tester, bool Function() ready) async {
      for (var i = 0; i < 50 && !ready(); i++) {
        await settle(tester);
      }
      expect(ready(), isTrue);
    }

    void phone(WidgetTester tester, {double scale = 1}) {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    Future<void> show(WidgetTester tester, Widget page, {Brightness brightness = Brightness.light}) async {
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildTheme(brightness),
          locale: const Locale('de'),
          supportedLocales: const [Locale('de')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: page,
        ),
      );
      await settle(tester);
    }

    SettingsScreen settings() => SettingsScreen(
      db: db,
      notifier: FakeNotifier(),
      calendars: FakeCalendars(),
      unlocker: FakeUnlocker(),
      boegen: () async => boegen,
    );

    Future<void> open(WidgetTester tester) async {
      await tester.scrollUntilVisible(find.text('Daten exportieren'), 200, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Daten exportieren'));
      await settle(tester);
    }

    const jsonWarning = 'Die Datei ist nicht verschlüsselt und enthält auch Diagnosen, Protokolle und deine Reisen.';
    const csvWarning = 'Die Dateien sind nicht verschlüsselt und enthalten auch Diagnosen und Protokolle.';

    testWidgets('acht Tabellen ins Teilen-Menü, ohne DBT, beim nächsten Start sind sie weg', (tester) async {
      phone(tester);
      await tester.runAsync(() async {
        await fillSample(db, today: await db.today(), boegen: testBoegen);
        await db.delete(db.tensionLog).go();
        await db.delete(db.diaryCards).go();
        await db.setDbtOn(false);
      });
      await show(tester, settings());
      await open(tester);
      // die Beispieldaten haben einen Plan
      expect(find.textContaining(jsonWarning), findsOneWidget);
      await tester.tap(find.text('CSV'));
      await tester.pumpAndSettle();
      expect(find.text(csvWarning), findsOneWidget);
      expect(find.textContaining(jsonWarning), findsNothing);
      expect(shared, isEmpty);

      await tester.tap(find.text('Teilen'));
      await until(tester, () => shared.isNotEmpty);
      expect(
        [for (final name in shared.single) name.replaceFirst(RegExp(r'-\d{4}-\d\d-\d\d\.csv$'), '')],
        [
          for (final slug in heads.keys)
            if (slug != 'dbt') 'kriegich-$slug',
        ],
      );
      await settle(tester);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNotNull);
      expect(left(), [for (final name in shared.single..sort()) 'share_plus/$name']);
      await tester.runAsync(clearShared);
      expect(left(), isEmpty);
      await tester.pump(const Duration(minutes: 10));
    });

    testWidgets('während des Schreibens geht nichts anderes, ein Fehler lässt sich wiederholen', (tester) async {
      phone(tester);
      await tester.runAsync(() => db.addTension(DateTime.now(), 40));
      await show(tester, ExportScreen(db));
      fails = true;
      hold = Completer();
      await tester.tap(find.text('Teilen'));
      await settle(tester);
      expect(find.text('Der Export wird geschrieben …'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
      await tester.tap(find.text('CSV'), warnIfMissed: false);
      await tester.pump();
      expect(find.text(jsonWarning), findsOneWidget);
      hold!.complete();
      await until(tester, () => find.textContaining('hat nicht geklappt').evaluate().isNotEmpty);
      expect(shared, isEmpty);
      expect(find.textContaining('PlatformException'), findsNothing);

      fails = false;
      await tester.scrollUntilVisible(find.text('Teilen'), 100);
      await tester.pump();
      await tester.tap(find.text('Teilen'));
      await until(tester, () => shared.isNotEmpty);
      expect(shared.single, [startsWith('kriegich-export-')]);
      await settle(tester);
      expect(find.textContaining('hat nicht geklappt'), findsNothing);
      await tester.pump(const Duration(minutes: 10));
    });

    testWidgets('nach dem Teilen ist das Original weg, die Kopie zehn Minuten später, sonst nichts', (tester) async {
      phone(tester);
      await show(tester, ExportScreen(db));
      Future<void> send(int count) async {
        await tester.tap(find.text('Teilen'));
        await until(tester, () => shared.length == count);
        await settle(tester);
      }

      await send(1);
      expect(left(), ['share_plus/${shared.single.single}']);
      // das zweite Teilen gibt der neuen Kopie wieder volle zehn Minuten
      await tester.pump(const Duration(minutes: 9));
      await send(2);
      await tester.pump(const Duration(minutes: 9));
      await settle(tester);
      expect(left(), ['share_plus/${shared.last.single}']);

      for (final name in [
        'share_plus/Kriegich-$day-$day.pdf',
        'Kriegich-$day-$day.pdf',
        'Kriegich-sicherung-$day.db',
      ]) {
        File('${cache.path}/$name').createSync();
      }
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      expect(left(), ['Kriegich-$day-$day.pdf', 'Kriegich-sicherung-$day.db', 'share_plus/Kriegich-$day-$day.pdf']);
    });

    testWidgets('geht das Menü nicht auf, sind Original und Kopie sofort weg', (tester) async {
      phone(tester);
      noMenu = true;
      await show(tester, ExportScreen(db));
      await tester.tap(find.text('Teilen'));
      await until(tester, () => find.textContaining('hat nicht geklappt').evaluate().isNotEmpty);
      await settle(tester);
      expect(left(), isEmpty);
    });

    testWidgets('zwei schnelle Tipps auf „Teilen“ sind einer', (tester) async {
      phone(tester);
      await show(tester, ExportScreen(db));
      await tester.tap(find.text('Teilen'));
      await tester.tap(find.text('Teilen'));
      await until(tester, () => shared.isNotEmpty);
      await settle(tester);
      expect(shared, hasLength(1));
      await tester.pump(const Duration(minutes: 10));
    });

    testWidgets('die Hinweise versprechen nicht zu viel', (tester) async {
      phone(tester);
      await show(tester, ExportScreen(db));
      expect(find.textContaining('Gesundheitsakte und Hausapotheke kommen nie in den Export.'), findsOneWidget);
      expect(
        find.textContaining(
          'Es fehlen alle Fotos (Wecker, Kleidung, Pflanzen, Nachweise und Dein Monat), deine gemerkten Orte und '
          'alles, was nur zu diesem Handy gehört, etwa die Verknüpfungen mit dem Kalender.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('CSV'));
      await tester.pumpAndSettle();
      expect(find.text('Tabellen mit deinen Einträgen, zum Beispiel für Excel. Mehr steht in JSON.'), findsOneWidget);
    });

    testWidgets('der Satz zu Plänen und Zeichen steht nur bei JSON und nur mit einem Eintrag', (tester) async {
      phone(tester);
      const plan = 'Darin stehen auch deine Pläne, Zeichen und Nummern.';
      await show(tester, ExportScreen(db));
      await settle(tester);
      expect(find.text(jsonWarning), findsOneWidget);
      expect(find.textContaining('Pläne'), findsNothing);

      // auch ein gelöschter Eintrag steht noch in der Datei
      await tester.runAsync(() async {
        await db.deletePlanItem(
          await db.savePlanItem(
            stage: PlanStage.crisis,
            kind: PlanKind.person,
            body: 'Meine Praxis',
            phone: '0000 1234',
          ),
        );
      });
      await show(tester, ExportScreen(db));
      await settle(tester);
      expect(find.text('$jsonWarning $plan'), findsOneWidget);
      await tester.tap(find.text('CSV'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Pläne'), findsNothing);
    });

    for (final (table, row) in [
      ('signs', "(id, kind, days, from_day, updated_at) VALUES ('a', 'left', 3, '2036-12-01', '$_at')"),
      ('sign_days', "(sign_id, day, yes, updated_at) VALUES ('a', '2036-12-01', 1, '$_at')"),
      ('sign_notes', "(id, day, sign_ids, answer, updated_at) VALUES ('a', '2036-12-01', '[]', 'no', '$_at')"),
      ('small_views', "(id, from_day, to_day, updated_at) VALUES ('a', '2036-12-01', '2036-12-03', '$_at')"),
    ]) {
      testWidgets('der Satz steht auch da, wenn nur $table gefüllt ist', (tester) async {
        phone(tester);
        await tester.runAsync(() async {
          await db.customStatement('PRAGMA foreign_keys = OFF');
          await db.customStatement('INSERT INTO $table $row');
        });
        await show(tester, ExportScreen(db));
        await settle(tester);
        expect(find.text('$jsonWarning Darin stehen auch deine Pläne, Zeichen und Nummern.'), findsOneWidget);
      });
    }

    testWidgets('wer die Seite vorher verlässt, teilt nichts', (tester) async {
      phone(tester);
      await show(tester, settings());
      await open(tester);
      hold = Completer();
      await tester.tap(find.text('Teilen'));
      await settle(tester);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      hold!.complete();
      // schreiben und löschen braucht mehrere Runden
      for (var i = 0; i < 4; i++) {
        await settle(tester);
      }
      expect(find.byType(ExportScreen), findsNothing);
      expect(shared, isEmpty);
      expect(left(), isEmpty);
    });

    testWidgets('ohne Einträge sagt CSV das und öffnet kein Teilen-Menü', (tester) async {
      phone(tester);
      await show(tester, ExportScreen(db));
      await tester.tap(find.text('CSV'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Teilen'));
      await until(tester, () => find.text('Es gibt noch keine Einträge zum Exportieren.').evaluate().isNotEmpty);
      expect(shared, isEmpty);
      await tester.tap(find.text('JSON'));
      await tester.pumpAndSettle();
      expect(find.textContaining('noch keine Einträge'), findsNothing);
    });

    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('passt, Tippflächen und Kontrast: ${brightness.name}, ${(scale * 100).round()} %', (tester) async {
          phone(tester, scale: scale);
          final semantics = tester.ensureSemantics();
          fails = true;
          await show(tester, ExportScreen(db), brightness: brightness);
          for (final format in ['JSON', 'CSV']) {
            await tester.tap(find.text(format));
            await tester.pumpAndSettle();
            await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
            await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
          await tester.tap(find.text('JSON'));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(find.text('Teilen'), 100);
          await tester.ensureVisible(find.text('Teilen'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Teilen'));
          await until(tester, () => find.textContaining('hat nicht geklappt').evaluate().isNotEmpty);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          expect(tester.takeException(), isNull);
          semantics.dispose();
        });
      }
    }

    testWidgets('frisch und alles aus, neu ist nur „Daten“', (tester) async {
      tester.view.physicalSize = const Size(1080, 9000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => db.savePrefs(const SettingsCompanion(onboarded: Value(true), notifyAsked: Value(true))),
      );
      // „Bei Beschwerden …: 112“ auf der Hilfe-Seite gehört zu keinem Bereich
      final later = RegExp(
        'Frageb|Bogen|Spannung|Skills|Tagebuch|Konsum|(?<!Bei )Beschwerden|Appetit|Gewicht|aufgedreht|Situation|Hausaufgabe'
        '|Bewältigung|Stunde|Wie war die Nacht|Abgesetzt|Dosis|Diagnose',
      );
      final today = (await tester.runAsync(db.today))!;
      final cal = FakeCalendars();
      final notifier = FakeNotifier();
      for (final (name, page) in [
        (
          'Heute',
          Shell(
            db: db,
            notifier: notifier,
            calendars: cal,
            unlocker: FakeUnlocker(),
            replanner: Replanner(db, notifier, cal, waker: FakeWaker(), vision: FakeVision(), dir: cache),
            boegen: () async => boegen,
          ),
        ),
        ('Verlauf', HistoryScreen(db: db)),
        ('Hilfe', HelpScreen(db: db, today: ValueNotifier<Today?>(null))),
        (
          'Abend-Check',
          Scaffold(
            body: Builder(
              builder: (context) =>
                  TextButton(onPressed: () => showEveningCheck(context, db, today), child: const Text('auf')),
            ),
          ),
        ),
        ('Einstellungen', settings()),
      ]) {
        await show(tester, page);
        if (name == 'Abend-Check') {
          await tester.tap(find.text('auf'));
          await settle(tester);
          expect(find.text('Fertig'), findsOneWidget);
          expect(find.text('Stimmung'), findsOneWidget);
        }
        expect(find.byType(Text), findsWidgets, reason: name);
        expect(find.textContaining(later), findsNothing, reason: name);
      }
      expect(find.text('Daten'), findsOneWidget);
      expect(find.text('Daten exportieren'), findsOneWidget);
      await open(tester);
      expect(find.text(jsonWarning), findsOneWidget);
    });
  });
}

// eine Datei mit diesem Namen lässt sich nicht schreiben, wie bei vollem Speicher
base class _Unwritable extends IOOverrides {
  _Unwritable(this.name);

  final String name;

  @override
  File createFile(String path) => super.createFile(path.contains(name) ? '/gibt/es/nicht' : path);
}
