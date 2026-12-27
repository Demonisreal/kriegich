import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../src/rust/api/batch.dart';
import '../../src/rust/api/food.dart';
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show dayAndMonth, daysBefore, weekdayOf;
import 'food.dart';

const batchHeading = 'Vorkochen';
const batchOff =
    'Aus heißt: keine Karte „Vorkochen“ bei „Essen“ und kein Knopf am Gericht. Töpfe und Vorrat bleiben gespeichert.';

// passen je zusammen in etwa 90 Minuten
const cookPairs = [('Chili', 'Linsensuppe'), ('Chili', 'Ofengemüse')];

// ahead ist false, wo Aufgewärmtes nichts wird
typedef TimedDish = ({String name, bool ahead, List<KnownStep> steps});

Future<List<TimedDish>> loadCookTimes() async {
  final json = jsonDecode(await rootBundle.loadString('assets/food/zeiten.json')) as Map<String, dynamic>;
  return [
    for (final dish in (json['dishes'] as List).cast<Map<String, dynamic>>())
      (
        name: dish['name'] as String,
        ahead: dish['cook_ahead'] as bool? ?? true,
        steps: [for (final step in dish['steps'] as List) knownStep(step as Map<String, dynamic>)],
      ),
  ];
}

class CookDish {
  const CookDish({
    required this.dish,
    required this.steps,
    required this.times,
    required this.kinds,
    required this.ask,
    required this.ahead,
  });

  final Dish dish;
  final List<CookStep> steps;
  final List<StepTime> times;
  final List<KeepKind> kinds;
  // die Zeiten hat noch keiner bestätigt, oder es fehlt eine
  final bool ask;
  final bool ahead;

  BatchDish get batch => BatchDish(steps: times, rice: kinds.contains(KeepKind.rice));

  bool get gap => times.any((time) => time.missing);
}

// null ohne Schritte
CookDish? cookDish(Dish dish, List<DishLine> lines, List<TimedDish> timed) {
  final steps = cookSteps(steps: dish.steps);
  if (!steps.any((step) => step.number != null)) return null;
  final keys = [for (final step in steps) stepKey(step: step.text)];
  bool covers(List<KnownStep> known) {
    final left = [for (final step in known) step.key];
    return keys.every(left.remove);
  }

  final own = _ownTimes(dish);
  final template = timed.where((t) => sameFood(t.name, dish.name)).firstOrNull;
  final known = own ?? template?.steps ?? const <KnownStep>[];
  final times = stepTimes(steps: steps, known: known);
  return CookDish(
    dish: dish,
    steps: steps,
    times: times,
    kinds: keepKinds(name: dish.name, ingredients: [for (final line in lines) line.raw]),
    ask: !covers(known) || times.any((time) => time.missing),
    ahead: template == null || template.ahead || !covers(template.steps),
  );
}

List<KnownStep>? _ownTimes(Dish dish) {
  final timing = dish.timing;
  if (timing == null) return null;
  try {
    return readTiming(timing);
  } catch (e) {
    // dann wird neu gelesen und noch einmal gefragt
    logCause('Zeiten eines Gerichts nicht lesbar', e);
    return null;
  }
}

Future<List<CookDish>> loadCookDishes(AppDb db, List<Dish> dishes, List<TimedDish> timed) async => [
  for (final dish in dishes) ?cookDish(dish, await db.dishLines(dish.id), timed),
];

String and(Iterable<String> names) => switch ([...names]) {
  [] => '',
  [final one] => one,
  [...final most, final last] => '${most.join(', ')} und $last',
};

String minutes(int n) => n == 1 ? '1\u00a0Minute' : '$n\u00a0Minuten';

// auf Zehner, genauer weiß es vorher keiner
String rounded(int min) => minutes(max(1, (min / 10).round()) * 10);

String placeWord(StepTime time) => switch (time.place) {
  CookPlace.plate => 'Herd',
  CookPlace.oven => 'Ofen, ${time.heat}\u00a0Grad',
  CookPlace.none => '',
};

String timeText(StepTime time) {
  if (time.missing) return 'Wie lange?';
  final parts = [
    if (time.handsMin > 0) '${minutes(time.handsMin)} Arbeit',
    if (time.waitMin > 0) '${time.handsMin > 0 ? 'dann ' : ''}${minutes(time.waitMin)} warten',
  ];
  if (parts.isEmpty) return 'Nichts zu tun';
  return ['Etwa ${parts.join(', ')}', if (placeWord(time) case final place when place.isNotEmpty) place].join(', ');
}

