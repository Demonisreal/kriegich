import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/comeback.dart';
import 'package:schritt/src/rust/api/food.dart' show Effort;
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/therapy.dart' show Rated, Substance;
import 'package:schritt/src/rust/api/watch.dart' show WatchNight;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

// Regeln, Geplantes und Merker sind keine Spur
const noTrace = {
  'tasks', 'task_rules', 'task_aways', 'goals', 'goal_days', 'auto_rescue', 'meds', 'med_slots', 'dose_changes', //
  'area_switches', 'cal_links', 'hints_dismissed', 'sync_state', 'outbox',
  // ein Plan für einen Tag, kein Eintrag an ihm
  'meal_plan', 'week_items', 'visits', 'visit_steps', 'journeys',
  // Einträge ohne App-Tag
  'session_reviews', 'appointment_notes', 'med_counts', 'wake_log', 'balances', 'expenses',
  // Einstellungen, Listen und Vorlagen
  'settings', 'rooms', 'subtasks', 'wake_targets', 'wake_refs', 'alarms', 'appointments', 'milestones', //
  'activities', 'diagnoses', 'skills', 'diary_fields', 'dishes', 'groceries', 'ingredients', 'shopping', //
  'plan_items', 'barcodes', 'sleep_programs', 'money_items', 'ways', 'trips', 'gift_people', 'gifts', 'ideas',
  'clothes', 'plants', 'grocery_marks', 'receipts', 'receipt_lines', 'receipt_names', 'receipt_drafts',
  'stash_items', 'shops', 'shop_ticks', 'shelf_prices', 'cloth_matches', 'clothes_asked',
  // nachgetragene und geplante Tage
  'checkups', 'lab_reports', 'lab_values', 'shots', 'findings', //
  'signs',
  // eine Liste, der Abend selbst steht in watched
  'wishes',
  // die Antwort auf einen Hinweis ist ein Merker wie hints_dismissed
  'sign_notes',
  // hat statt eines Tages einen Zeitraum, traces nimmt jeden Tag daraus
  'small_views',
  'bath_steps', 'topics',
  // ein Heft zum Ansehen, kein Eintrag am Tag
  'month_photos', 'month_skips',
  // kommen nur von der Uhr oder aus der Datei, wie ihre Nächte
  'naps',
  // die Spur ist der Abschluss
  'proofs', 'places', 'focus_runs',
  // Merker und Stände, die Spur ist das, woraus sie entstehen
  'film_marks', 'climb_days', 'climb_picks', 'hut_days', 'hut_picks',
  // Pläne, Listen und Beträge
  'save_goals', 'save_steps', 'cars', 'car_log', 'cook_days', 'cook_runs', 'outings', 'outing_marks', //
  'makeovers', 'makeover_ideas',
  // kommen nur von der Uhr
  'pulse_hours', 'oxygen_nights', 'workouts',
  // gilt nur heute und ist am nächsten Tag weg
  'fridge_rounds',
  // Angebote sind keine Käufe, die Spur ist der Haken
  'flyers', 'flyer_offers', 'flyer_names',
  // die Spur ist die Zeile in shopping oder tasks
  'pairs', 'pair_items',
  // Vorräte, Zählerstände und Preise
  'cabinet_items', 'energy_deals', 'meters', 'meter_readings', 'meter_rates',
};

