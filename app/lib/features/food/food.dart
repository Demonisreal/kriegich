import 'dart:convert';
import 'dart:math' show max;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';

import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../src/rust/api/shop.dart';
import '../history/history.dart' show HistoryRange, fromFor;
import '../money/amounts.dart' show euros, spokenEuros;
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart';

const foodHeading = 'Essen';
const foodOff =
    'Aus heißt: kein Essen in der Leiste unten, kein Vorschlag in Heute. Deine Gerichte bleiben gespeichert.';

const oftenHeading = 'Was du oft isst';

const effortLabels = {Effort.none: 'Ohne Kochen', Effort.quick: '5 Minuten Arbeit', Effort.cook: 'Kochen'};
// so weit reicht auch, was Rust aus einer Seite liest
const maxServings = 100;
const likedLabels = {3: 'Gern', 2: 'Ging so', 1: 'Eher nicht'};

// heute und die drei Tage davor
const potDays = 3;

typedef DishIdeaEntry = ({String name, Effort effort, int servings, List<String> ingredients, String steps});

class FoodIdeas {
  FoodIdeas({required this.dishes, required this.food, required this.household, required this.aisles});

  final List<DishIdeaEntry> dishes;
  final List<String> food;
  final List<String> household;
  final Map<Aisle, List<String>> aisles;

  late final _aisleOf = {
    for (final MapEntry(key: aisle, value: names) in aisles.entries)
      for (final name in names) nameKey(name: name): aisle,
  };

  DishIdeaEntry? named(String name) => dishes.where((d) => sameFood(d.name, name)).firstOrNull;

  GroceryKind kindOf(String name) => switch (_aisleOf[nameKey(name: name)]) {
    Aisle.drugstore || Aisle.household => GroceryKind.household,
    _ => GroceryKind.food,
  };

  Aisle aisleNamed(String name) => _aisleOf[nameKey(name: name)] ?? Aisle.other;

  Aisle aisleOf(Grocery g) =>
      g.aisle ?? _aisleOf[nameKey(name: g.name)] ?? (g.kind == GroceryKind.household ? Aisle.household : Aisle.other);

  // von jedem Aufwand etwas, damit für jeden Tag etwas dabei ist
  List<String> starters({int each = 3}) => [
    for (final effort in Effort.values)
      for (final d in dishes.where((d) => d.effort == effort).take(each)) d.name,
  ];
}

bool sameFood(String a, String b) => nameKey(name: a) == nameKey(name: b);

Future<FoodIdeas> loadFoodIdeas() async {
  final json = jsonDecode(await rootBundle.loadString('assets/food/de.json')) as Map<String, dynamic>;
  return FoodIdeas(
    dishes: [
      for (final d in (json['dishes'] as List).cast<Map<String, dynamic>>())
        (
          name: d['name'] as String,
          effort: Effort.values.byName(d['effort'] as String),
          // ohne Angabe gelten die Mengen ohne Kochen für einen Teller, gekocht für zwei
          servings: d['servings'] as int? ?? (d['effort'] == Effort.cook.name ? 2 : 1),
          ingredients: (d['ingredients'] as List).cast<String>(),
          steps: (d['steps'] as List? ?? const []).join('\n'),
        ),
    ],
    food: (json['food'] as List).cast<String>(),
    household: (json['household'] as List).cast<String>(),
    aisles: {
      for (final MapEntry(:key, :value) in (json['aisles'] as Map<String, dynamic>).entries)
        Aisle.values.byName(key): (value as List).cast<String>(),
    },
  );
}

Future<String> addIdea(AppDb db, DishIdeaEntry idea) => db.saveDish(
  DishesCompanion(
    name: Value(idea.name),
    effort: Value(idea.effort),
    servings: Value(idea.servings),
    steps: Value(idea.steps),
  ),
  idea.ingredients.join('\n'),
);

// so hießen Zutaten der Vorlagen früher, gespeicherte Gerichte tragen die Namen noch
const _once = {'dose tomaten': 'Tomaten aus der Dose', 'dose kidneybohnen': 'Kidneybohnen aus der Dose'};