String cookDayName(String day, String today) => switch (daysFrom(day, today)) {
  0 => 'Heute',
  -1 => 'Morgen',
  < -6 => '${weekdayOf(day)}, ${dayAndMonth(day)}',
  _ => weekdayOf(day),
};

String dayWord(String day, String today) => switch (cookDayName(day, today)) {
  'Heute' => 'heute',
  'Morgen' => 'morgen',
  final name => name,
};

String onDay(String day, String today) => switch (dayWord(day, today)) {
  final near && ('heute' || 'morgen') => near,
  final name => 'am $name',
};

// Vorlage für einen neuen Kochtag: so viel, dass es für alle Tage reicht, und nie weniger als vier
int firstPortions(int dishes, int days, int perDay) => max(4, (days * perDay / dishes).ceil());

// an welchem Tag es was gibt: so wie im Essensplan eingetragen, sonst wie gerechnet
List<EatDay> eatDays(CookDayRow row, List<CookPick> picks) {
  final put = [
    for (final pick in picks)
      for (final day in pick.days) (day: day, dish: pick.dish),
  ];
  if (put.isNotEmpty) return put..sort((a, b) => a.day.compareTo(b.day));
  return servingDays(row.day, picks, shareOf(picks, days: row.days, perDay: row.perDay));
}

List<EatDay> servingDays(String day, List<CookPick> picks, BatchShare share) => [
  for (final serving in share.servings) (day: daysBefore(day, -serving.day), dish: picks[serving.dish].dish),
];

// der Topf eines Schritts heißt bei Reis nach dem Reis, sonst nach dem Gericht
String potWord(CookDish dish, int step) => step < dish.times.length && dish.times[step].rice ? 'Reis' : dish.dish.name;

typedef Stove = ({List<CookMark> marks, List<CookWait> waits, DateTime startedAt});

// die jetzige Nummer eines Schritts; null, wenn er im Rezept fehlt oder mehrmals vorkommt
int? stepNow(CookDish dish, int step, String? key) {
  if (key == null) return step < dish.steps.length ? step : null;
  final same = [
    for (final (i, now) in dish.steps.indexed)
      if (stepKey(step: now.text) == key) i,
  ];
  return same.contains(step) ? step : same.singleOrNull;
}

// null, wenn ein erledigter oder laufender Schritt nicht mehr zum Rezept passt
Stove? stoveOf(CookRunRow run, CookDayRow row, List<CookDish> dishes) {
  if (dishes.length != picksOf(row).length) return null;
  final marks = <CookMark>[];
  final seen = <(int, int)>{};
  for (final mark in marksOf(run)) {
    final CookMark(:dish, :step, :key) = mark;
    if (dish == null || step == null) {
      marks.add(mark);
      continue;
    }
    final now = dish < dishes.length ? stepNow(dishes[dish], step, key) : null;
    if (now == null || !seen.add((dish, now))) return null;
    marks.add(mark.withStep(now));
  }
  final waits = <CookWait>[];
  for (final wait in waitsOf(run)) {
    final now = wait.dish < dishes.length ? stepNow(dishes[wait.dish], wait.step, wait.key) : null;
    if (now == null) return null;
    waits.add(wait.withStep(now));
  }
  return (marks: marks, waits: waits, startedAt: run.startedAt);
}

// was für das Neuplanen zählt: Haken, Restzeiten, Arbeit am Stück, Ruhe seit dem letzten Tun
BatchUnderway underway(Stove stove, List<CookDish> dishes, DateTime now) {
  final left = {for (final wait in stove.waits) (wait.dish, wait.step): wait.leftMin(now)};
  var stretch = 0;
  var last = stove.startedAt;
  for (final CookMark(:dish, :step, :at) in stove.marks) {
    final hands = switch ((dish, step)) {
      (final dish?, final step?) => dishes[dish].times[step].handsMin,
      // Abfüllen
      (_?, null) => 10 ~/ dishes.length,
      _ => 0,
    };
    // dazwischen war schon Pause
    if (dish == null || at.difference(last).inMinutes - hands >= 5) stretch = 0;
    stretch += hands;
    last = at;
  }
  for (final wait in stove.waits) {
    if (wait.end.isAfter(last) && !wait.end.isAfter(now)) last = wait.end;
  }
  return BatchUnderway(
    done: [
      for (final CookMark(:dish, :step) in stove.marks)
        if (dish != null && step != null) CookedStep(dish: dish, step: step, leftMin: left[(dish, step)] ?? 0),
    ],
    filled: Uint32List.fromList([
      for (final CookMark(:dish, :step) in stove.marks)
        if (dish != null && step == null) dish,
    ]),
    stretchMin: stretch,
    quietMin: now.difference(last).inMinutes.clamp(0, 60000),
  );
}
