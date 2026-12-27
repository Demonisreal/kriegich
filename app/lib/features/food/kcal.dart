import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import 'food.dart';

const kcalCareful = 'Wenn dir Zahlen beim Essen nicht guttun, lass das aus. Alles andere geht auch so.';

// 1240 wird 1.240
String thousands(int n) => '$n'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => '.');

// null, wenn das Feld leer ist oder keine Zahl darin steht
double? numberIn(String text) {
  var digits = text.trim();
  // „1.200“ sind tausendzweihundert, „0.250“ bleibt eine Kommazahl
  if (RegExp(r'^[1-9]\d{0,2}(\.\d{3})+(,\d+)?$').hasMatch(digits)) digits = digits.replaceAll('.', '');
  final n = double.tryParse(digits.replaceAll(',', '.'));
  return n == null || !n.isFinite || n < 0 ? null : n;
}

// auch null, wenn nur bekannt ist, was keine Kalorien hat
String? kcalText(KcalRange? range) {
  if (range == null) return null;
  final sum = daySum(meals: [range]);
  return sum.max == 0 && sum.unknown > 0 ? null : sumText(sum);
}

// sonst stünde für einen Tag ohne jeden Wert eine 0 da
bool anyKnown(DaySum sum) => sum.max > 0 || sum.unknown == 0;

String sumText(DaySum sum) => switch (sum) {
  DaySum(:final min, :final unknown) when unknown > 0 => 'mindestens ${thousands(min)}\u00a0kcal',
  DaySum(:final min) => 'etwa ${thousands(min)}\u00a0kcal',
};

String per100(double kcal, [FoodUnit unit = FoodUnit.g]) =>
    '${plainNumber(kcal)}\u00a0kcal je ${amountText(100, unit)}';

// im Topf steht die Zeile aus dem Rezept nicht mehr, „2 Stück Zwiebeln“ sagt aber keiner
String partName(PotItem part) => switch (part.unit) {
  FoodUnit.piece => [if (part.amount != null) plainNumber(part.amount!), part.name].join(' '),
  final unit => '${amountText(part.amount, unit)} ${part.name}'.trim(),
};

// wie getippt, umgerechnet nur, wo eine Menge gelesen wurde
String lineText(DishLine line, {required int from, required int to}) {
  if (from == to || line.amount == null || line.unit == FoodUnit.pinch) return line.raw;
  String text(double? amount, String name) => partName((
    name: name,
    amount: scaledAmount(amount, line.unit, from: from, to: to),
    unit: line.unit,
    groceryId: null,
    grams: null,
    kcal100: null,
    macros100: const Macros(),
  ));
  // „2–3 Eier“: gemerkt ist nur das kleinere Ende
  final upper = ingredientLine(line: line.raw.replaceFirst(_lowerEnd, ''));
  if (!_lowerEnd.hasMatch(line.raw) || upper.unit != line.unit || (upper.amount ?? 0) <= line.amount!) {
    return text(line.amount, line.name);
  }
  final [low, high] = [text(line.amount, '').trim(), text(upper.amount, '').trim()];
  final unit = high.split('\u00a0').skip(1).join();
  return '${unit.isEmpty ? low : low.replaceFirst('\u00a0$unit', '')}–$high ${line.name}';
}

final _lowerEnd = RegExp(r'^\s*[\d½⅓⅔¼¾⅕⅙⅛⅜][\d½⅓⅔¼¾⅕⅙⅛⅜.,/⁄\s]*([-–—]|bis\s)\s*');

final _amountWord = RegExp(
  r'[\d½⅓⅔¼¾⅕⅙⅛⅜]|(^|\s)(eine?[nmrs]?(?!\s+(paar|wenig|bisschen|prise|hauch|schuss|spritzer)\b)|halbe[nmrs]?|anderthalb|'
  r'zwei|drei|vier|fünf|sechs|sieben|acht|neun|zehn|elf|zwölf)(\s|$)',
  caseSensitive: false,
);

// „2 x 400 g Tomaten“ oder „eine Zwiebel“: da steht eine Menge, die sich nicht lesen ließ
bool unreadAmount(DishLine line) => line.amount == null && _amountWord.hasMatch(line.raw);

// was neben einer Zutat steht; ohne Nährwert nichts, das sagt gapText einmal für alle
String? partText(PotItem part) {
  if (part.kcal100 == null) return null;
  if (part.grams == null) return 'Gramm fehlen';
  return kcalText(allOf(potFactOf([part], 1)))!;
}

String? gapText(List<PotItem> parts) => switch (parts.where((part) => part.kcal100 == null).length) {
  0 => null,
  final n when n == parts.length => 'Noch ohne Nährwerte. Wenn du magst, trag sie über das Plus ein.',
  1 => 'Eine Zutat ist noch ohne Nährwert. Wenn du magst, trag ihn über das Plus ein.',
  final n => '$n Zutaten sind noch ohne Nährwert. Wenn du magst, trag ihn über das Plus ein.',
};

PotFact potFactOf(List<PotItem> parts, double servings) => PotFact(
  parts: [for (final p in parts) PotPart(grams: p.grams, kcal100: p.kcal100, macros100: p.macros100)],
  servings: servings,
);

KcalRange? allOf(PotFact pot) => mealKcal(pot: pot, share: 1, kind: ShareKind.fraction).range;

// „Zusammen etwa 920 kcal, je Portion etwa 460 kcal.“; null, solange gar nichts bekannt ist
String? totalText(PotFact pot) {
  final all = kcalText(allOf(pot));
  if (all == null) return null;
  final one = kcalText(mealKcal(pot: pot, share: 1, kind: ShareKind.portion).range);
  return pot.servings == 1 || one == null ? 'Zusammen $all.' : 'Zusammen $all, je Portion $one.';
}

// ohne Topf nur aus dem Rezept, und nur, wenn dort nichts fehlt: gespeichert sähe man die Lücke nicht mehr
KcalRange? estimate(PotFact? recipe, double? share, ShareKind kind) {
  if (recipe == null || share == null) return null;
  final range = mealKcal(pot: recipe, share: share, kind: kind).range;
  return range == null || range.atLeast ? null : range;
}

Future<PotFact> recipeFact(AppDb db, Dish dish, {bool hidden = false}) async =>
    potFactOf(await db.dishParts(dish.id, hidden: hidden), dish.servings.toDouble());

// was an einer Mahlzeit fehlt, etwa „Chili (Bohnen, Salz)“; null heißt, sie ist ganz bekannt
String? gapOf(MealCount m) {
  if (m.kcal.needsWeight) return '${m.meal.name} (Gewicht vom Topf)';
  if (m.pot case final pot? when m.meal.share == null && m.missing.isEmpty && potParts(pot).isNotEmpty) {
    return '${m.meal.name} (Menge)';
  }
  if (m.kcal.range?.atLeast ?? true) {
    if (m.missing.isEmpty) return m.meal.name;
    final more = m.missing.length - 3;
    return '${m.meal.name} (${[...m.missing.take(3), if (more > 0) '$more mehr'].join(', ')})';
  }
  return null;
}
