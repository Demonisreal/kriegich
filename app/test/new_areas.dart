import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:schritt/data/db.dart';
import 'package:schritt/data/restore.dart' show TableRows, goalTables;
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/hut.dart';

const _at = '2026-12-25T18:00:00.000Z';

const syncedIn20 = [
  'film_marks', 'save_goals', 'save_steps', 'cars', 'car_log', 'climb_days', 'climb_picks', 'hut_days', //
  'hut_picks', 'cook_days', 'outings', 'outing_marks', 'makeovers', 'makeover_ideas',
];

const pulseTables = ['pulse_hours', 'oxygen_nights', 'workouts'];

const settings20 = {
  'film_age': 12, 'film_never': '[27]', 'savings_on': 0, 'savings_keep_cents': 20000, 'savings_month_cents': 41000, //
  'car_on': 0, 'climb_on': 0, 'hut_on': 0, 'hut_name': 'Moosstein', 'dog_name': 'Flocke', 'batch_on': 0,
  'outings_on': 0, 'makeover_on': 0, 'ask_on': 0,
};

const settings21 = {
  'fridge_on': 0, 'food_never': '["Rosenkohl"]', 'prices_on': 0, 'second_shop_cents': 0, 'together_on': 0, //
};

Future<void> set21(AppDb db) => db.customStatement(_setting(settings21));

// eine Verbindung, eine Zeile mit Kauf und eine, die nur drüben steht
Future<void> fillPair(AppDb db) async {
  for (final sql in [
    'INSERT INTO pairs (id, label, place, same_home, cursor, state, updated_at) '
        "VALUES ('paar', 'Kim', 1, 1, 42, 'open', '$_at')",
    'INSERT INTO pair_items (id, pair_id, version, base, mine, local_id, their_buy, their_tick) VALUES '
        "('hafer', 'paar', 3, '{\"name\":\"Hafermilch\"}', '{\"name\":\"Hafermilch\"}', 'zeile', 'kauf', 1)",
    "INSERT INTO pair_items (id, pair_id, base) VALUES ('brot', 'paar', '{\"name\":\"Brot\"}')",
  ]) {
    await db.customStatement(sql);
  }
}

// ein bestätigter Prospekt mit einem Angebot und Mikas Antwort dazu
Future<void> fillFlyers(AppDb db) async {
  for (final sql in [
    "INSERT INTO groceries (id, name, kind, updated_at) VALUES ('kaese', 'Käse', 'food', '$_at')",
    'INSERT INTO flyers (id, shop, shop_key, from_day, until_day, sure_at, created_at, updated_at) '
        "VALUES ('edeka', 'Edeka', 'EDEKA', '2036-12-22', '2036-12-27', '$_at', '$_at', '$_at')",
    'INSERT INTO flyer_offers (id, flyer_id, raw, name, also, cents, for_packs, min_packs, per, trust) '
        "VALUES ('gouda', 'edeka', 'Gouda jung', 'Gouda', 'Käse', 129, 1, 1, 'g100', 'sure')",
    'INSERT INTO flyer_names (id, name_key, grocery_id, fits, updated_at) '
        "VALUES ('passt', 'GOUDA', 'kaese', 1, '$_at')",
  ]) {
    await db.customStatement(sql);
  }
}

// ein abgelaufenes Mittel, ein Verband und etwas Weggeworfenes
Future<void> fillCabinet(AppDb db) => db.customStatement(
  'INSERT INTO cabinet_items (id, kind, name, place, place_name, expires, missing, updated_at, deleted_at) VALUES '
  "('mittel', 'remedy', 'Beispielin', 'bath', '', '2036-11', 0, '$_at', NULL), "
  "('pflaster', 'supply', 'Pflaster', 'other', 'Rucksack', NULL, 1, '$_at', NULL), "
  "('weg', 'remedy', 'Musterol', NULL, '', '2035-01', 0, '$_at', '$_at')",
);