// eigene Zeilen bleiben, zurück kommt, wie viele aus der Vorlage dazukamen
Future<int> takeSteps(AppDb db, Dish dish, List<DishLine> had, DishIdeaEntry idea) async {
  // gelten die Mengen für andere Portionen, zählt nur der Name
  final fits = had.isEmpty || dish.servings == idea.servings;
  final more = [
    for (final line in idea.ingredients)
      if (ingredientLine(line: line).name case final name
          when !had.any((i) => sameFood(_once[nameKey(name: i.name)] ?? i.name, name)))
        fits ? line : name,
  ];
  await db.saveDish(
    DishesCompanion(
      id: Value(dish.id),
      steps: Value(idea.steps),
      servings: Value(had.isEmpty ? idea.servings : dish.servings),
    ),
    [for (final i in had) i.raw, ...more].join('\n'),
  );
  return more.length;
}

// ab 8 Tagen ohne Zahl, sie verriete nach einer Pause deren Länge
String? lastEaten(String? last, String day) => switch (last == null ? null : daysFrom(last, day)) {
  null => null,
  0 => 'Gab es heute schon.',
  1 => 'Gab es gestern.',
  >= 8 => 'Gab es schon länger nicht.',
  final n => 'Gab es zuletzt vor $n Tagen.',
};

// „wohl“, weil Kriegich nur kennt, was abgehakt oder vom Bon ist; null, wenn zu wenig da ist, um es zu erwähnen
String? homeText(DishIdea idea) => switch (idea.missing) {
  _ when idea.there == 0 || idea.missing.length > idea.there => null,
  [] => 'Alles da',
  [final one] => 'Fehlt wohl: $one',
  [final one, final two] => 'Fehlt wohl: $one und $two',
  [final one, final two, final three] => 'Fehlt wohl: $one, $two und $three',
  [final one, final two, ...final more] => 'Fehlt wohl: $one, $two und ${more.length} mehr',
};

String costText(DishCost cost, {bool spoken = false}) {
  final sum = spoken ? spokenEuros(cost.cents) : euros(cost.cents);
  final without = switch (cost.missing) {
    [] => '',
    [final one] => ', ohne $one',
    [...final most, final last] => ', ohne ${most.join(', ')} und $last',
  };
  return 'Eine Portion kostet etwa $sum$without.';
}

String timesText(int n) => '$n-mal';

String lastTime(String last, String day) => switch (daysFrom(last, day)) {
  0 => 'zuletzt heute',
  1 => 'zuletzt gestern',
  >= 14 => [
    'zuletzt am ${dayAndMonth(last)}',
    if (last.substring(0, 4) != day.substring(0, 4)) last.substring(0, 4),
  ].join(' '),
  final n => 'zuletzt vor $n\u00a0Tagen',
};

String potName(Pot pot, String today) => switch (daysFrom(pot.day, today)) {
  0 => '${pot.name} von heute',
  1 => '${pot.name} von gestern',
  _ => '${pot.name} von ${weekdayOf(pot.day)}',
};

String dayName(String day, String today) => switch (daysFrom(day, today)) {
  0 => 'Heute',
  1 => 'Gestern',
  -1 => 'Morgen',
  _ => weekdayOf(day),
};

String plainNumber(double n) {
  final text = n.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return text.replaceFirst('.', ',');
}

String amountText(double? amount, FoodUnit? unit) {
  if (amount == null) return '';
  final (n, word) = switch (unit) {
    FoodUnit.g when amount >= 1000 => (amount / 1000, 'kg'),
    FoodUnit.g => (amount, 'g'),
    FoodUnit.ml when amount >= 1000 => (amount / 1000, 'l'),
    FoodUnit.ml => (amount, 'ml'),
    FoodUnit.piece => (amount, 'Stück'),
    FoodUnit.tbsp => (amount, 'EL'),
    FoodUnit.tsp => (amount, 'TL'),
    FoodUnit.pinch => (amount, amount == 1 ? 'Prise' : 'Prisen'),
    FoodUnit.pack => (amount, amount == 1 ? 'Packung' : 'Packungen'),
    null => (amount, ''),
  };
  return '${plainNumber(n)}\u00a0$word'.trim();
}