void main() {
  late AppDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  const day = '2026-12-10';

  test('jede Tabelle ist Spur oder begründete Ausnahme', () {
    expect(
      {for (final t in db.allTables) t.actualTableName},
      {...traced.keys, ...noTrace},
      reason: 'Neue Tabelle? In db.dart zu traced oder hier zu den Ausnahmen.',
    );
    expect(traced.keys.toSet().intersection(noTrace), isEmpty);
  });

  test('jede Tabelle der Liste liefert ihren Tag, Gelöschtes nicht', () async {
    await fillSample(db, today: await db.today(), boegen: testBoegen);
    final done = (await db.liveCompletions()).first;
    await db.rate(Rated(taskId: done.taskId, day: done.localDay), (mastery: 5, pleasure: null));
    const far = '2036-12-10';
    const gone = "deleted_at = '2026-12-10T08:00:00.000Z'";
    for (final table in traced.keys) {
      await db.customStatement('UPDATE $table SET $gone');
    }
    expect(await db.traces(''), isEmpty);
    for (final table in traced.keys.where((t) => t != 'token_events')) {
      final column = switch (table) {
        'completions' || 'intakes' => 'local_day',
        'morsels' => 'read_day',
        _ => 'day',
      };
      final own = table == 'sleep' ? ", source = 'manual'" : '';
      await db.customStatement(
        "UPDATE $table SET $column = '$far'$own, deleted_at = NULL WHERE rowid = (SELECT min(rowid) FROM $table)",
      );
      expect(await db.traces(''), [far], reason: table);
      await db.customStatement('UPDATE $table SET $gone');
    }
  });

  test('sortiert, jeder Tag einmal, erst ab dem gefragten', () async {
    for (final d in ['2026-12-12', '2026-12-10', '2026-12-11']) {
      await db.saveWeight(d, 80000);
    }
    await db.saveDayLog('2026-12-11', const DayLogDraft(mood: 3, consumption: {Substance.caffeine: 0}));
    expect(await db.traces(''), ['2026-12-10', '2026-12-11', '2026-12-12']);
    expect(await db.traces('2026-12-11'), ['2026-12-11', '2026-12-12']);
  });

  test('Rettung zählt am Tag des Rettens, Ruhetag, Pause und Stille an ihrem Tag', () async {
    await db.addTokenEvent(TokenKind.rescue, forDay: '2026-12-01', onDay: '2026-12-02');
    await db.addTokenEvent(TokenKind.rest, forDay: '2026-12-04', onDay: '2026-12-03');
    await db.addTokenEvent(TokenKind.pause, forDay: '2026-12-05', onDay: '2026-12-05');
    await db.addTokenEvent(TokenKind.quiet, forDay: '2026-12-06', onDay: '2026-12-06');
    expect(await db.traces(''), ['2026-12-02', '2026-12-04', '2026-12-05', '2026-12-06']);
  });

  test('keine Spur: Nacht der Uhr, geplantes Essen, Verschieben, Startdatum, Ziel, Merker', () async {
    await db
        .into(db.sleep)
        .insert(
          SleepCompanion.insert(
            id: 'u',
            day: day,
            minutes: 400,
            source: const Value(SleepSource.watch),
            watchMin: const Value(400),
            updatedAt: DateTime.now(),
          ),
        );
    await db
        .into(db.dishes)
        .insert(DishesCompanion.insert(id: 'b', name: 'Brot', effort: Effort.none, updatedAt: DateTime.now()));
    await db.planDish(day, 'b');
    final task = await db.saveTask(
      const TasksCompanion(title: Value('Müll'), repeatKind: Value(RepeatKind.once), startDay: Value(day)),
      [],
    );
    await db.shiftTask(task, null);
    await db.setGoal(2, day);
    await db.setGoalDay(day, 1);
    await db.dismissHint(day, 'week-row');
    expect(await db.traces(''), isEmpty);
    // berichtigt Mika die Nacht, war er da
    await db.customStatement("UPDATE sleep SET source = 'manual'");
    expect(await db.traces(''), [day]);
  });

  test('von Hand eingetragener Schlaf bleibt eine Spur, wenn die Uhr ihn ersetzt', () async {
    final before = await db.saveDayLog(day, const DayLogDraft(sleepMin: 420));
    await db.saveWatchNights([
      WatchNight(
        day: day,
        bedAtMs: DateTime(2026, 12, 9, 23).millisecondsSinceEpoch,
        upAtMs: DateTime(2026, 12, 10, 7).millisecondsSinceEpoch,
        minutes: 433,
        awakeMin: 20,
      ),
    ]);
    expect((await db.dayLog(day)).$2!.source, SleepSource.watch);
    expect(await db.traces(''), [day]);
    // zurückgenommen steht nur noch die Nacht der Uhr da
    await db.restoreDayLog(day, before);
    expect(await db.traces(''), isEmpty);
  });

  test('Wiedereinstieg: nach sieben leeren Tagen, die Antwort gilt bis zur nächsten Pause', () async {
    const today = '2026-12-18';
    Future<bool> row(String on) async =>
        comeback(today: on, traces: await db.traces(''), answered: (await db.prefs()).backDay);
    expect(await row(today), isFalse);
    await db.saveWeight(day, 80000);
    expect((await row(daysBefore(today, 1)), await row(today)), (false, true));

    final before = (await db.prefs()).backDay;
    await db.setBackDay(today);
    expect((await row(today), await row('2026-12-25'), await row('2026-12-26')), (false, false, true));
    await db.setBackDay(before);
    expect(await row(today), isTrue);
  });
}