// ein Stromzähler mit zwei Ständen, einem Preis und der Abrechnung dazu
Future<void> fillEnergy(AppDb db) async {
  for (final sql in [
    'INSERT INTO energy_deals (id, item_id, start_day, free_month, advances, updated_at) '
        "VALUES ('abrechnung', 'abschlag', '2036-03-01', 2, '[{\"from\":\"2036-03-01\",\"cents\":7500}]', '$_at')",
    'INSERT INTO meters (id, title, kind, purpose, unit, two, deal_id, fine_day, updated_at) '
        "VALUES ('strom', 'Strom', 'power', 'daily', 'kwh', 1, 'abrechnung', '2036-12-01', '$_at')",
    'INSERT INTO meter_readings (id, meter_id, day, high, low, mark, updated_at) VALUES '
        "('erster', 'strom', '2036-03-01', 41200000, 9000000, 'guessed', '$_at'), "
        "('zweiter', 'strom', '2036-12-01', 43000000, 9800000, 'read', '$_at')",
    'INSERT INTO meter_rates (id, meter_id, from_day, high, low, base, updated_at) '
        "VALUES ('preis', 'strom', '2036-03-01', 35400, 28100, 12000, '$_at')",
  ]) {
    await db.customStatement(sql);
  }
}

String _setting(Map<String, Object> settings) {
  final columns = [
    for (final MapEntry(key: column, :value) in settings.entries) "$column = ${value is String ? "'$value'" : value}",
  ];
  return 'UPDATE settings SET ${columns.join(', ')}';
}

