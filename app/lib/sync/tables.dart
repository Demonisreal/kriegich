import 'dart:typed_data';

import '../data/health_tables.dart' show healthTables;
import 'sealer.dart';

// Bereiche für die Liste der wartenden Änderungen
enum SyncPart { settings, everyday, health, food, belongings }

class SyncTable {
  const SyncTable(
    this.name,
    this.part, {
    this.pk = const ['id'],
    this.local = const {},
    this.stamps = const ['updated_at'],
  });

  final String name;
  final SyncPart part;
  final List<String> pk;
  // bleibt auf dem Gerät
  final Set<String> local;
  // Zeitpunkt der letzten Änderung ist der erste davon, der gesetzt ist; leer: die Zeile kennt keinen
  final List<String> stamps;

  // dasselbe in SQL
  String? get changedAt => switch (stamps) {
    [] => null,
    [final only] => only,
    _ => 'COALESCE(${stamps.join(', ')})',
  };
}

final syncTables = [
  const SyncTable(
    'settings',
    SyncPart.settings,
    local: {
      'onboarded', 'theme_mode', 'notify_asked', 'calendar_on', 'read_calendar_ids', 'target_calendar_id', //
      'wake_on', 'health_on', 'watch_on', 'opened_at', 'map_on', 'pulse_on', 'pulse_shown', 'cabinet_on',
    },
    stamps: [],
  ),
  const SyncTable('task_rules', SyncPart.everyday, pk: ['task_id', 'from_day'], stamps: []),
  const SyncTable('goals', SyncPart.everyday, pk: ['from_day'], stamps: []),
  const SyncTable('auto_rescue', SyncPart.everyday, pk: ['from_day'], stamps: []),
  const SyncTable('milestones', SyncPart.everyday, pk: ['total'], stamps: ['seen_at']),
  const SyncTable('proofs', SyncPart.everyday, pk: ['task_id', 'local_day']),
  const SyncTable('sign_days', SyncPart.health, pk: ['sign_id', 'day']),
  const SyncTable('climb_days', SyncPart.everyday, pk: ['day']),
  const SyncTable('climb_picks', SyncPart.everyday, pk: ['seq']),
  const SyncTable('hut_days', SyncPart.everyday, pk: ['day']),
  const SyncTable('hut_picks', SyncPart.everyday, pk: ['seq']),
  const SyncTable('outing_marks', SyncPart.belongings, pk: ['spot']),
  const SyncTable('pairs', SyncPart.everyday, local: {'cursor'}),
  const SyncTable('completions', SyncPart.everyday, stamps: ['deleted_at', 'done_at']),
  const SyncTable('token_events', SyncPart.everyday, stamps: ['deleted_at', 'created_at']),
  for (final name in [
    'rooms', 'tasks', 'subtasks', 'task_aways', 'goal_days', 'area_switches', 'ideas', 'idea_log', //
    'gift_people', 'gifts', 'topics', 'morsels', 'watched', 'wishes', 'bath_steps', 'bath_rounds',
    'task_notes', 'task_ratings', 'places', 'film_marks',
  ])
    SyncTable(name, SyncPart.everyday),
  for (final name in [
    'meds', 'med_slots', 'med_counts', 'intakes', 'dose_changes', 'side_effects', 'moods', 'sleep', 'naps', //
    'sleep_programs', 'consumption', 'symptoms', 'appetite', 'weights', 'appointments', 'appointment_notes',
    'session_reviews', 'anxiety_log', 'activities', 'activity_log', 'diagnoses', 'questionnaire_answers',
    'situations', 'tension_log', 'skills', 'diary_fields', 'diary_cards', 'plan_items', 'signs', 'sign_notes',
  ])
    SyncTable(name, SyncPart.health),
  for (final name in [
    'dishes', 'groceries', 'ingredients', 'pots', 'stash_items', 'meals', 'meal_plan', 'week_items', //
    'barcodes', 'shopping', 'purchases', 'grocery_marks', 'shops', 'shop_ticks', 'shelf_prices', 'receipts',
    'receipt_lines', 'receipt_names', 'visits', 'visit_steps', 'small_views', 'cook_days', 'flyer_names',
  ])
    SyncTable(name, SyncPart.food),
  for (final name in [
    'money_items', 'balances', 'expenses', 'clothes', 'clothes_log', 'cloth_matches', 'clothes_asked', //
    'plants', 'plant_log', 'ways', 'trips', 'journeys', 'save_goals', 'save_steps', 'cars', 'car_log', //
    'outings', 'makeovers', 'makeover_ideas', 'energy_deals', 'meters', 'meter_readings', 'meter_rates',
  ])
    SyncTable(name, SyncPart.belongings),
];

const deviceTables = {
  ...healthTables,
  'cal_links', 'hints_dismissed', 'wake_targets', 'wake_refs', 'alarms', 'wake_log', 'walks', //
  'receipt_drafts', 'month_photos', 'month_skips', 'focus_runs', 'cook_runs', 'sync_state', 'outbox', //
  'pulse_hours', 'oxygen_nights', 'workouts', 'fridge_rounds', 'pair_items', 'flyers', 'flyer_offers', //
  'cabinet_items',
};

// ein Datensatz neben den Tabellen: so viele Einträge des schreibenden Handys fehlen auf dem Server
const openMark = 'sync_open';
const openUnknown = -1;

const _gap = '\u001f';

String rowKey(SyncTable t, Map<String, Object?> row) => [for (final c in t.pk) row[c]].join(_gap);

List<String> keyParts(String rowKey) => rowKey.split(_gap);

// dasselbe in SQL; ohne CAST verglicht SQLite Zahl mit Text und käme am Index vorbei
String keySql(SyncTable t, String of) =>
    [for (final c in t.pk) 'CAST($of."$c" AS TEXT)'].join(' || char(${_gap.codeUnitAt(0)}) || ');

// einzige Stelle, die sich ändert, wenn einmal zwei Handys zugleich schreiben
String serverId(Sealer sealer, Uint8List master, SyncTable t, String rowKey) =>
    sealer.keyId(master, t.name, keyParts(rowKey));

// version ist die Fassung der Datenbank, aus der die Zeile kommt
Map<String, Object?> bodyOf(SyncTable t, Map<String, Object?> row, int version) => {...rowOf(t, row), '_v': version};

// der Weg zurück: ohne Zusätze und ohne das, was auf dem Gerät bleibt; unbekannte Spalten sind noch dabei
Map<String, Object?> rowOf(SyncTable t, Map<String, Object?> body) => {
  for (final MapEntry(:key, :value) in body.entries)
    if (!key.startsWith('_') && !t.local.contains(key)) key: value,
};

DateTime? changedOf(SyncTable t, Map<String, Object?> row) =>
    switch (t.stamps.map((c) => row[c]).nonNulls.firstOrNull) {
      final String at => DateTime.tryParse(at),
      _ => null,
    };