// auf das gerundet, was sich abmessen lässt; eine Prise bleibt eine Prise
double? scaledAmount(double? amount, FoodUnit? unit, {required num from, required num to}) {
  if (amount == null || from == to || unit == FoodUnit.pinch) return amount;
  final n = amount * to / from;
  final step = switch (unit) {
    FoodUnit.g || FoodUnit.ml when n >= 100 => 5.0,
    _ when n >= 10 => 1.0,
    FoodUnit.tbsp || FoodUnit.tsp => .25,
    _ => .5,
  };
  return max(step, (n / step).round() * step);
}

// für ein einzelnes Gericht genauso wie für den Topf daraus
PotItem scaledPart(PotItem part, {required int from, required int to}) => (
  name: part.name,
  amount: scaledAmount(part.amount, part.unit, from: from, to: to),
  unit: part.unit,
  groceryId: part.groceryId,
  grams: part.grams == null ? null : part.grams! * to / from,
  kcal100: part.kcal100,
  macros100: part.macros100,
);

// die Werte des Zählers auf der Einkaufsliste, eine krumme Menge steht mit dazwischen
List<double> amountSteps(double? amount, FoodUnit? unit) {
  final step = switch (unit) {
    FoodUnit.g || FoodUnit.ml when (amount ?? 0) < 100 => 10.0,
    FoodUnit.g || FoodUnit.ml when amount! < 1000 => 50.0,
    FoodUnit.g || FoodUnit.ml => 250.0,
    _ => 1.0,
  };
  final most = max(20 * step, (amount ?? 0) + 5 * step);
  return {for (var n = step; n <= most; n += step) n, ?amount}.toList()..sort();
}

String portions(double n) => n == 1 ? '1 Portion' : '${plainNumber(n)} Portionen';

// die Chips beim Eintragen; ein Drittel ist als Kommazahl nie genau
const fractions = [
  (.25, 'Ein Viertel'),
  (1 / 3, 'Ein Drittel'),
  (.5, 'Die Hälfte'),
  (.75, 'Drei Viertel'),
  (1.0, 'Alles'),
];

bool sameShare(double a, double b) => (a - b).abs() < .004;

String shareText(double share, ShareKind? kind, {required bool pot}) => switch (kind) {
  ShareKind.grams => amountText(share, FoodUnit.g),
  ShareKind.fraction when pot && sameShare(share, 1) => 'der ganze Topf',
  ShareKind.fraction => [
    switch (fractions.where((f) => sameShare(f.$1, share)).firstOrNull) {
      null => '${plainNumber(share * 100)}\u00a0%',
      (_, final word) => '${word[0].toLowerCase()}${word.substring(1)}',
    },
    if (pot) 'vom Topf',
  ].join(' '),
  _ => portions(share),
};

DishFact dishFact(Dish d) => DishFact(id: d.id, effort: d.effort);

MealFact mealFact(Meal m) => MealFact(day: m.day, dishId: m.dishId, liked: m.liked);

// dishes samt gelöschten, meals nach Tagen sortiert
DishStats countDishes(List<Dish> dishes, List<Meal> meals, String day, HistoryRange range) {
  // nachgetragen wird auch vor dem ersten Tag mit der App
  final first = meals.firstOrNull?.day ?? day;
  // heute ist schon der erste der 7, 30 oder 90 Tage
  final from = range == HistoryRange.all ? first : nextDay(fromFor(range, day, first));
  return dishStats(
    meals: [
      for (final m in meals)
        if (m.day.compareTo(from) >= 0) Eaten(day: m.day, name: m.name, dishId: m.dishId, liked: m.liked),
    ],
    dishes: [for (final d in dishes) KnownDish(id: d.id, name: d.name, deleted: d.deletedAt != null)],
    from: from,
    today: day,
  );
}

// die häufigsten der letzten 60 Tage zuerst, danach nach dem Alphabet
List<Dish> byUse(List<Dish> dishes, List<Meal> meals, String day) {
  final from = daysBefore(day, 60);
  final count = <String, int>{};
  for (final m in meals) {
    if (m.dishId case final id? when m.day.compareTo(from) >= 0) count[id] = (count[id] ?? 0) + 1;
  }
  final order = {for (final (i, d) in dishes.indexed) d.id: i};
  return [...dishes]..sort((a, b) {
    final by = (count[b.id] ?? 0).compareTo(count[a.id] ?? 0);
    return by != 0 ? by : order[a.id]!.compareTo(order[b.id]!);
  });
}