// was mit Fassung 20 dazukam, in jeder Tabelle etwas; cook_runs fehlt, der Ablauf kommt nirgends mit
Future<void> fill20(AppDb db) async {
  final trip = (await db.select(db.trips).get()).firstOrNull?.id;
  final log = (await db.select(db.ideaLog).get()).firstOrNull?.id;
  final task = (await db.liveTasks()).first.id;
  String may(String? id) => id == null ? 'NULL' : "'$id'";
  for (final sql in [
    'INSERT INTO film_marks (id, kind, tmdb_id, item_id, title, year, genres, mark, updated_at, deleted_at) VALUES '
        "('v20-gern', 'movie', 900001, NULL, 'Der stille Hafen', 2019, '[18]', 3, '$_at', NULL), "
        "('v20-nie', 'tv', NULL, 'x9', 'Leuchtturm Nord', NULL, '[]', 0, '$_at', '$_at')",
    'INSERT INTO save_goals (id, title, cents, price_day, note, link, photo, position, ask_day, state, done_day, '
        'paid_cents, spend_id, updated_at) VALUES '
        "('v20-rad', 'Fahrrad', 60000, '2026-12-01', 'rot', 'https://example.org/rad', 'photos/savings/v20-rad.jpg', 0, "
        "'2027-01-10', 'open', NULL, NULL, NULL, '$_at'), "
        "('v20-lampe', 'Lampe', 4000, '2026-11-01', '', NULL, NULL, 1, NULL, 'bought', '2026-12-20', 3900, 'bon', '$_at')",
    'INSERT INTO save_steps (id, goal_id, at, day, cents, way, to_goal_id, updated_at) VALUES '
        "('v20-rein', 'v20-rad', '$_at', '2026-12-25', 5000, 'account', NULL, '$_at'), "
        "('v20-kauf', 'v20-lampe', '$_at', '2026-12-20', -3900, 'purchase', NULL, '$_at'), "
        "('v20-um', 'v20-lampe', '$_at', '2026-12-25', -500, 'transfer', 'v20-rad', '$_at')",
    'INSERT INTO cars (id, title, fuel, inspection, service_day, service_km, season_tires, winter_on, quiet, tasks, '
        'gone_day, updated_at) '
        "VALUES ('v20-kombi', 'Kombi', 'e10', '2027-05', '2026-04-01', 40000, 1, 1, '{\"tires\":\"2027-01-05\"}', "
        "'[\"$task\"]', NULL, '$_at')",
    'INSERT INTO car_log (id, car_id, kind, day, km, ml, "full", gap, cents, lasts_months, what, spend_id, updated_at) '
        "VALUES ('v20-voll', 'v20-kombi', 'fuel', '2026-12-20', 41570, 39000, 1, 1, 7016, NULL, '', NULL, '$_at'), "
        "('v20-bremsen', 'v20-kombi', 'repair', '2026-12-10', NULL, NULL, 0, 0, 24000, 12, 'Bremsen', 'aus', '$_at')",
    'INSERT INTO money_items (id, title, flow, cents, anchor_day, car_id, updated_at) '
        "VALUES ('v20-steuer', 'Kfz-Steuer', 'cost', 12000, '2027-03-01', 'v20-kombi', '$_at')",
    "INSERT INTO climb_days (day, steps, updated_at) VALUES ('2026-12-24', 5400, '$_at'), ('2026-12-25', 900, '$_at')",
    'INSERT INTO climb_picks (seq, peak, at_m, day, updated_at) '
        "VALUES (1, 'brocken', 0, '2026-12-24', '$_at'), (2, '', 640, '2026-12-25', '$_at')",
    "INSERT INTO hut_days (day, hands, updated_at) VALUES ('2026-12-24', 3, '$_at'), ('2026-12-25', 0, '$_at')",
    "INSERT INTO hut_picks (seq, part, at_hands, day, updated_at) VALUES (1, 'lantern', 0, '2026-12-24', '$_at')",
    'INSERT INTO cook_days (id, day, days, per_day, picks, state, updated_at) '
        "VALUES ('v20-kochen', '2026-12-27', 4, 2, '[{\"dish\":\"suppe\",\"portions\":4}]', 'cooked', '$_at')",
    "UPDATE dishes SET timing = '[{\"mark\":\"a1\",\"hands\":10,\"waits\":30}]'",
    'INSERT INTO outings (id, day, spot, title, kind, country, indoors, lat, lon, size, stay_min, loop_km, food, '
        'entry_cents, drive_own, small_spot, trip_id, idea_log_id, spend_id, paid_cents, words, canceled_at, went_at, updated_at) '
        "VALUES ('v20-see', '2026-12-28', 'Q0', 'Waldsee', 'lake', 'AT', 1, 47.5, 13.25, 'small', 90, 4.5, 'home', "
        "350, 1, 'Q1', ${may(trip)}, ${may(log)}, 'v20-eintritt', 350, 'Schön ruhig', NULL, '$_at', '$_at')",
    'INSERT INTO outing_marks (spot, title, mark, shown_on, updated_at) '
        "VALUES ('Q0', 'Waldsee', 'saved', NULL, '$_at'), ('Q2', 'Alte Mühle', NULL, '2026-12-25', '$_at')",
    'INSERT INTO makeovers (id, kind, wishes, own_wish, budget_cents, no_drill, no_paint, keep, photo, after_photo, '
        'day, asked_at, updated_at) '
        "VALUES ('v20-raum', 'living', '[\"brighter\"]', 'mehr Licht', 5000, 1, 0, '[\"Sofa\"]', "
        "'photos/makeover/v20-raum.jpg', 'photos/makeover/v20-raum-danach.jpg', '2026-12-25', '$_at', '$_at')",
    'INSERT INTO makeover_ideas (id, makeover_id, position, title, effect, steps, have, buys, drill, paint, state, '
        'task_id, updated_at) VALUES '
        "('v20-sessel', 'v20-raum', 0, 'Sessel ans Fenster', 'Heller.', '[{\"text\":\"Platz machen\",\"minutes\":5}]', "
        "'[\"Sessel\"]', '[{\"name\":\"Lampe\",\"euros\":20}]', 1, 1, 'picked', '$task', '$_at'), "
        "('v20-ohne', NULL, 0, 'Kabel bündeln', 'Ruhiger.', '[]', '[]', '[]', 0, 0, 'gone', NULL, '$_at')",
    'INSERT INTO pulse_hours (hour, bpm) VALUES (499146, 62), (499147, 88)',
    "INSERT INTO oxygen_nights (day, percent) VALUES ('2026-12-25', 95)",
    'INSERT INTO workouts (id, day, start_at, end_at, kind, bpm, deleted_at) VALUES '
        "('v20-runde', '2026-12-25', '2026-12-25T14:00:00.000Z', '2026-12-25T14:35:00.000Z', 'walk', 104, NULL), "
        "('v20-weg', '2026-12-24', '2026-12-24T14:00:00.000Z', '2026-12-24T14:20:00.000Z', 'other', NULL, '$_at')",
    '${_setting(settings20)}, pulse_shown = 0',
  ]) {
    await db.customStatement(sql);
  }
}

// ersetzt Bergtour und Hütte; peaks und parts sind (Ziel, ab, Tag der Wahl)
List<String> goalRows({
  Map<String, int> steps = const {},
  List<(String, int, String)> peaks = const [],
  Map<String, int> hands = const {},
  List<(String, int, String)> parts = const [],
  String at = _at,
}) => [
  for (final table in goalTables) 'DELETE FROM $table',
  for (final MapEntry(key: day, value: n) in steps.entries) "INSERT INTO climb_days VALUES ('$day', $n, '$at')",
  for (final (i, (peak, from, day)) in peaks.indexed)
    "INSERT INTO climb_picks (seq, peak, at_m, day, updated_at) VALUES (${i + 1}, '$peak', $from, '$day', '$at')",
  for (final MapEntry(key: day, value: n) in hands.entries) "INSERT INTO hut_days VALUES ('$day', $n, '$at')",
  for (final (i, (part, from, day)) in parts.indexed)
    "INSERT INTO hut_picks (seq, part, at_hands, day, updated_at) VALUES (${i + 1}, '$part', $from, '$day', '$at')",
];

// am Watzmann, der im Tal bei 670 m beginnt
const on900m = {'2027-01-04': 2000, '2027-01-05': 2000, '2027-01-06': 1000, '2027-01-07': 750};
const on1430m = {
  '2027-01-04': 2000, '2027-01-05': 2000, '2027-01-06': 2000, '2027-01-07': 2000, '2027-01-08': 2000, //
  '2027-01-09': 2000, '2027-01-10': 2000, '2027-01-11': 2000, '2027-01-12': 2000, '2027-01-13': 1000,
};
const watzmann = [('watzmann', 0, '2027-01-04')];

// so stand es früher da: 480 m von vor der Wahl, 80 m am Brocken, 40 m am Watzmann
const daysBeforePick = {'2027-01-01': 6000, '2027-01-02': 6000, '2027-01-03': 6000};
final storedIn34 = goalRows(
  steps: {...daysBeforePick, '2027-01-04': 2000, '2027-01-05': 1000},
  peaks: [('brocken', 0, '2027-01-04'), ('watzmann', 560, '2027-01-05')],
);
final olderIn34 = goalRows(steps: {...daysBeforePick, '2027-01-04': 1000}, peaks: [('brocken', 0, '2027-01-04')]);
final sinceThePick = goalRows(
  steps: {'2027-01-04': 2000, '2027-01-05': 1000},
  peaks: [('brocken', 0, '2027-01-04'), ('watzmann', 80, '2027-01-05')],
);
const heightsSinceThePick = [PeakHeight(peak: 'brocken', height: 697), PeakHeight(peak: 'watzmann', height: 710)];

GoalBook _bookOf(
  List<Map<String, Object?>> days,
  String count,
  List<Map<String, Object?>> picks,
  String goal,
  String at,
) => GoalBook(
  days: [for (final d in days) TallyDay(day: d['day']! as String, count: d[count]! as int)],
  picks: [for (final p in picks) GoalPick(goal: p[goal]! as String, at: p[at]! as int, on_: p['day']! as String)],
);

Climb climbIn(TableRows rows, {List<Peak> more = const []}) => climbNow(
  peaks: [
    for (final [id as String, heights as List] in jsonDecode(
      File('../crates/domain/fixtures/climb/berge.json').readAsStringSync(),
    ))
      Peak(id: id, heights: Uint32List.fromList(heights.cast<int>())),
    ...more,
  ],
  book: _bookOf(rows['climb_days']!, 'steps', rows['climb_picks']!, 'peak', 'at_m'),
);

Hut hutIn(TableRows rows) => hutNow(book: _bookOf(rows['hut_days']!, 'hands', rows['hut_picks']!, 'part', 'at_hands'));
